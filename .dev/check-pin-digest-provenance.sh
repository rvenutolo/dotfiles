#!/usr/bin/env bash

# @description Lint: a pinned SHA may not move under an unchanged version
# label. Diffs every GitHub Actions pin (`uses: owner/repo@<sha> # <version>`)
# in the workflows directly under .github/workflows/ and in every action.yml or
# action.yaml at any depth under .github/actions/, and every pre-commit hook
# pin (`rev: <sha>  # frozen: <version>`) in .pre-commit-config.yaml, against
# the base ref. A SHA that changed while its version label did not is a
# repointed released tag — the digest-repoint supply-chain class — and fails.
#
# It also diffs every annotated tool pin in .github/workflows/ (a
# `# renovate:` comment, a `<NAME>_VERSION:` line and a `<NAME>_SHA256:` line,
# the shape the shared renovate-config preset updates, which it reads in
# workflows only). A sha256 that changed under the same version is a release
# asset re-uploaded with different content: the same class, for a downloaded
# binary instead of a tag.
#
# Why this exists as a separate gate: `minimumReleaseAge` does not catch it.
# Renovate ages a `digest` update against the release timestamp of the matched
# version, and that version was released months ago, so a repointed tag clears
# the quarantine instantly. Renovate's own docs say so outright: "Datasources
# whose timestamps reflect when the matched version was first released (such as
# github-tags for digest-pinned GitHub Actions) cannot detect re-published
# content." With .github/renovate.json5 set to automerge everything, this
# PR-time diff is the only automated gate standing on that path.
#
# Pre-commit revs are covered for a stronger reason than the actions are: a
# hook executes on the developer's machine at commit time with access to
# ~/.keys and ~/.ssh, where an action only ever runs in a disposable runner.
#
# Deliberately offline — no GitHub API calls, so this stays fast and needs no
# token. One consequence: a pin naming an annotated tag OBJECT and a pin naming
# the commit that tag points at are the same release one dereference apart, but
# they read here as a SHA that moved under an unchanged label and fail. That is
# a loud false positive, not a silent gap; confirm upstream and land the
# correction as its own commit. Renovate always writes the dereferenced commit,
# so only a hand-edit can produce it.
#
# Comparison is keyed on (pin identity, version label), NOT on the file the pin
# lives in: a pin's identity is what it points at, not which file names it, so
# a workflow rename plus a repoint in the same PR still lands on one key
# instead of reading as an independent add + remove that skips the SHA compare.
#
# A pin shape this script cannot parse is a pin silently outside its coverage,
# so unrecognized shapes exit 2 rather than passing as a no-op comparison.
#
# It checks the repo it lives in, found from its own path, so it runs the same
# from any working directory. A side with no scanned file at all, or a head
# side with no pin, exits 2: a check with no input has compared nothing. So
# does a directory it cannot list, or a symlink on the head side at or below
# .github/workflows or .github/actions (or .github itself): git does not list
# what is behind one, so its pins would have nothing to be compared with.
#
# Runs in CI as the `pin-provenance` job, on pull_request events only, and
# not as a pre-commit hook. The pre-commit hook runs its self-test instead,
# .dev/check-pin-digest-provenance.test.sh, which drives it through the
# BASE_DIR_OVERRIDE / HEAD_DIR_OVERRIDE hooks below.
# @noargs
# @stdout one-line pass banner with the counts scanned
# @stderr one `FAIL:` line per violation, or an operational error
# @exitcode 0 no pin moved under an unchanged version label
# @exitcode 1 one or more pins were repointed
# @exitcode 2 operational error, a head-side symlink in a scanned tree, or a pin
# shape outside this gate's coverage

# inherit_errexit needs bash 4.4. Checked before the pragma so an older bash
# fails with a readable message rather than at the shopt.
if ((BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4))); then
  printf 'pin-digest-provenance: bash 4.4+ required (found %s)\n' "${BASH_VERSION}" >&2
  exit 2
fi

set -Eeuo pipefail
shopt -s inherit_errexit
IFS=$'\n\t'
trap 'printf "error: line %s (exit %s): %s\n" "${LINENO}" "$?" "${BASH_COMMAND}" >&2' ERR

