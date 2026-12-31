#!/usr/bin/env bash

# @description Fixture suite for .dev/check-pin-digest-provenance.sh. Builds a
# base tree and a head tree in a tempdir, drives the checker through its
# BASE_DIR_OVERRIDE / HEAD_DIR_OVERRIDE hooks, and asserts the exit code and,
# where it matters, the reported message.
#
# The gate is only useful if it stays sharp, so the cases are written against
# what the checker SHOULD do rather than what it currently does: a repoint
# fails, a genuine version bump passes, an added or removed pin passes, an
# unparsable pin shape dies loud rather than passing as a no-op, and a rename
# does not let a repoint slip through as an add plus a remove.
#
# Runs as the `pin-digest-provenance-test` pre-commit hook, and so in the CI
# lint job, and by hand from any directory.
# @noargs
# @stdout one `ok` line per passing case, then a summary
# @stderr the diff between expected and actual for any failing case
# @exitcode 0 every case passed
# @exitcode 1 one or more cases failed
# @exitcode 2 the suite could not set itself up

if ((BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4))); then
  printf '%s\n' 'bash 4.4+ required' >&2
  exit 2
fi

set -Eeuo pipefail
shopt -s inherit_errexit
IFS=$'\n\t'
trap 'printf "error: line %s (exit %s): %s\n" "${LINENO}" "$?" "${BASH_COMMAND}" >&2' ERR

SCRIPT_PATH="$(realpath -- "${BASH_SOURCE[0]}")"
readonly SCRIPT_PATH
SCRIPT_DIR="$(dirname -- "${SCRIPT_PATH}")"
readonly SCRIPT_DIR
# shellcheck source-path=SCRIPTDIR source=log.bash
source "${SCRIPT_DIR}/log.bash" || exit 2
# shellcheck source-path=SCRIPTDIR source=suite.bash
source "${SCRIPT_DIR}/suite.bash" || exit 2
readonly CHECKER="${SCRIPT_DIR}/check-pin-digest-provenance.sh"
# The library the checker sources from beside itself.
readonly LOG_LIB="${SCRIPT_DIR}/log.bash"
# Where the git-ref cases install a copy of the checker inside their scratch
# repo: the checker finds the repo it checks from its own path, so a copy run
# from the real repo would scan the real repo instead of the scratch one.
readonly CHECKER_REL='.dev/check-pin-digest-provenance.sh'
# The checker's exit codes.
readonly EXIT_OK=0
readonly EXIT_REPOINT=1
readonly EXIT_CANNOT_RUN=2
readonly WORKFLOW_DIR='.github/workflows'
readonly WORKFLOW='ci.yaml'
readonly WORKFLOW_PATH="${WORKFLOW_DIR}/${WORKFLOW}"
readonly ACTIONS_DIR='.github/actions'
readonly COMPOSITE_PATH="${ACTIONS_DIR}/setup/action.yml"
# A second workflow holding one unchanged pin; see write_anchor_pins.
readonly ANCHOR_WORKFLOW='anchor.yaml'
readonly PRE_COMMIT_FILE='.pre-commit-config.yaml'
# The base ref the git-ref cases check against: the scratch repo's one commit.
readonly HEAD_REF='HEAD'
readonly UNREADABLE_MODE='000'
readonly READABLE_DIR_MODE='755'
# Deliberately hex-with-letters, not all digits: an all-digit fixture makes the
# uppercase/lowercase case below a no-op that silently tests nothing.
readonly SHA_A='a1b1c1d1e1f11111111111111111111111111111'
readonly SHA_B='a2b2c2d2e2f22222222222222222222222222222'
readonly SHA_C='a3b3c3d3e3f33333333333333333333333333333'
readonly SHA256_A='a1b1c1d1e1f1111111111111111111111111111111111111111111111111111a'
readonly SHA256_B='a2b2c2d2e2f2222222222222222222222222222222222222222222222222222b'
# The action the composite action fixtures pin.
readonly CACHE_ACTION='nix-community/cache-nix-action'
# Tool-pin fixture lines, each indented two spaces as an env block entry.
readonly CHEZMOI_COMMENT='  # renovate: datasource=github-release-attachments depName=twpayne/chezmoi'
readonly PRE_COMMIT_COMMENT='  # renovate: datasource=pypi depName=pre-commit'
readonly TOOL_VERSION='v2.74.2'
readonly PLAIN_ENV_LINE='  FOO: bar'
# A sha256 line separated from its version line by a comment, which Renovate's
# regex skips.
readonly -a ORPHAN_SHA_LINES=(
  "${CHEZMOI_COMMENT}"
  "  CHEZMOI_VERSION: ${TOOL_VERSION}"
  '  # note'
  "  CHEZMOI_SHA256: ${SHA256_A}"
)
# Checker messages the cases expect.
readonly REPOINT_MSG='pin repointed under unchanged version'
readonly CANNOT_READ_MSG='cannot read'
readonly SYMLINK_MSG='symlink in a scanned tree'
readonly NO_FILES_MSG='no scanned files'
readonly NO_HEAD_PINS_MSG='no pins on the head side'
readonly TWO_PINS_BANNER='2 pin(s) across 2 file(s)'
readonly ONE_PIN='1 pin(s)'

pair_base=''
pair_head=''

# @description Write a minimal workflow file containing the given `uses:` lines.
# @arg $1 tree root
# @arg $2 workflow file name (e.g. ci.yaml)
# @arg $@ remaining args are literal `uses:` values with their trailing comment
function write_workflow() {
  local -r root="$1"
  local -r name="$2"
  shift 2
  local uses
  mkdir --parents -- "${root}/${WORKFLOW_DIR}"
  {
    printf 'name: T\non:\n  push:\njobs:\n  j:\n    runs-on: ubuntu-latest\n    steps:\n'
    for uses in "$@"; do
      printf '      - uses: %s\n' "${uses}"
    done
  } > "${root}/${WORKFLOW_DIR}/${name}"
}

# @description Write a minimal composite action file containing the given
# `uses:` lines.
# @arg $1 tree root
# @arg $2 action file path relative to the root
# @arg $@ remaining args are literal `uses:` values with their trailing comment
function write_composite() {
  local -r root="$1"
  local -r path="$2"
  shift 2
  local uses
  mkdir --parents -- "${root}/${path%/*}"
  {
    printf 'name: T\ndescription: T\nruns:\n  using: composite\n  steps:\n'
    for uses in "$@"; do
      printf '    - uses: %s\n' "${uses}"
    done
  } > "${root}/${path}"
}

# @description Write a second workflow holding one digest pin, the same on
# both sides, so a case whose own pins count zero still scans a pin: the gate
# exits 2 when the head side has none.
# @arg $1 base tree root
# @arg $2 head tree root
function write_anchor_pins() {
  local -r base="$1"
  local -r head="$2"
  write_workflow "${base}" "${ANCHOR_WORKFLOW}" "actions/checkout@${SHA_A} # v7.0.1"
  write_workflow "${head}" "${ANCHOR_WORKFLOW}" "actions/checkout@${SHA_A} # v7.0.1"
}

# @description Write a minimal .pre-commit-config.yaml from `url|revline`
# pairs, where revline is the literal text placed after `rev: `.
# @arg $1 tree root
# @arg $@ remaining args are `url|revline` strings
function write_pre_commit() {
  local -r root="$1"
  shift
  local entry url revline
  {
    printf 'repos:\n'
    for entry in "$@"; do
      url="${entry%%|*}"
      revline="${entry#*|}"
      printf '  - repo: %s\n    rev: %s\n    hooks:\n      - id: h\n' "${url}" "${revline}"
    done
  } > "${root}/${PRE_COMMIT_FILE}"
}

# @description Report one failed case.
# @arg $1 case name
# @arg $2 what went wrong
# @arg $3 checker output to show under it (optional)
# @set failed incremented
# @stderr the `FAIL` line, then the output
function record_failure() {
  local -r name="$1"
  local -r detail="$2"
  local -r output="${3:-}"
  printf 'FAIL %s: %s\n' "${name}" "${detail}" >&2
  if [[ -n "${output}" ]]; then
    printf '%s\n' "${output}" >&2
  fi
  failed=$((failed + 1))
}

# @description Judge one checker run against what the case wants, and report
# it. An exit-2 run must also print exactly one error line.
# @arg $1 case name
# @arg $2 expected exit code
# @arg $3 substring the combined output must contain (empty to skip the check)
# @arg $4 actual exit code
# @arg $5 combined checker output
# @set passed incremented when the case passes
# @set failed incremented when the case fails
# @stdout the `ok` line for a passing case
# @stderr the `FAIL` line and output for a failing case
function record_verdict() {
  local -r name="$1"
  local -r want_code="$2"
  local -r want_text="$3"
  local -r code="$4"
  local -r output="$5"
  if ((code != want_code)); then
    record_failure "${name}" "exit ${code}, want ${want_code}" "${output}"
    return 0
  fi
  if [[ -n "${want_text}" && "${output}" != *"${want_text}"* ]]; then
    local quoted
    printf -v quoted '%q' "${want_text}"
    readonly quoted
    record_failure "${name}" "output missing ${quoted}" "${output}"
    return 0
  fi
  if ((want_code == EXIT_CANNOT_RUN)); then
    local error_lines
    error_lines="$(suite::count_error_lines "${output}")"
    readonly error_lines
    if ((error_lines != 1)); then
      record_failure "${name}" "${error_lines} error lines, want 1" "${output}"
      return 0
    fi
  fi
  printf 'ok %s\n' "${name}"
  passed=$((passed + 1))
}

# @description Run the checker against a base/head pair and assert the outcome.
# @arg $1 case name
# @arg $2 expected exit code
# @arg $3 substring the combined output must contain (empty to skip the check)
# @arg $4 base tree root
# @arg $5 head tree root
# @set passed incremented when the case passes
# @set failed incremented when the case fails
function assert_case() {
  local -r name="$1"
  local -r want_code="$2"
  local -r want_text="$3"
  local -r base="$4"
  local -r head="$5"
  local output
  local -i code=0
  output="$(BASE_DIR_OVERRIDE="${base}" HEAD_DIR_OVERRIDE="${head}" \
    bash "${CHECKER}" 2>&1)" || code=$?
  readonly output
  record_verdict "${name}" "${want_code}" "${want_text}" "${code}" "${output}"
}

# @description Create a fresh base/head tree pair for one case.
#
# The roots land in globals rather than on stdout because a case would
# otherwise have to read two lines out of a command substitution, and a
# `read` that silently returns nothing would leave the case comparing two
# empty paths — which passes.
# @arg $1 case name, used as the directory name
# @set pair_base the base tree root
# @set pair_head the head tree root
function new_pair() {
  local -r name="$1"
  pair_base="${tmp_root}/${name}/base"
  pair_head="${tmp_root}/${name}/head"
  mkdir --parents -- "${pair_base}" "${pair_head}"
}

# @description An unchanged tree must pass and report what it scanned.
# @noargs
function case_clean() {
  new_pair 'clean'
  local -r base="${pair_base}"
  local -r head="${pair_head}"
  write_workflow "${base}" "${WORKFLOW}" "actions/checkout@${SHA_A} # v7.0.1"
  write_workflow "${head}" "${WORKFLOW}" "actions/checkout@${SHA_A} # v7.0.1"
  write_pre_commit "${base}" "https://github.com/x/y|${SHA_B}  # frozen: v1.0.0"
  write_pre_commit "${head}" "https://github.com/x/y|${SHA_B}  # frozen: v1.0.0"
  assert_case 'clean tree passes' "${EXIT_OK}" "${TWO_PINS_BANNER}" "${base}" "${head}"
}

# @description The core case: SHA moves, version label does not.
# @noargs
function case_action_repoint() {
  new_pair 'action-repoint'
  local -r base="${pair_base}"
  local -r head="${pair_head}"
  write_workflow "${base}" "${WORKFLOW}" "actions/checkout@${SHA_A} # v7.0.1"
  write_workflow "${head}" "${WORKFLOW}" "actions/checkout@${SHA_B} # v7.0.1"
  assert_case 'action repoint fails' "${EXIT_REPOINT}" "${REPOINT_MSG}: actions/checkout (v7.0.1)" \
    "${base}" "${head}"
}

# @description A real release: both the SHA and the label move. Must pass.
# @noargs
function case_action_version_bump() {
  new_pair 'action-bump'
  local -r base="${pair_base}"
  local -r head="${pair_head}"
  write_workflow "${base}" "${WORKFLOW}" "actions/checkout@${SHA_A} # v7.0.1"
  write_workflow "${head}" "${WORKFLOW}" "actions/checkout@${SHA_B} # v7.0.2"
  assert_case 'action version bump passes' "${EXIT_OK}" '' "${base}" "${head}"
}

# @description A pre-commit rev repoint under an unchanged `# frozen:` label.
# @noargs
function case_pre_commit_repoint() {
  new_pair 'rev-repoint'
  local -r base="${pair_base}"
  local -r head="${pair_head}"
  write_pre_commit "${base}" "https://github.com/gitleaks/gitleaks|${SHA_A}  # frozen: v8.30.1"
  write_pre_commit "${head}" "https://github.com/gitleaks/gitleaks|${SHA_B}  # frozen: v8.30.1"
  assert_case 'pre-commit rev repoint fails' "${EXIT_REPOINT}" \
    "${REPOINT_MSG}: https://github.com/gitleaks/gitleaks (v8.30.1)" \
    "${base}" "${head}"
}

# @description A pre-commit rev bump that also moves the label. Must pass.
# @noargs
function case_pre_commit_bump() {
  new_pair 'rev-bump'
  local -r base="${pair_base}"
  local -r head="${pair_head}"
  write_pre_commit "${base}" "https://github.com/gitleaks/gitleaks|${SHA_A}  # frozen: v8.30.1"
  write_pre_commit "${head}" "https://github.com/gitleaks/gitleaks|${SHA_B}  # frozen: v8.31.0"
  assert_case 'pre-commit rev bump passes' "${EXIT_OK}" '' "${base}" "${head}"
}

# @description Adding and removing pins are one-sided keys, not repoints.
# @noargs
function case_add_and_remove() {
  new_pair 'add-remove'
  local -r base="${pair_base}"
  local -r head="${pair_head}"
  write_workflow "${base}" "${WORKFLOW}" "actions/checkout@${SHA_A} # v7.0.1"
  write_workflow "${head}" "${WORKFLOW}" "actions/checkout@${SHA_A} # v7.0.1" "actions/cache@${SHA_C} # v6.1.0"
  assert_case 'added pin passes' "${EXIT_OK}" '' "${base}" "${head}"
  assert_case 'removed pin passes' "${EXIT_OK}" '' "${head}" "${base}"
}

# @description The reason the key omits the filename: a workflow renamed in the
# same PR that repoints a pin must still be caught, not read as an add plus a
# remove in two different files.
# @noargs
function case_rename_hides_repoint() {
  new_pair 'rename'
  local -r base="${pair_base}"
  local -r head="${pair_head}"
  write_workflow "${base}" "${WORKFLOW}" "actions/checkout@${SHA_A} # v7.0.1"
  write_workflow "${head}" 'build.yaml' "actions/checkout@${SHA_B} # v7.0.1"
  assert_case 'rename does not hide a repoint' "${EXIT_REPOINT}" "${REPOINT_MSG}" "${base}" "${head}"
}