# Git ref holding the content to diff against. Overridable so CI can point at
# the PR's own base branch rather than assuming main.
readonly BASE_REF="${BASE_REF:-origin/main}"
SCRIPT_PATH="$(realpath -- "${BASH_SOURCE[0]}")"
readonly SCRIPT_PATH
SCRIPT_DIR="$(dirname -- "${SCRIPT_PATH}")"
readonly SCRIPT_DIR
# shellcheck source-path=SCRIPTDIR source=log.bash
source "${SCRIPT_DIR}/log.bash" || exit 2
REPO_ROOT="$(dirname -- "${SCRIPT_DIR}")"
readonly REPO_ROOT
# Test-only: read the base/head side from a directory instead of a git ref.
readonly BASE_DIR="${BASE_DIR_OVERRIDE:-}"
readonly HEAD_DIR="${HEAD_DIR_OVERRIDE:-${REPO_ROOT}}"
readonly PRE_COMMIT_FILE='.pre-commit-config.yaml'
# Name of the temp file holding every path under a directory root's .github/.
readonly CANDIDATES_NAME='candidates'
# Name of the temp file holding every symlink under the head side's .github/.
readonly SYMLINKS_NAME='symlinks'
# Names of each side's files in the temp directory: its scanned file list
# (NUL-separated, since a file name can hold a newline), the content of the file
# being read, and its pin tuples.
readonly FILE_LIST_NAME='scanned-files'
readonly CONTENT_NAME='content'
readonly TUPLES_NAME='tuples'
# Bracket-class members spelled out: a range such as `0-9` or `a-z` in a regex
# can match non-ASCII characters under some UTF-8 locales.
readonly DIGITS='0123456789'
readonly HEX="${DIGITS}abcdef"
readonly LOWER='abcdefghijklmnopqrstuvwxyz'
readonly UPPER='ABCDEFGHIJKLMNOPQRSTUVWXYZ'
readonly TAB=$'\t'

# Base-side scanned file list, resolved once and cached so base_files() and
# base_content() cannot disagree about what "is in base". A file this set says
# is absent gets a benign empty read; a file it says is present that then fails
# to read dies loud.
declare -A base_file_set=()
declare -i base_file_set_loaded=0
# Temp directory for command output the gate iterates; removed on exit.
tmp_dir=''

# @description Log an operational error and exit 2. Deliberately distinct
# from a violation (exit 1): "this gate could not run" and "this gate found a
# repoint" are different facts and must never collapse to one exit code.
# @arg $1 message to log
# @stderr the message
# @exitcode 2 always
function die_op() {
  local -r message="$1"
  log::err "${message}"
  exit 2
}

# @description Remove the temp directory, if one was made.
# @noargs
function remove_tmp_dir() {
  if [[ -n "${tmp_dir}" ]]; then
    rm --recursive --force -- "${tmp_dir}"
  fi
}