# @description The same pin in two workflows, repointed in only one of them.
# The key's SHA set differs between sides, so it must still fail.
# @noargs
function case_partial_repoint() {
  new_pair 'partial'
  local -r base="${pair_base}"
  local -r head="${pair_head}"
  write_workflow "${base}" "${WORKFLOW}" "actions/checkout@${SHA_A} # v7.0.1"
  write_workflow "${base}" 'link.yaml' "actions/checkout@${SHA_A} # v7.0.1"
  write_workflow "${head}" "${WORKFLOW}" "actions/checkout@${SHA_A} # v7.0.1"
  write_workflow "${head}" 'link.yaml' "actions/checkout@${SHA_B} # v7.0.1"
  assert_case 'repoint in one of two files fails' "${EXIT_REPOINT}" "${REPOINT_MSG}" "${base}" "${head}"
}

# @description A pin repointed inside a composite action must fail like one in
# a workflow. The anchor pins make both sides scannable without the composite
# action, so an unscanned one would pass.
# @noargs
function case_composite_repoint() {
  new_pair 'composite-repoint'
  write_anchor_pins "${pair_base}" "${pair_head}"
  write_composite "${pair_base}" "${COMPOSITE_PATH}" "${CACHE_ACTION}@${SHA_A} # v7.0.2"
  write_composite "${pair_head}" "${COMPOSITE_PATH}" "${CACHE_ACTION}@${SHA_B} # v7.0.2"
  assert_case 'composite action repoint fails' "${EXIT_REPOINT}" "${REPOINT_MSG}: ${CACHE_ACTION} (v7.0.2)" \
    "${pair_base}" "${pair_head}"
}

# @description A real release of an action pinned in a composite action moves
# both the SHA and the label. Must pass, with the pin counted.
# @noargs
function case_composite_bump() {
  new_pair 'composite-bump'
  write_anchor_pins "${pair_base}" "${pair_head}"
  write_composite "${pair_base}" "${COMPOSITE_PATH}" "${CACHE_ACTION}@${SHA_A} # v7.0.2"
  write_composite "${pair_head}" "${COMPOSITE_PATH}" "${CACHE_ACTION}@${SHA_B} # v7.0.3"
  assert_case 'composite action bump passes' "${EXIT_OK}" "${TWO_PINS_BANNER}" "${pair_base}" "${pair_head}"
}

# @description GitHub also accepts the `.yaml` name for a composite action.
# @noargs
function case_composite_yaml_repoint() {
  new_pair 'composite-yaml-repoint'
  write_anchor_pins "${pair_base}" "${pair_head}"
  write_composite "${pair_base}" "${COMPOSITE_PATH%.yml}.yaml" "${CACHE_ACTION}@${SHA_A} # v7.0.2"
  write_composite "${pair_head}" "${COMPOSITE_PATH%.yml}.yaml" "${CACHE_ACTION}@${SHA_B} # v7.0.2"
  assert_case 'composite action.yaml repoint fails' "${EXIT_REPOINT}" "${REPOINT_MSG}: ${CACHE_ACTION} (v7.0.2)" \
    "${pair_base}" "${pair_head}"
}

# @description The shared preset reads tool pins in workflows only, so a
# renovate comment in a composite action is not held to the preset's shape: the
# comment below would exit 2 in a workflow.
# @noargs
function case_composite_tool_pins_not_read() {
  new_pair 'composite-tool-pins'
  write_anchor_pins "${pair_base}" "${pair_head}"
  write_composite "${pair_head}" "${COMPOSITE_PATH}" "${CACHE_ACTION}@${SHA_A} # v7.0.2"
  printf '%s\n' "${PRE_COMMIT_COMMENT}" >> "${pair_head}/${COMPOSITE_PATH}"
  assert_case 'composite action does not read tool pins' "${EXIT_OK}" "${TWO_PINS_BANNER}" \
    "${pair_base}" "${pair_head}"
}

# @description A local composite action has no upstream tag to repoint and must
# not be mistaken for an unparsable pin.
# @noargs
function case_local_action_ignored() {
  new_pair 'local-action'
  local -r base="${pair_base}"
  local -r head="${pair_head}"
  write_workflow "${base}" "${WORKFLOW}" './.github/actions/setup'
  write_workflow "${head}" "${WORKFLOW}" './.github/actions/setup'
  write_anchor_pins "${base}" "${head}"
  assert_case 'local composite action ignored' "${EXIT_OK}" "${ONE_PIN}" "${base}" "${head}"
}

# @description A pin shape the gate cannot parse is a silent coverage gap, so
# it must die loud (exit 2) rather than compare as a no-op.
# @noargs
function case_unparsable_pin_dies() {
  new_pair 'unparsable'
  local -r base="${pair_base}"
  local -r head="${pair_head}"
  write_workflow "${base}" "${WORKFLOW}" 'actions/checkout@v7'
  write_workflow "${head}" "${WORKFLOW}" 'actions/checkout@v7'
  assert_case 'tag-shaped pin dies loud' "${EXIT_CANNOT_RUN}" 'unrecognized uses: pin shape' "${base}" "${head}"
}

# @description A rev with no `# frozen:` comment carries no version to key on,
# so it must die rather than go silently uncovered.
# @noargs
function case_rev_without_frozen_dies() {
  new_pair 'rev-no-frozen'
  local -r base="${pair_base}"
  local -r head="${pair_head}"
  write_pre_commit "${base}" "https://github.com/x/y|${SHA_A}"
  write_pre_commit "${head}" "https://github.com/x/y|${SHA_A}"
  assert_case 'rev without frozen comment dies loud' "${EXIT_CANNOT_RUN}" \
    "without a 40-hex SHA and '# frozen:' version" "${base}" "${head}"
}

# @description A floating-major label cannot be judged offline, so a moved SHA
# under one is reported rather than silently allowed.
# @noargs
function case_floating_major_reported() {
  new_pair 'floating'
  local -r base="${pair_base}"
  local -r head="${pair_head}"
  write_workflow "${base}" "${WORKFLOW}" "actions/checkout@${SHA_A} # v7"
  write_workflow "${head}" "${WORKFLOW}" "actions/checkout@${SHA_B} # v7"
  assert_case 'floating-major move is reported' "${EXIT_REPOINT}" 'floating-major label outside this gate' \
    "${base}" "${head}"
}

# @description A pin whose SHA is written in upper case is the same pin; case
# must not read as a repoint.
# @noargs
function case_sha_case_insensitive() {
  new_pair 'sha-case'
  local -r base="${pair_base}"
  local -r head="${pair_head}"
  write_workflow "${base}" "${WORKFLOW}" "actions/checkout@${SHA_A^^} # v7.0.1"
  write_workflow "${head}" "${WORKFLOW}" "actions/checkout@${SHA_A} # v7.0.1"
  assert_case 'SHA letter case is not a repoint' "${EXIT_OK}" '' "${base}" "${head}"
}

# @description The `entry:` regex in this repo's own no-unpinned-precommit-revs
# hook contains the text `rev:`. It must not be parsed as a pin line.
# @noargs
function case_entry_regex_not_a_pin() {
  new_pair 'entry-regex'
  local -r base="${pair_base}"
  local -r head="${pair_head}"
  cat > "${base}/${PRE_COMMIT_FILE}" << 'YAML'
repos:
  - repo: local
    hooks:
      - id: no-unpinned
        entry: '^\s*rev:(?![ \t]*[0-9a-fA-F]{40})'
YAML
  cp -- "${base}/${PRE_COMMIT_FILE}" "${head}/${PRE_COMMIT_FILE}"
  write_anchor_pins "${base}" "${head}"
  assert_case "a hook's entry: regex is not a pin" "${EXIT_OK}" "${ONE_PIN}" "${base}" "${head}"
}

# @description Write the workflow file with the given `env:` block lines,
# verbatim. Tool pins live in env blocks, so the cases build them line by line.
# @arg $1 tree root
# @arg $@ remaining args are env block lines, each already indented two spaces
function write_workflow_env() {
  local -r root="$1"
  shift
  mkdir --parents -- "${root}/${WORKFLOW_DIR}"
  {
    printf 'name: T\non:\n  push:\nenv:\n'
    printf '%s\n' "$@"
    printf 'jobs:\n  j:\n    runs-on: ubuntu-latest\n    steps:\n'
    printf '      - run: echo PAYLOAD_RAN\n'
  } > "${root}/${WORKFLOW_PATH}"
}

# @description Write the workflow file with an annotated chezmoi tool pin: the
# renovate comment, the version line, and the sha256 line directly after it.
# @arg $1 tree root
# @arg $2 version
# @arg $3 sha256
function write_chezmoi_pin() {
  local -r root="$1"
  local -r version="$2"
  local -r sha="$3"
  write_workflow_env "${root}" "${CHEZMOI_COMMENT}" "  CHEZMOI_VERSION: ${version}" "  CHEZMOI_SHA256: ${sha}"
}

# @description An unchanged tool pin passes and is counted.
# @noargs
function case_tool_clean() {
  new_pair 'tool-clean'
  write_chezmoi_pin "${pair_base}" "${TOOL_VERSION}" "${SHA256_A}"
  write_chezmoi_pin "${pair_head}" "${TOOL_VERSION}" "${SHA256_A}"
  assert_case 'unchanged tool pin passes' "${EXIT_OK}" "${ONE_PIN} across 1 file(s)" "${pair_base}" "${pair_head}"
}

# @description The core tool case: a re-uploaded release asset changes the
# sha256 under an unchanged version.
# @noargs
function case_tool_repoint() {
  new_pair 'tool-repoint'
  write_chezmoi_pin "${pair_base}" "${TOOL_VERSION}" "${SHA256_A}"
  write_chezmoi_pin "${pair_head}" "${TOOL_VERSION}" "${SHA256_B}"
  assert_case 'tool sha256 moved under same version fails' "${EXIT_REPOINT}" \
    "${REPOINT_MSG}: github-release-attachments:twpayne/chezmoi (${TOOL_VERSION})" \
    "${pair_base}" "${pair_head}"
}

# @description A real release moves both version and sha256. Must pass.
# @noargs
function case_tool_bump() {
  new_pair 'tool-bump'
  write_chezmoi_pin "${pair_base}" "${TOOL_VERSION}" "${SHA256_A}"
  write_chezmoi_pin "${pair_head}" 'v2.75.0' "${SHA256_B}"
  assert_case 'tool version bump passes' "${EXIT_OK}" '' "${pair_base}" "${pair_head}"
}

# @description A version-only pin has no digest to repoint; a bump passes.
# @noargs
function case_tool_version_only() {
  new_pair 'tool-version-only'
  write_workflow_env "${pair_base}" "${PRE_COMMIT_COMMENT}" '  PRE_COMMIT_VERSION: 4.6.0'
  write_workflow_env "${pair_head}" "${PRE_COMMIT_COMMENT}" '  PRE_COMMIT_VERSION: 4.7.0'
  write_anchor_pins "${pair_base}" "${pair_head}"
  assert_case 'version-only tool pin bump passes' "${EXIT_OK}" "${ONE_PIN}" "${pair_base}" "${pair_head}"
}

# @description A sha256 separated from its version line is skipped by
# Renovate's regex, so its bumps would be invisible: the head side dies.
# @noargs
function case_tool_orphan_sha256_dies() {
  new_pair 'tool-orphan'
  write_chezmoi_pin "${pair_base}" "${TOOL_VERSION}" "${SHA256_A}"
  write_workflow_env "${pair_head}" "${ORPHAN_SHA_LINES[@]}"
  assert_case 'orphan sha256 dies loud' "${EXIT_CANNOT_RUN}" "${WORKFLOW_PATH}" "${pair_base}" "${pair_head}"
}

# @description A renovate comment not followed by a version line is a pin the
# preset regex skips: the head side dies.
# @noargs
function case_tool_comment_without_version_dies() {
  new_pair 'tool-comment-no-version'
  write_workflow_env "${pair_base}" "${PLAIN_ENV_LINE}"
  write_workflow_env "${pair_head}" "${PRE_COMMIT_COMMENT}" "${PLAIN_ENV_LINE}"
  assert_case 'renovate comment without a version line dies loud' "${EXIT_CANNOT_RUN}" "${WORKFLOW_PATH}" \
    "${pair_base}" "${pair_head}"
}

# @description Shape errors are enforced on the head side only: the PR that
# reshapes a pin is compared against a base that still has the old shape.
# @noargs
function case_tool_base_shape_ignored() {
  new_pair 'tool-base-shape'
  write_workflow_env "${pair_base}" "${ORPHAN_SHA_LINES[@]}"
  write_chezmoi_pin "${pair_head}" "${TOOL_VERSION}" "${SHA256_A}"
  assert_case 'old-shape base pin is not an error' "${EXIT_OK}" '' "${pair_base}" "${pair_head}"
}

# @description A `_VERSION` env var with no renovate comment is not a tool pin.
# @noargs
function case_tool_unannotated_version_ignored() {
  new_pair 'tool-unannotated'
  write_workflow_env "${pair_base}" '  FOO_VERSION: 1'
  write_workflow_env "${pair_head}" '  FOO_VERSION: 2'
  write_anchor_pins "${pair_base}" "${pair_head}"
  assert_case 'unannotated _VERSION is ignored' "${EXIT_OK}" "${ONE_PIN}" "${pair_base}" "${pair_head}"
}

# @description sha256 letter case is not a repoint.
# @noargs
function case_tool_sha_case_insensitive() {
  new_pair 'tool-sha-case'
  write_chezmoi_pin "${pair_base}" "${TOOL_VERSION}" "${SHA256_A^^}"
  write_chezmoi_pin "${pair_head}" "${TOOL_VERSION}" "${SHA256_A}"
  assert_case 'tool sha256 letter case is not a repoint' "${EXIT_OK}" '' "${pair_base}" "${pair_head}"
}

# @description Head-side tool pins in a shape the shared preset's regex does
# not match must die: Renovate would silently never update them. Each case
# below is a shape the preset rejects.
# @arg $1 case name
# @arg $@ remaining args are env block lines for the head side
function assert_tool_shape_dies() {
  local -r name="$1"
  shift
  new_pair "${name}"
  write_workflow_env "${pair_base}" "${PLAIN_ENV_LINE}"
  write_workflow_env "${pair_head}" "$@"
  assert_case "${name} dies loud" "${EXIT_CANNOT_RUN}" "${WORKFLOW_PATH}" "${pair_base}" "${pair_head}"
}

# @description A CRLF line ending defeats the preset's `\n`-anchored regex.
# @noargs
function case_tool_crlf_dies() {
  assert_tool_shape_dies 'tool-crlf' \
    "${CHEZMOI_COMMENT}"$'\r' \
    "  CHEZMOI_VERSION: ${TOOL_VERSION}"$'\r' \
    "  CHEZMOI_SHA256: ${SHA256_A}"$'\r'
}

# @description The preset captures only lowercase hex, so an uppercase sha256
# is never updated.
# @noargs
function case_tool_uppercase_sha_dies() {
  assert_tool_shape_dies 'tool-uppercase-sha' \
    "${CHEZMOI_COMMENT}" \
    "  CHEZMOI_VERSION: ${TOOL_VERSION}" \
    "  CHEZMOI_SHA256: ${SHA256_A^^}"
}