# @description True if a repo-relative path is one this gate scans: a workflow
# YAML directly under .github/workflows/ (GitHub runs no others), an action.yml
# or action.yaml at any depth under .github/actions/, or the pre-commit config.
# Both sides list files broadly and leave the choice to this one predicate, so
# they cannot differ on what counts as a scanned file: a path only one side
# scans makes its pins one-sided, and a repoint there passes. Glob patterns
# rather than regexes, because a regex does not match a file name holding bytes
# that are invalid in the locale.
# @arg $1 path relative to a scan root
# @exitcode 0 the path is scanned
# @exitcode 1 the path is not scanned
function is_scanned_file() {
  local -r path="$1"
  case "${path}" in
    .github/workflows/*/*)
      return 1
      ;;
    .github/workflows/*.yml | .github/workflows/*.yaml)
      return 0
      ;;
    .github/actions/action.yml | .github/actions/action.yaml)
      return 0
      ;;
    .github/actions/*/action.yml | .github/actions/*/action.yaml)
      return 0
      ;;
    "${PRE_COMMIT_FILE}")
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

# @description Emit the scanned file list (paths relative to the given root)
# for a real directory root. Used for the head side always, and for the base
# side when BASE_DIR_OVERRIDE points at a directory instead of a git ref. A
# directory that cannot be listed dies loud rather than reading as empty.
# @arg $1 root directory
# @stdout one repo-relative path per scanned file, each ended by a NUL
function scanned_files_under() {
  local -r root="$1"
  local -r candidates_file="${tmp_dir}/${CANDIDATES_NAME}"
  local -a candidates=()
  local candidate
  if [[ -d "${root}/.github" ]]; then
    find "${root}/.github" ! -type d -printf '.github/%P\0' > "${candidates_file}" \
      || die_op "cannot list ${root}/.github"
    mapfile -d '' -t candidates < "${candidates_file}"
  fi
  if [[ -f "${root}/${PRE_COMMIT_FILE}" ]]; then
    candidates+=("${PRE_COMMIT_FILE}")
  fi
  for candidate in "${candidates[@]}"; do
    if is_scanned_file "${candidate}"; then
      printf '%s\0' "${candidate}"
    fi
  done
}

# @description Exit 2 when the head side has a symlink at or below a scanned
# tree. The file system follows a link where git reads only its text, so the two
# sides would see different content under one path. The base side is not checked,
# because the change that removes a symlink is compared against a base that
# still has it.
# @noargs
# @stderr the first symlink found
# @exitcode 2 a symlink was found, or .github could not be listed
function reject_head_symlinks() {
  local -r github_dir="${HEAD_DIR}/.github"
  local -r symlinks_file="${tmp_dir}/${SYMLINKS_NAME}"
  local -r message='symlink in a scanned tree'
  local -a symlinks=()
  local symlink
  if [[ -L "${github_dir}" ]]; then
    die_op "${message}: .github"
  fi
  [[ -d "${github_dir}" ]] || return 0
  find "${github_dir}" -type l -printf '.github/%P\0' > "${symlinks_file}" \
    || die_op "cannot list ${github_dir}"
  mapfile -d '' -t symlinks < "${symlinks_file}"
  for symlink in "${symlinks[@]}"; do
    case "${symlink}" in
      .github/workflows | .github/workflows/* | .github/actions | .github/actions/*)
        die_op "${message}: ${symlink}"
        ;;
      *) ;;
    esac
  done
}

# @description Resolve the base-side file list once via a single git ls-tree.
# An ls-tree failure dies loud rather than yielding an empty list: an empty
# base list would make every base pin read as "absent", which turns a real
# repoint into a one-sided key, which passes silently.
# @noargs
# @set base_file_set file paths present on the base side
# @set base_file_set_loaded 1 once base_file_set is filled
function load_base_file_list() {
  ((base_file_set_loaded)) && return 0
  local -r tree_file="${tmp_dir}/base-tree"
  local -a tree_paths=()
  local path
  # Written to a file before mapfile rather than piped into it: mapfile reading
  # from a process substitution returns 0 even when the producer died, so a
  # failed git ls-tree would arrive here as an empty (and therefore "clean")
  # base. NUL-separated because ls-tree otherwise quotes a path holding unusual
  # bytes, which then matches no scanned path.
  git -C "${REPO_ROOT}" ls-tree -r -z --name-only "${BASE_REF}" > "${tree_file}" \
    || die_op "git ls-tree failed for ${BASE_REF}"
  mapfile -d '' -t tree_paths < "${tree_file}"
  for path in "${tree_paths[@]}"; do
    if is_scanned_file "${path}"; then
      base_file_set["${path}"]=1
    fi
  done
  base_file_set_loaded=1
}

# @description Emit the base-side scanned file list. Deliberately independent
# of the head-side list: a file renamed between base and head must still be
# discovered under its own (old) base-side path, so the rename lands as a SHA
# comparison on a shared key rather than a file that "is absent from base".
# @noargs
# @stdout one repo-relative path per scanned file, each ended by a NUL
function base_files() {
  if [[ -n "${BASE_DIR}" ]]; then
    scanned_files_under "${BASE_DIR}"
    return 0
  fi
  load_base_file_list
  local path
  for path in "${!base_file_set[@]}"; do
    printf '%s\0' "${path}"
  done
}

# @description Print a file's base-side content; empty output when the file is
# absent from base. A file already proved present that then fails to read dies
# loud — absent and unreadable are different facts and must not both pass.
# @arg $1 path relative to the repo root
# @stdout the file content, or nothing when the file is absent in base
function base_content() {
  local -r file="$1"
  local content
  if [[ -n "${BASE_DIR}" ]]; then
    [[ -e "${BASE_DIR}/${file}" ]] || return 0
    [[ -f "${BASE_DIR}/${file}" ]] || die_op "not a regular file: ${BASE_DIR}/${file}"
    if ! content="$(cat -- "${BASE_DIR}/${file}" 2>&1)"; then
      die_op "cannot read ${BASE_DIR}/${file}: ${content}"
    fi
  else
    load_base_file_list
    [[ -n "${base_file_set["${file}"]+set}" ]] || return 0
    if ! content="$(git -C "${REPO_ROOT}" show "${BASE_REF}:${file}" 2>&1)"; then
      die_op "git show failed for ${BASE_REF}:${file}: ${content}"
    fi
  fi
  readonly content
  printf '%s' "${content}"
}

# @description Emit `identity|version|sha` tuples for the GitHub Actions pins
# in the content of one workflow or composite action on stdin. A `uses:` line
# carrying an `@` that the strict pin pattern does not match is a coverage gap,
# not a pass, so it dies.
# @arg $1 file path, for diagnostics
# @stdout one `identity|version|sha` tuple per pin
function extract_action_pins() {
  local -r file="$1"
  local -r pin_re="uses:[[:space:]]+([${UPPER}${LOWER}${DIGITS}._/-]+)@([${HEX}${HEX^^}]{40})[[:space:]]*#[[:space:]]*([^[:space:]]+)"
  local line value
  local -i line_num=0
  # The `-n` test keeps an unterminated last line: content read from a file
  # can lack its final newline, and base content always does.
  while IFS= read -r line || [[ -n "${line}" ]]; do
    line_num=$((line_num + 1))
    if [[ "${line}" =~ ${pin_re} ]]; then
      printf '%s|%s|%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[3]}" "${BASH_REMATCH[2],,}"
      continue
    fi
    [[ "${line}" =~ ^[[:space:]]*-?[[:space:]]*uses:[[:space:]] ]] || continue
    # The strict pattern above missed this `uses:` line. Isolate its value to
    # tell a local composite-action ref (`./...`, no upstream to repoint) from
    # an unrecognized pin shape that this gate would otherwise skip in silence.
    if [[ "${line}" =~ uses:[[:space:]]*[\"\']?([^[:space:]\"\']*) ]]; then
      value="${BASH_REMATCH[1]}"
    else
      value=''
    fi
    if [[ -z "${value}" || "${value}" == .* ]]; then
      continue
    fi
    [[ "${value}" == *@* ]] || continue
    die_op "unrecognized uses: pin shape at ${file}:${line_num}: ${line}"
  done
}

# @description Emit `identity|version|sha` tuples for the pre-commit hook pins
# in .pre-commit-config.yaml on stdin. Identity is the `- repo:` URL the `rev:`
# belongs to. A `rev:` without a 40-hex SHA and a `# frozen:` version comment
# carries no label to key on, so it dies rather than going uncovered.
# @arg $1 file path, for diagnostics
# @stdout one `identity|version|sha` tuple per pin
function extract_pre_commit_pins() {
  local -r file="$1"
  local -r rev_re="^[[:space:]]*rev:[[:space:]]+([${HEX}${HEX^^}]{40})[[:space:]]*#[[:space:]]*frozen:[[:space:]]*([^[:space:]]+)"
  local line repo=''
  local -i line_num=0
  # The `-n` test keeps an unterminated last line: content read from a file
  # can lack its final newline, and base content always does.
  while IFS= read -r line || [[ -n "${line}" ]]; do
    line_num=$((line_num + 1))
    if [[ "${line}" =~ ^[[:space:]]*-[[:space:]]+repo:[[:space:]]+([^[:space:]]+) ]]; then
      repo="${BASH_REMATCH[1]}"
      continue
    fi
    # Anchored at line start so a hook's own `entry:` regex mentioning `rev:`
    # (the no-unpinned-precommit-revs hook contains one) is never mistaken for
    # a pin line.
    [[ "${line}" =~ ^[[:space:]]*rev:[[:space:]] ]] || continue
    if [[ "${line}" =~ ${rev_re} ]]; then
      [[ -n "${repo}" ]] || die_op "rev: with no enclosing repo: at ${file}:${line_num}"
      printf '%s|%s|%s\n' "${repo}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[1],,}"
      continue
    fi
    die_op "rev: without a 40-hex SHA and '# frozen:' version at ${file}:${line_num}: ${line}"
  done
}

# @description Emit `identity|version|sha256` tuples for the annotated tool pins
# in one workflow's content on stdin: a `# renovate: datasource=X depName=Y`
# comment, a `<NAME>_VERSION:` line directly after it, and a `<NAME>_SHA256:`
# line directly after that. Identity is `X:Y`. A pin with no sha256 has nothing
# to repoint and emits nothing.
#
# The shared Renovate preset's regex manager reads exactly this shape and
# skips anything else, so on the head side a renovate comment, version line or
# sha256 line outside that grammar dies: Renovate would never update that pin.
# The grammar is the preset's, not a looser one: single spaces between the
# comment's fields, nothing after depName but an optional `versioning=`,
# lowercase hex, and no carriage return (the preset's regex anchors on `\n`).
# A trailing `# comment` is fine after a sha256 value, and after a version
# value with no sha256 under it. After a version value with a sha256 under it,
# it ends the preset's match before the sha256 line, so Renovate would bump the
# version and leave the sha256 behind: that dies too.
# The base side is skipped instead of checked, because the change that
# reshapes a pin is compared against a base that still has the old shape.
# @arg $1 file path, for diagnostics
# @arg $2 side being read: `head` or `base`
# @stdout one `identity|version|sha256` tuple per pin with a sha256
function extract_tool_pins() {
  local -r file="$1"
  local -r side="$2"
  local line identity='' version='' version_commented=''
  # Kept in variables because a regex literal holding a quote or `#` cannot be
  # written inline in `[[ =~ ]]`.
  local -r comment_re="^[[:space:]]*# renovate: datasource=([${LOWER}${DIGITS}-]+) depName=([^[:space:]]+)( versioning=[^[:space:]]+)?[ ${TAB}]*\$"
  local -r version_re="^[ ${TAB}]*[${UPPER}${DIGITS}_]+_VERSION:[ ${TAB}]*[\"']?([^\"'[:space:]]+)[\"']?[ ${TAB}]*(#.*)?\$"
  local -r sha_re="^[ ${TAB}]*[${UPPER}${DIGITS}_]+_SHA256:[ ${TAB}]*[\"']?([${HEX}]{64})[\"']?[ ${TAB}]*(#.*)?\$"
  local -r sha_shape_re="^[[:space:]]*[${UPPER}${DIGITS}_]+_SHA256:"
  local -r hidden_sha_msg='comment after the _VERSION value hides the _SHA256 line below it from Renovate'
  local -r orphan_sha_msg="_SHA256 line not in the preset's shape or not directly after an annotated _VERSION line"
  # 0: no pin open; 1: renovate comment seen, version line expected next;
  # 2: version line seen, an optional sha256 line may follow.
  local -i state=0
  local -i line_num=0
  # The `-n` test keeps an unterminated last line: content read from a file
  # can lack its final newline, and base content always does.
  while IFS= read -r line || [[ -n "${line}" ]]; do
    line_num=$((line_num + 1))
    if ((state == 1)); then
      state=0
      if [[ "${line}" =~ ${version_re} ]]; then
        version="${BASH_REMATCH[1]}"
        version_commented="${BASH_REMATCH[2]}"
        state=2
        continue
      fi
      [[ "${side}" == 'head' ]] \
        && die_op "renovate comment not followed by a _VERSION line in the preset's shape at ${file}:$((line_num - 1))"
    fi
    if ((state == 2)) && [[ "${line}" =~ ${sha_re} ]]; then
      state=0
      if [[ -n "${version_commented}" ]]; then
        [[ "${side}" == 'head' ]] \
          && die_op "${hidden_sha_msg} at ${file}:$((line_num - 1))"
        continue
      fi
      printf '%s|%s|%s\n' "${identity}" "${version}" "${BASH_REMATCH[1]}"
      continue
    fi
    state=0
    if [[ "${line}" =~ ${comment_re} ]]; then
      identity="${BASH_REMATCH[1]}:${BASH_REMATCH[2]}"
      state=1
      continue
    fi
    [[ "${side}" == 'head' ]] || continue
    if [[ "${line}" =~ ^[[:space:]]*#[[:space:]]*renovate: ]]; then
      die_op "renovate comment not in the preset's shape at ${file}:${line_num}: ${line}"
    fi
    if [[ "${line}" =~ ${sha_shape_re} ]]; then
      die_op "${orphan_sha_msg} at ${file}:${line_num}: ${line}"
    fi
  done
  if ((state == 1)) && [[ "${side}" == 'head' ]]; then
    die_op "renovate comment not followed by a _VERSION line at ${file}:${line_num}"
  fi
  return 0
}

# @description Emit `identity|version|sha` tuples for one file's content on
# stdin, dispatching on which kind of file it is. A workflow carries both
# action pins and tool pins, so it is read twice from the same content. A
# composite action is read for action pins only: the shared preset does not
# update tool pins there, so its grammar does not apply.
# @arg $1 file path relative to the repo root
# @arg $2 side being read: `head` or `base`
# @stdout one `identity|version|sha` tuple per pin
function extract_pins() {
  local -r file="$1"
  local -r side="$2"
  local content
  case "${file}" in
    "${PRE_COMMIT_FILE}")
      extract_pre_commit_pins "${file}"
      ;;
    .github/actions/*)
      extract_action_pins "${file}"
      ;;
    .github/workflows/*)
      content="$(cat)"
      readonly content
      extract_action_pins "${file}" <<< "${content}"
      extract_tool_pins "${file}" "${side}" <<< "${content}"
      ;;
    *)
      die_op "no pin extractor for ${file}"
      ;;
  esac
}

# @description Emit every pin tuple on one side of the diff. The side's file
# list is left in the temp directory, where main counts it for the banner.
# @arg $1 side to collect: `head` or `base`
# @stdout one `identity|version|sha` tuple per pin
function collect_tuples() {
  local -r side="$1"
  local -r file_list="${tmp_dir}/${side}-${FILE_LIST_NAME}"
  local -r content_file="${tmp_dir}/${side}-${CONTENT_NAME}"
  local file
  case "${side}" in
    head)
      reject_head_symlinks
      scanned_files_under "${HEAD_DIR}" > "${file_list}"
      ;;
    base)
      base_files > "${file_list}"
      ;;
    *)
      die_op "unknown side: ${side}"
      ;;
  esac
  [[ -s "${file_list}" ]] || die_op "no scanned files on the ${side} side"
  while IFS= read -r -d '' file; do
    # Written to a file rather than captured with a command substitution: a
    # die_op inside one exits only that subshell, and the ERR trap of each
    # shell the exit passes through then adds an error line of its own.
    case "${side}" in
      head)
        cat -- "${HEAD_DIR}/${file}" > "${content_file}" || die_op "cannot read ${HEAD_DIR}/${file}"
        ;;
      base)
        base_content "${file}" > "${content_file}"
        ;;
      *)
        die_op "unknown side: ${side}"
        ;;
    esac
    extract_pins "${file}" "${side}" < "${content_file}"
  done < "${file_list}"
}

# @description Index a tuple block into an associative array, keyed on
# `identity|version` with a newline-joined SHA set as the value. Splitting on
# the LAST `|` is safe because neither an action path nor a repo URL nor a
# version label can contain one.
# @arg $1 name of the associative array to populate
# @arg $2 newline-joined `identity|version|sha` tuple block
# @set map_ref the associative array named by $1, filled from the tuples
function index_tuples() {
  local -r map_name="$1"
  local -r tuples="$2"
  local -n map_ref="${map_name}"
  local tuple key sha
  while IFS= read -r tuple; do
    [[ -n "${tuple}" ]] || continue
    key="${tuple%|*}"
    sha="${tuple##*|}"
    map_ref["${key}"]+="${sha}"$'\n'
  done <<< "${tuples}"
}

# @description Normalize one key's recorded SHA set to sorted-unique lines.
# @arg $1 newline-joined SHA list, possibly with duplicates and a trailing blank
# @stdout one SHA per line, sorted and deduplicated
function normalize_shas() {
  local -r raw="$1"
  [[ -n "${raw}" ]] || return 0
  printf '%s' "${raw}" | sort --unique
}

# @description Render a SHA set as a single comma-separated line for a report.
# @arg $1 newline-separated SHA set
# @stdout the SHAs joined with commas
function join_shas() {
  local -r shas="$1"
  local -r joined="${shas//$'\n'/,}"
  printf '%s' "${joined%,}"
}

# @description Diff the head side's pins against the base side's and report
# every pin whose SHA moved under an unchanged version label.
# @noargs
# @stdout one-line pass banner with the counts scanned
# @stderr one `FAIL:` line per violation, or an operational error
# @exitcode 0 no pin moved under an unchanged version label
# @exitcode 1 one or more pins were repointed
# @exitcode 2 operational error, a head-side symlink in a scanned tree, or a pin
# shape outside this gate's coverage
function main() {
  trap remove_tmp_dir EXIT
  tmp_dir="$(mktemp --directory)"
  readonly tmp_dir
  if [[ -z "${BASE_DIR}" ]]; then
    git -C "${REPO_ROOT}" rev-parse --verify --quiet "${BASE_REF}^{commit}" > /dev/null \
      || die_op "cannot resolve ${BASE_REF} (is it fetched?)"
    # Resolved up front, in the main shell, so a broken checkout surfaces once
    # as its own operational error rather than as a per-file symptom partway
    # through the comparison.
    load_base_file_list
  fi

  # Collected into files, not command substitutions, so a die_op prints its
  # one ERROR line and no ERR-trap line from the subshell it would exit.
  collect_tuples 'head' > "${tmp_dir}/head-${TUPLES_NAME}"
  collect_tuples 'base' > "${tmp_dir}/base-${TUPLES_NAME}"
  # Base pins may all be in an older shape the extractors skip, but a head
  # side with no pin means the check compared nothing.
  [[ -s "${tmp_dir}/head-${TUPLES_NAME}" ]] || die_op 'no pins on the head side'
  local head_tuples base_tuples
  head_tuples="$(< "${tmp_dir}/head-${TUPLES_NAME}")"
  base_tuples="$(< "${tmp_dir}/base-${TUPLES_NAME}")"
  readonly head_tuples base_tuples

  local -A head_map=()
  local -A base_map=()
  index_tuples head_map "${head_tuples}"
  index_tuples base_map "${base_tuples}"

  local -A all_keys=()
  local key
  for key in "${!head_map[@]}"; do
    all_keys["${key}"]=1
  done
  for key in "${!base_map[@]}"; do
    all_keys["${key}"]=1
  done

  local -i violations=0
  local base_shas head_shas base_joined head_joined identity version
  for key in "${!all_keys[@]}"; do
    base_shas="$(normalize_shas "${base_map["${key}"]:-}")"
    head_shas="$(normalize_shas "${head_map["${key}"]:-}")"
    # A key present on only one side is a pin (or a version) added or removed,
    # not a repoint. Genuine version bumps ride minimumReleaseAge instead.
    [[ -n "${base_shas}" && -n "${head_shas}" ]] || continue
    [[ "${base_shas}" == "${head_shas}" ]] && continue
    identity="${key%|*}"
    version="${key##*|}"
    base_joined="$(join_shas "${base_shas}")"
    head_joined="$(join_shas "${head_shas}")"
    if [[ "${version}" =~ ^v?[${DIGITS}]+$ ]]; then
      # A floating-major label legitimately retargets across patch releases, so
      # a moved SHA under it is not by itself proof of a repoint. Telling the
      # two apart needs an upstream reachability probe, which this offline gate
      # does not do — so it reports the shape rather than guessing. CLAUDE.md
      # requires exact `# vX.Y.Z` labels; pin one and this stops firing.
      printf 'FAIL: floating-major label outside this gate: %s (%s): %s -> %s\n' \
        "${identity}" "${version}" "${base_joined}" "${head_joined}" >&2
    else
      printf 'FAIL: pin repointed under unchanged version: %s (%s): %s -> %s\n' \
        "${identity}" "${version}" "${base_joined}" "${head_joined}" >&2
    fi
    violations=1
  done

  if ((violations != 0)); then
    printf 'pin digest provenance check FAILED — a pin moved under an unchanged version label.\n' >&2
    printf 'A repointed released tag is the digest-repoint supply-chain class: the SHA changed but\n' >&2
    printf 'the version did not, which no legitimate release does. Review upstream before unblocking.\n' >&2
    exit 1
  fi

  # The banner reports the work done, not just the verdict: a clean run that
  # scanned nothing and a clean run that scanned everything are the same
  # verdict but very different facts, and only the counts separate them.
  local -a head_files=()
  mapfile -d '' -t head_files < "${tmp_dir}/head-${FILE_LIST_NAME}"
  local -i pin_count=0
  if [[ -n "${head_tuples}" ]]; then
    pin_count="$(printf '%s\n' "${head_tuples}" | wc --lines)"
  fi
  printf 'pin digest provenance OK: %d pin(s) across %d file(s)\n' "${pin_count}" "${#head_files[@]}"
}

main "$@"