# @description The preset allows only an optional `versioning=` after depName.
# @noargs
function case_tool_extra_token_dies() {
  assert_tool_shape_dies 'tool-extra-token' \
    "${CHEZMOI_COMMENT}"' extractVersion=^v(.*)$' \
    "  CHEZMOI_VERSION: ${TOOL_VERSION}" \
    "  CHEZMOI_SHA256: ${SHA256_A}"
}

# @description The preset separates the comment's fields with single spaces.
# @noargs
function case_tool_tab_separator_dies() {
  assert_tool_shape_dies 'tool-tab-separator' \
    '  # renovate:'$'\t''datasource=github-release-attachments depName=twpayne/chezmoi' \
    "  CHEZMOI_VERSION: ${TOOL_VERSION}" \
    "  CHEZMOI_SHA256: ${SHA256_A}"
}

# @description The preset still captures the digest when a comment follows the
# sha256 value, so the gate must accept it and compare it.
# @noargs
function case_tool_sha_trailing_comment_accepted() {
  new_pair 'tool-sha-comment'
  local -ra pin=(
    "${CHEZMOI_COMMENT}"
    "  CHEZMOI_VERSION: ${TOOL_VERSION}"
    "  CHEZMOI_SHA256: ${SHA256_A}  # linux amd64"
  )
  write_workflow_env "${pair_base}" "${pin[@]}"
  write_workflow_env "${pair_head}" "${pin[@]}"
  assert_case 'comment after sha256 passes' "${EXIT_OK}" "${ONE_PIN}" "${pair_base}" "${pair_head}"
}

# @description A sha256 with a trailing comment is still compared: moving it
# under the same version is a repoint.
# @noargs
function case_tool_sha_trailing_comment_repoint() {
  new_pair 'tool-sha-comment-repoint'
  write_workflow_env "${pair_base}" \
    "${CHEZMOI_COMMENT}" \
    "  CHEZMOI_VERSION: ${TOOL_VERSION}" \
    "  CHEZMOI_SHA256: ${SHA256_A}  # x"
  write_workflow_env "${pair_head}" \
    "${CHEZMOI_COMMENT}" \
    "  CHEZMOI_VERSION: ${TOOL_VERSION}" \
    "  CHEZMOI_SHA256: ${SHA256_B}  # x"
  assert_case 'commented sha256 repoint fails' "${EXIT_REPOINT}" "${REPOINT_MSG}" "${pair_base}" "${pair_head}"
}

# @description A comment after the version value ends the preset's match
# before the sha256 line, so Renovate would bump the version alone: dies.
# @noargs
function case_tool_version_comment_with_sha_dies() {
  assert_tool_shape_dies 'tool-version-comment-sha' \
    "${CHEZMOI_COMMENT}" \
    "  CHEZMOI_VERSION: ${TOOL_VERSION}  # note" \
    "  CHEZMOI_SHA256: ${SHA256_A}"
}

# @description With no sha256 below it, a commented version line is fine.
# @noargs
function case_tool_version_comment_without_sha_accepted() {
  new_pair 'tool-version-comment'
  local -ra pin=("${PRE_COMMIT_COMMENT}" '  PRE_COMMIT_VERSION: 4.7.0  # note')
  write_workflow_env "${pair_base}" "${pin[@]}"
  write_workflow_env "${pair_head}" "${pin[@]}"
  write_anchor_pins "${pair_base}" "${pair_head}"
  assert_case 'commented version-only pin passes' "${EXIT_OK}" "${ONE_PIN}" "${pair_base}" "${pair_head}"
}

# @description `versioning=` is part of the preset's grammar and must pass.
# @noargs
function case_tool_versioning_accepted() {
  new_pair 'tool-versioning'
  local -ra pin=(
    "${CHEZMOI_COMMENT} versioning=semver"
    "  CHEZMOI_VERSION: ${TOOL_VERSION}"
    "  CHEZMOI_SHA256: ${SHA256_A}"
  )
  write_workflow_env "${pair_base}" "${pin[@]}"
  write_workflow_env "${pair_head}" "${pin[@]}"
  assert_case 'tool pin with versioning= passes' "${EXIT_OK}" "${ONE_PIN}" "${pair_base}" "${pair_head}"
}

# @description Commit everything in a scratch git repo's worktree.
# @arg $1 repo path
# @arg $2 commit message
function commit_all() {
  local -r repo="$1"
  local -r message="$2"
  git -C "${repo}" add --all
  # Identity and signing forced off so the suite does not depend on (or trip
  # over) the developer's global git config.
  git -C "${repo}" \
    -c user.name='T' -c user.email='t@example.invalid' -c commit.gpgsign=false \
    commit --quiet --message="${message}"
}

# @description Build a scratch git repo whose HEAD commit holds the given
# workflow pin and pre-commit pin, and print its path. The worktree is left
# matching HEAD; a caller mutates it to form the head side.
# @arg $1 directory name under tmp_root
# @arg $2 `uses:` value to commit
# @arg $3 pre-commit `url|revline` entry to commit
# @stdout the repo path
function new_git_repo() {
  local -r name="$1"
  local -r uses="$2"
  local -r entry="$3"
  local -r repo="${tmp_root}/${name}"
  mkdir --parents -- "${repo}"
  git -C "${repo}" init --quiet --initial-branch=main
  write_workflow "${repo}" "${WORKFLOW}" "${uses}"
  write_pre_commit "${repo}" "${entry}"
  commit_all "${repo}" 'base'
  mkdir --parents -- "${repo}/${CHECKER_REL%/*}"
  cp -- "${CHECKER}" "${repo}/${CHECKER_REL}"
  cp -- "${LOG_LIB}" "${repo}/${CHECKER_REL%/*}/"
  printf '%s\n' "${repo}"
}

# @description Run the checker against a real git ref rather than the
# BASE_DIR_OVERRIDE fixture path, and assert the outcome. This is the path CI
# uses — `git ls-tree` for the file list and `git show` for content — and
# nothing else in this suite reaches it.
# @arg $1 case name
# @arg $2 expected exit code
# @arg $3 substring the combined output must contain (empty to skip)
# @arg $4 repo path, whose worktree is the head side
# @arg $5 base ref
# @arg $6 directory to run the checker from (optional, default the repo path)
# @set passed incremented when the case passes
# @set failed incremented when the case fails
function assert_git_case() {
  local -r name="$1"
  local -r want_code="$2"
  local -r want_text="$3"
  local -r repo="$4"
  local -r base_ref="$5"
  local -r run_dir="${6:-${repo}}"
  local output
  local -i code=0
  output="$(cd -- "${run_dir}" && BASE_REF="${base_ref}" bash "${repo}/${CHECKER_REL}" 2>&1)" || code=$?
  readonly output
  record_verdict "${name}" "${want_code}" "${want_text}" "${code}" "${output}"
}

# @description An unmodified worktree against its own HEAD must pass, proving
# the git-ref file list and content reads both work.
# @noargs
function case_git_ref_clean() {
  local repo
  repo="$(new_git_repo 'git-clean' "actions/checkout@${SHA_A} # v7.0.1" \
    "https://github.com/x/y|${SHA_B}  # frozen: v1.0.0")"
  readonly repo
  assert_git_case 'git-ref base: clean tree passes' "${EXIT_OK}" "${TWO_PINS_BANNER}" "${repo}" "${HEAD_REF}"
}

# @description A pre-commit rev repoint seen through the git-ref path. Uses the
# pre-commit file specifically: if the git-side file list ever stops treating
# .pre-commit-config.yaml as scanned, its base content reads as absent, the pin
# goes one-sided, and the repoint passes — which this case is here to catch.
# @noargs
function case_git_ref_repoint() {
  local repo
  repo="$(new_git_repo 'git-repoint' "actions/checkout@${SHA_A} # v7.0.1" \
    "https://github.com/x/y|${SHA_B}  # frozen: v1.0.0")"
  readonly repo
  write_pre_commit "${repo}" "https://github.com/x/y|${SHA_C}  # frozen: v1.0.0"
  assert_git_case 'git-ref base: pre-commit repoint fails' "${EXIT_REPOINT}" \
    "${REPOINT_MSG}: https://github.com/x/y (v1.0.0)" "${repo}" "${HEAD_REF}"
}

# @description Commit a file's pin in a scratch repo, repoint it in the
# worktree, and assert that the gate fails. The base file list comes from
# `git ls-tree` and the head one from the file system, so a path only one of
# them recognises makes the pin one-sided and the repoint passes.
# @arg $1 case name
# @arg $2 directory name under tmp_root
# @arg $3 path of the action file to pin in, relative to the repo root
function assert_git_composite_repoint() {
  local -r name="$1"
  local -r repo_name="$2"
  local -r path="$3"
  local repo
  repo="$(new_git_repo "${repo_name}" "actions/checkout@${SHA_A} # v7.0.1" \
    "https://github.com/x/y|${SHA_B}  # frozen: v1.0.0")"
  readonly repo
  # Git's default, set so the user's git config cannot turn it off: ls-tree
  # quotes a path holding unusual bytes unless told otherwise.
  git -C "${repo}" config core.quotePath true
  write_composite "${repo}" "${path}" "${CACHE_ACTION}@${SHA_A} # v7.0.2"
  commit_all "${repo}" 'composite'
  write_composite "${repo}" "${path}" "${CACHE_ACTION}@${SHA_B} # v7.0.2"
  assert_git_case "${name}" "${EXIT_REPOINT}" "${REPOINT_MSG}: ${CACHE_ACTION} (v7.0.2)" "${repo}" "${HEAD_REF}"
}

# @description A composite action repoint seen through the git-ref path, for
# every kind of path an action file can have.
# @noargs
function case_git_ref_composite_repoint() {
  assert_git_composite_repoint 'git-ref base: composite repoint fails' 'git-composite' "${COMPOSITE_PATH}"
  assert_git_composite_repoint 'git-ref base: dot-prefixed action repoint fails' 'git-composite-dot' \
    "${ACTIONS_DIR}/.setup/action.yml"
  assert_git_composite_repoint 'git-ref base: non-ASCII action repoint fails' 'git-composite-non-ascii' \
    "${ACTIONS_DIR}/sétup/action.yml"
  assert_git_composite_repoint 'git-ref base: invalid UTF-8 action repoint fails' 'git-composite-invalid-utf8' \
    "${ACTIONS_DIR}/"$'a\xffb/action.yml'
  assert_git_composite_repoint 'git-ref base: newline action repoint fails' 'git-composite-newline' \
    "${ACTIONS_DIR}/"$'a\nb/action.yml'
  assert_git_composite_repoint 'git-ref base: nested action repoint fails' 'git-composite-nested' \
    "${ACTIONS_DIR}/a/b/action.yml"
  assert_git_composite_repoint 'git-ref base: top-level action repoint fails' 'git-composite-top' \
    "${ACTIONS_DIR}/action.yml"
}

# @description A dot-prefixed workflow file is scanned on both sides.
# @noargs
function case_git_ref_dot_workflow_repoint() {
  local -r dot_workflow='.x.yaml'
  local repo
  repo="$(new_git_repo 'git-dot-workflow' "actions/checkout@${SHA_A} # v7.0.1" \
    "https://github.com/x/y|${SHA_B}  # frozen: v1.0.0")"
  readonly repo
  write_workflow "${repo}" "${dot_workflow}" "${CACHE_ACTION}@${SHA_A} # v7.0.2"
  commit_all "${repo}" 'dot workflow'
  write_workflow "${repo}" "${dot_workflow}" "${CACHE_ACTION}@${SHA_B} # v7.0.2"
  assert_git_case 'git-ref base: dot-prefixed workflow repoint fails' "${EXIT_REPOINT}" \
    "${REPOINT_MSG}: ${CACHE_ACTION} (v7.0.2)" "${repo}" "${HEAD_REF}"
}

# @description GitHub runs only the workflows directly under
# .github/workflows/, so a file in a subdirectory is not scanned.
# @noargs
function case_nested_workflow_ignored() {
  local -r nested_dir='nested'
  new_pair 'nested-workflow'
  write_anchor_pins "${pair_base}" "${pair_head}"
  mkdir -- "${pair_base}/${WORKFLOW_DIR}/${nested_dir}" "${pair_head}/${WORKFLOW_DIR}/${nested_dir}"
  write_workflow "${pair_base}" "${nested_dir}/${WORKFLOW}" "${CACHE_ACTION}@${SHA_A} # v7.0.2"
  write_workflow "${pair_head}" "${nested_dir}/${WORKFLOW}" "${CACHE_ACTION}@${SHA_B} # v7.0.2"
  assert_case 'workflow in a subdirectory is ignored' "${EXIT_OK}" "${ONE_PIN} across 1 file(s)" \
    "${pair_base}" "${pair_head}"
}

# @description An unresolvable base ref is an operational failure, never a
# clean verdict: a gate that cannot read the base must not report "OK".
# @noargs
function case_git_ref_missing_dies() {
  local repo
  repo="$(new_git_repo 'git-missing' "actions/checkout@${SHA_A} # v7.0.1" \
    "https://github.com/x/y|${SHA_B}  # frozen: v1.0.0")"
  readonly repo
  assert_git_case 'git-ref base: unresolvable ref dies loud' "${EXIT_CANNOT_RUN}" 'cannot resolve' \
    "${repo}" 'refs/remotes/origin/nope'
}

# @description Write a .pre-commit-config.yaml whose last line is the `rev:`
# pin, with its hooks above it, so a reader that drops an unterminated last
# line loses the pin.
# @arg $1 tree root
# @arg $2 rev SHA
# @arg $3 text after the `rev:` line: a newline, or empty for none
function write_pre_commit_rev_last() {
  local -r root="$1"
  local -r sha="$2"
  local -r end="$3"
  printf 'repos:\n  - repo: https://github.com/x/y\n    hooks:\n      - id: h\n    rev: %s  # frozen: v1.0.0%s' \
    "${sha}" "${end}" > "${root}/${PRE_COMMIT_FILE}"
}

# @description A repoint on the last line of the pre-commit file must fail:
# the base side's content comes back without its trailing newline, so a reader
# that drops an unterminated last line loses the base pin and the repoint goes
# one-sided.
# @noargs
function case_last_line_rev_repoint() {
  new_pair 'last-line-rev'
  write_pre_commit_rev_last "${pair_base}" "${SHA_A}" $'\n'
  write_pre_commit_rev_last "${pair_head}" "${SHA_B}" $'\n'
  assert_case 'last-line rev repoint fails' "${EXIT_REPOINT}" \
    "${REPOINT_MSG}: https://github.com/x/y (v1.0.0)" "${pair_base}" "${pair_head}"
}

# @description The same last-line repoint through the git-ref path, where the
# base content comes from `git show`.
# @noargs
function case_git_ref_last_line_rev_repoint() {
  local repo
  repo="$(new_git_repo 'git-last-line-rev' "actions/checkout@${SHA_A} # v7.0.1" \
    "https://github.com/x/y|${SHA_B}  # frozen: v1.0.0")"
  readonly repo
  write_pre_commit_rev_last "${repo}" "${SHA_A}" $'\n'
  commit_all "${repo}" 'rev last'
  write_pre_commit_rev_last "${repo}" "${SHA_B}" $'\n'
  assert_git_case 'git-ref base: last-line rev repoint fails' "${EXIT_REPOINT}" \
    "${REPOINT_MSG}: https://github.com/x/y (v1.0.0)" "${repo}" "${HEAD_REF}"
}

# @description A head pre-commit file with no trailing newline keeps its last
# `rev:` pin: dropped, the repoint would go one-sided.
# @noargs
function case_head_unterminated_rev_repoint() {
  new_pair 'head-unterminated-rev'
  write_pre_commit "${pair_base}" "https://github.com/x/y|${SHA_A}  # frozen: v1.0.0"
  write_pre_commit_rev_last "${pair_head}" "${SHA_B}" ''
  assert_case 'unterminated head rev repoint fails' "${EXIT_REPOINT}" \
    "${REPOINT_MSG}: https://github.com/x/y (v1.0.0)" "${pair_base}" "${pair_head}"
}

# @description A head workflow with no trailing newline keeps its last `uses:`
# pin.
# @noargs
function case_head_unterminated_uses_repoint() {
  new_pair 'head-unterminated-uses'
  write_workflow "${pair_base}" "${WORKFLOW}" "actions/checkout@${SHA_A} # v7.0.1"
  mkdir --parents -- "${pair_head}/${WORKFLOW_DIR}"
  printf 'jobs:\n  j:\n    steps:\n      - uses: actions/checkout@%s # v7.0.1' "${SHA_B}" \
    > "${pair_head}/${WORKFLOW_PATH}"
  assert_case 'unterminated head uses repoint fails' "${EXIT_REPOINT}" \
    "${REPOINT_MSG}: actions/checkout (v7.0.1)" "${pair_base}" "${pair_head}"
}

# @description A head workflow with no trailing newline keeps a tool pin whose
# sha256 line is its last line.
# @noargs
function case_head_unterminated_tool_repoint() {
  new_pair 'head-unterminated-tool'
  write_chezmoi_pin "${pair_base}" "${TOOL_VERSION}" "${SHA256_A}"
  mkdir --parents -- "${pair_head}/${WORKFLOW_DIR}"
  printf 'env:\n%s\n  CHEZMOI_VERSION: %s\n  CHEZMOI_SHA256: %s' "${CHEZMOI_COMMENT}" "${TOOL_VERSION}" "${SHA256_B}" \
    > "${pair_head}/${WORKFLOW_PATH}"
  assert_case 'unterminated head tool pin repoint fails' "${EXIT_REPOINT}" \
    "${REPOINT_MSG}: github-release-attachments:twpayne/chezmoi (${TOOL_VERSION})" "${pair_base}" "${pair_head}"
}

# @description Make a fixture file or directory unreadable, failing the case
# outright when it stays readable (as under root): a readable fixture would let
# the unreadable-path cases pass without reaching the read error they guard.
# @arg $1 path to make unreadable
# @exitcode 0 the path is now unreadable
# @exitcode 1 the path is still readable
function make_unreadable() {
  local -r path="$1"
  chmod "${UNREADABLE_MODE}" -- "${path}"
  [[ ! -r "${path}" ]]
}

# @description A base file that is listed but cannot be read must stop the
# gate: read as empty, its pins vanish, the repoint below goes one-sided, and
# the gate reports OK.
# @noargs
function case_unreadable_base_file() {
  local -r name='unreadable base file exits 2'
  new_pair 'unreadable-base'
  write_workflow "${pair_base}" "${WORKFLOW}" "actions/checkout@${SHA_A} # v7.0.1"
  write_workflow "${pair_head}" "${WORKFLOW}" "actions/checkout@${SHA_B} # v7.0.1"
  if ! make_unreadable "${pair_base}/${WORKFLOW_PATH}"; then
    record_failure "${name}" 'fixture is still readable'
    return 0
  fi
  assert_case "${name}" "${EXIT_CANNOT_RUN}" "${CANNOT_READ_MSG}" "${pair_base}" "${pair_head}"
}

# @description A head file that cannot be read must stop the gate with exit 2,
# not skip the file's pins and not exit 1 (which means "pin repointed").
# @noargs
function case_unreadable_head_file() {
  local -r name='unreadable head file exits 2'
  new_pair 'unreadable-head'
  write_workflow "${pair_base}" "${WORKFLOW}" "actions/checkout@${SHA_A} # v7.0.1"
  write_workflow "${pair_head}" "${WORKFLOW}" "actions/checkout@${SHA_B} # v7.0.1"
  if ! make_unreadable "${pair_head}/${WORKFLOW_PATH}"; then
    record_failure "${name}" 'fixture is still readable'
    return 0
  fi
  assert_case "${name}" "${EXIT_CANNOT_RUN}" "${CANNOT_READ_MSG}" "${pair_base}" "${pair_head}"
}

# @description A directory that cannot be listed must stop the gate: read as
# empty, the pins below it go unseen and the gate reports OK.
# @noargs
function case_unlistable_head_directory() {
  local -r name='unlistable head directory exits 2'
  new_pair 'unlistable-head'
  local -r directory="${pair_head}/${COMPOSITE_PATH%/*}"
  write_anchor_pins "${pair_base}" "${pair_head}"
  write_composite "${pair_base}" "${COMPOSITE_PATH}" "${CACHE_ACTION}@${SHA_A} # v7.0.2"
  write_composite "${pair_head}" "${COMPOSITE_PATH}" "${CACHE_ACTION}@${SHA_B} # v7.0.2"
  if make_unreadable "${directory}"; then
    assert_case "${name}" "${EXIT_CANNOT_RUN}" 'cannot list' "${pair_base}" "${pair_head}"
  else
    record_failure "${name}" 'fixture is still readable'
  fi
  # Listable again, so the suite can remove its temp root.
  chmod "${READABLE_DIR_MODE}" -- "${directory}"
}

# @description Repoint a composite action pin on the head side, move one path
# of the head tree elsewhere, leave a symlink in its place, and assert that the
# gate exits 2 naming the symlink.
# @arg $1 case name
# @arg $2 directory name under tmp_root
# @arg $3 path to replace with a symlink, relative to the head root
function assert_head_symlink_dies() {
  local -r name="$1"
  local -r pair_name="$2"
  local -r link="$3"
  new_pair "${pair_name}"
  write_anchor_pins "${pair_base}" "${pair_head}"
  # Keeps a pin on the head side when the whole of .github is a symlink.
  write_pre_commit "${pair_base}" "https://github.com/x/y|${SHA_C}  # frozen: v1.0.0"
  write_pre_commit "${pair_head}" "https://github.com/x/y|${SHA_C}  # frozen: v1.0.0"
  write_composite "${pair_base}" "${COMPOSITE_PATH}" "${CACHE_ACTION}@${SHA_A} # v7.0.2"
  write_composite "${pair_head}" "${COMPOSITE_PATH}" "${CACHE_ACTION}@${SHA_B} # v7.0.2"
  mv -- "${pair_head}/${link}" "${pair_head}/elsewhere"
  ln --symbolic --relative -- "${pair_head}/elsewhere" "${pair_head}/${link}"
  assert_case "${name}" "${EXIT_CANNOT_RUN}" "${SYMLINK_MSG}: ${link}" "${pair_base}" "${pair_head}"
}

# @description A symlink on the head side of a scanned tree must stop the gate:
# git does not list what is behind one, and shows a linked file as its link
# text, so the pins there have nothing to be compared with.
# @noargs
function case_head_symlinks_die() {
  assert_head_symlink_dies 'symlinked .github exits 2' 'symlink-github' '.github'
  assert_head_symlink_dies 'symlinked workflows directory exits 2' 'symlink-workflows' "${WORKFLOW_DIR}"
  assert_head_symlink_dies 'symlinked workflow file exits 2' 'symlink-workflow-file' \
    "${WORKFLOW_DIR}/${ANCHOR_WORKFLOW}"
  assert_head_symlink_dies 'symlinked actions directory exits 2' 'symlink-actions' "${ACTIONS_DIR}"
  assert_head_symlink_dies 'symlinked action directory exits 2' 'symlink-action-dir' "${COMPOSITE_PATH%/*}"
  assert_head_symlink_dies 'symlinked action file exits 2' 'symlink-action-file' "${COMPOSITE_PATH}"
}

# @description A symlink under .github/ but outside the scanned trees hides no
# pin and must pass.
# @noargs
function case_unscanned_symlink_passes() {
  new_pair 'symlink-unscanned'
  write_anchor_pins "${pair_base}" "${pair_head}"
  ln --symbolic -- 'workflows' "${pair_head}/.github/other"
  assert_case 'symlink outside the scanned trees passes' "${EXIT_OK}" "${ONE_PIN} across 1 file(s)" \
    "${pair_base}" "${pair_head}"
}

# @description A symlink on the base side is not an error: the change that
# replaces one with a real directory must be able to land.
# @noargs
function case_git_ref_symlink_removal_passes() {
  local -r action_dir="${COMPOSITE_PATH%/*}"
  local repo
  repo="$(new_git_repo 'git-symlink-removal' "actions/checkout@${SHA_A} # v7.0.1" \
    "https://github.com/x/y|${SHA_B}  # frozen: v1.0.0")"
  readonly repo
  mkdir -- "${repo}/${ACTIONS_DIR}"
  ln --symbolic -- '../../elsewhere' "${repo}/${action_dir}"
  commit_all "${repo}" 'symlink'
  rm -- "${repo}/${action_dir}"
  write_composite "${repo}" "${COMPOSITE_PATH}" "${CACHE_ACTION}@${SHA_A} # v7.0.2"
  assert_git_case 'git-ref base: replacing a symlink passes' "${EXIT_OK}" '3 pin(s) across 3 file(s)' \
    "${repo}" "${HEAD_REF}"
}

# @description A head side with no scanned file is no input, and a check with
# no input fails rather than reporting a clean run over nothing.
# @noargs
function case_zero_head_files() {
  new_pair 'zero-head-files'
  write_workflow "${pair_base}" "${WORKFLOW}" "actions/checkout@${SHA_A} # v7.0.1"
  assert_case 'zero head-side scanned files exits 2' "${EXIT_CANNOT_RUN}" "${NO_FILES_MSG}" \
    "${pair_base}" "${pair_head}"
}

# @description A base side with no scanned file would make every head pin
# one-sided, so nothing is compared: that fails too.
# @noargs
function case_zero_base_files() {
  new_pair 'zero-base-files'
  write_workflow "${pair_head}" "${WORKFLOW}" "actions/checkout@${SHA_A} # v7.0.1"
  assert_case 'zero base-side scanned files exits 2' "${EXIT_CANNOT_RUN}" "${NO_FILES_MSG}" \
    "${pair_base}" "${pair_head}"
}

# @description A head side whose scanned files hold no pin has compared
# nothing, so it fails like a side with no file.
# @noargs
function case_zero_head_pins() {
  new_pair 'zero-head-pins'
  write_workflow "${pair_base}" "${WORKFLOW}" "actions/checkout@${SHA_A} # v7.0.1"
  write_workflow_env "${pair_head}" "${PLAIN_ENV_LINE}"
  assert_case 'head side with files but no pin exits 2' "${EXIT_CANNOT_RUN}" "${NO_HEAD_PINS_MSG}" \
    "${pair_base}" "${pair_head}"
}

# @description The checker finds the repo from its own path, so running it
# from a subdirectory still scans the whole repo, on both sides.
# @noargs
function case_git_ref_other_directory() {
  local repo
  repo="$(new_git_repo 'git-other-dir' "actions/checkout@${SHA_A} # v7.0.1" \
    "https://github.com/x/y|${SHA_B}  # frozen: v1.0.0")"
  readonly repo
  assert_git_case 'run from another directory scans the repo' "${EXIT_OK}" "${TWO_PINS_BANNER}" \
    "${repo}" "${HEAD_REF}" "${repo}/${CHECKER_REL%/*}"
}

# @description Clear git's hook variables, then run every case and print the
# summary.
# @noargs
# @stdout one `ok` line per passing case, then the summary
# @stderr a `FAIL` line and the checker output for each failing case
# @exitcode 0 every case passed
# @exitcode 1 one or more cases failed
# @exitcode 2 the suite could not set itself up
function main() {
  trap suite::cleanup EXIT
  if ! tmp_root="$(mktemp --directory)"; then
    log::err 'cannot create a temp directory'
    exit "${EXIT_CANNOT_RUN}"
  fi
  # Git exports GIT_DIR, GIT_INDEX_FILE and friends to hooks, and this suite
  # runs as a pre-commit hook. Inherited, they make every `git -C <scratch>`
  # below act on the real repository instead: `git init` re-initialises it as
  # bare and the fixture commits land in it. Unset all of them first.
  git rev-parse --local-env-vars > "${tmp_root}/git-env-vars"
  local -a git_env_vars=()
  mapfile -t git_env_vars < "${tmp_root}/git-env-vars"
  local git_env_var
  for git_env_var in "${git_env_vars[@]}"; do
    unset "${git_env_var}"
  done

  case_clean
  case_action_repoint
  case_action_version_bump
  case_pre_commit_repoint
  case_pre_commit_bump
  case_add_and_remove
  case_rename_hides_repoint
  case_partial_repoint
  case_composite_repoint
  case_composite_bump
  case_composite_yaml_repoint
  case_composite_tool_pins_not_read
  case_local_action_ignored
  case_unparsable_pin_dies
  case_rev_without_frozen_dies
  case_floating_major_reported
  case_sha_case_insensitive
  case_entry_regex_not_a_pin
  case_tool_clean
  case_tool_repoint
  case_tool_bump
  case_tool_version_only
  case_tool_orphan_sha256_dies
  case_tool_comment_without_version_dies
  case_tool_base_shape_ignored
  case_tool_unannotated_version_ignored
  case_tool_sha_case_insensitive
  case_tool_crlf_dies
  case_tool_uppercase_sha_dies
  case_tool_extra_token_dies
  case_tool_tab_separator_dies
  case_tool_versioning_accepted
  case_tool_sha_trailing_comment_accepted
  case_tool_sha_trailing_comment_repoint
  case_tool_version_comment_with_sha_dies
  case_tool_version_comment_without_sha_accepted
  case_git_ref_clean
  case_git_ref_repoint
  case_git_ref_composite_repoint
  case_git_ref_dot_workflow_repoint
  case_nested_workflow_ignored
  case_git_ref_missing_dies
  case_unreadable_base_file
  case_unreadable_head_file
  case_unlistable_head_directory
  case_head_symlinks_die
  case_unscanned_symlink_passes
  case_git_ref_symlink_removal_passes
  case_zero_head_files
  case_zero_base_files
  case_zero_head_pins
  case_git_ref_other_directory
  case_last_line_rev_repoint
  case_git_ref_last_line_rev_repoint
  case_head_unterminated_rev_repoint
  case_head_unterminated_uses_repoint
  case_head_unterminated_tool_repoint

  printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
  if ((failed > 0)); then
    exit 1
  fi
}

if [[ ! -x "${CHECKER}" ]]; then
  log::err "checker not executable: ${CHECKER}"
  exit "${EXIT_CANNOT_RUN}"
fi

main "$@"
