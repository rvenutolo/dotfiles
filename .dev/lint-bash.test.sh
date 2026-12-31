#!/usr/bin/env bash

# @description Test suite for .dev/lint-bash.sh. Each case builds a scratch git
# repository, copies the linter into its `.dev/`, and runs it with stub
# `shellcheck`, `shfmt` and `chezmoi` first on PATH, so file discovery,
# template rendering and exit codes are observable without the real tools.
# Runs from the lint-bash-test pre-commit hook and by hand.
# @noargs
# @stdout one `ok` / `FAIL` line per case, then a summary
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
readonly LINTER="${SCRIPT_DIR}/lint-bash.sh"
# The library the linter sources from beside itself.
readonly LOG_LIB="${SCRIPT_DIR}/log.bash"
readonly EXIT_OK=0
readonly EXIT_LINT_FAILED=1
readonly EXIT_CANNOT_RUN=2
readonly BASH_SHEBANG='#!/usr/bin/env bash'
# Fixture content containing this marker fails the stub linters.
readonly FAIL_MARKER='LINT_FAIL'
# The stub chezmoi appends this line, so a linted template proves it was rendered.
readonly RENDER_MARKER='# RENDERED'
# The stub chezmoi writes the first to stderr on every successful render, the
# second when a render fails.
readonly RENDER_NOISE='stub render advisory'
readonly RENDER_ERROR='stub render error detail'
# Fixture content containing this marker makes the stub chezmoi fail.
readonly BREAK_MARKER='RENDER_BREAKS'
# run_lint's value for leaving CI unset.
readonly CI_UNSET='-'
# new_repo's modes: make the directory a git repository, or leave it plain.
readonly GIT_INIT='init'
readonly NO_GIT='plain'
readonly TOOL_PATH='bin/tool'
readonly TOOL_CONTENT="${BASH_SHEBANG}"$'\n# ID: tool'
# What the stub linters log for the tool fixture.
readonly TOOL_LINTED=$'shellcheck tool\nshfmt tool'
readonly SETUP_PATH='run_onchange_setup.tmpl'
readonly SETUP_CONTENT=$'{{- /* comment */ -}}\n'"${BASH_SHEBANG}"$'\n# ID: setup'
readonly SETUP_LINTED=$'shellcheck setup rendered\nshfmt setup rendered'
readonly NOTES_PATH='notes.txt'
readonly BROKEN_TEMPLATE='run_once_x.tmpl'
# The stub shfmt appends this line to a file it is told to --write.
readonly FORMAT_MARKER='# FORMATTED'

repo=''
linted=''
err=''
status=0

# @description Install the stub tools in tmp_root/bin. Each stub linter reads
# the file named by its last argument, or stdin when that is not a file, and
# appends `<tool> <id>` to tmp_root/linted, where id is the fixture's `# ID:`
# value with ` rendered` added when the content carries RENDER_MARKER. It
# exits 1 when the content contains FAIL_MARKER. The stub shfmt also writes its
# arguments, one per line, to tmp_root/shfmt-args, and appends FORMAT_MARKER to
# a file it is passed --write for. The stub chezmoi drops lines
# that are a whole `{{ ... }}` action and appends RENDER_MARKER; it writes
# RENDER_NOISE to stderr on success, and RENDER_ERROR and exits 1 when the
# content contains BREAK_MARKER. It writes its --source value to
# tmp_root/chezmoi-source.
# @noargs
function write_stubs() {
  local tool
  for tool in shellcheck shfmt; do
    cat > "${tmp_root}/bin/${tool}" << STUB
#!/usr/bin/env bash
set -Eeuo pipefail
last="\${!#}"
if [[ -f "\${last}" ]]; then
  content="\$(tr --delete '\\000' < "\${last}")"
else
  content="\$(tr --delete '\\000')"
fi
id="\$(sed --quiet 's/^# ID: //p' <<< "\${content}")"
if [[ "\${content}" == *'${RENDER_MARKER}'* ]]; then
  id+=' rendered'
fi
printf '%s %s\n' '${tool}' "\${id}" >> '${tmp_root}/linted'
if [[ '${tool}' == 'shfmt' ]]; then
  printf '%s\n' "\$@" > '${tmp_root}/shfmt-args'
fi
if [[ "\${content}" == *'${FAIL_MARKER}'* ]]; then
  exit 1
fi
if [[ " \$* " == *' --write '* ]]; then
  printf '%s\n' '${FORMAT_MARKER}' >> "\${last}"
fi
STUB
    chmod +x -- "${tmp_root}/bin/${tool}"
  done
  cat > "${tmp_root}/bin/chezmoi" << STUB
#!/usr/bin/env bash
set -Eeuo pipefail
if [[ "\$1" != 'execute-template' || "\$2" != '--source' ]]; then
  exit 1
fi
printf '%s\n' "\$3" > '${tmp_root}/chezmoi-source'
content="\$(cat)"
if [[ "\${content}" == *'${BREAK_MARKER}'* ]]; then
  printf '%s\n' '${RENDER_ERROR}' >&2
  exit 1
fi
printf '%s\n' '${RENDER_NOISE}' >&2
sed '/^{{.*}}\$/d' <<< "\${content}"
printf '%s\n' '${RENDER_MARKER}'
STUB
  chmod +x -- "${tmp_root}/bin/chezmoi"
}

# @description Create a fresh scratch directory holding a copy of the linter
# in .dev/ and make it the current repo. The copy stays untracked, so only fixtures count.
# @arg $1 name directory name under tmp_root
# @arg $2 git_mode GIT_INIT to make it a git repository, NO_GIT to leave it plain
function new_repo() {
  local -r name="$1"
  local -r git_mode="$2"
  repo="${tmp_root}/${name}"
  mkdir --parents -- "${repo}/.dev"
  cp -- "${LINTER}" "${repo}/.dev/lint-bash.sh"
  cp -- "${LOG_LIB}" "${repo}/.dev/"
  if [[ "${git_mode}" == "${GIT_INIT}" ]]; then
    git init --quiet -- "${repo}"
  fi
}

# @description Write a fixture file into repo and stage it.
# @arg $1 path path relative to repo
# @arg $2 content file content, written with a trailing newline
function add_fixture() {
  local -r path="$1"
  local -r content="$2"
  mkdir --parents -- "$(dirname -- "${repo}/${path}")"
  printf '%s\n' "${content}" > "${repo}/${path}"
  git -C "${repo}" add -- "${path}"
}

# @description Write a fixture file from a printf format, for content a bash
# string cannot hold (NUL bytes), and stage it.
# @arg $1 path path relative to repo
# @arg $2 format printf format producing the content
function add_raw_fixture() {
  local -r path="$1"
  local -r format="$2"
  mkdir --parents -- "$(dirname -- "${repo}/${path}")"
  # shellcheck disable=SC2059 # the format is the fixture content
  printf "${format}" > "${repo}/${path}"
  git -C "${repo}" add -- "${path}"
}

# @description Run repo's linter from a directory with the stubs first on
# PATH, capturing the stub log, stderr and exit status into linted, err and
# status.
# @arg $1 dir directory to run it from
# @arg $2 ci value for CI; CI_UNSET leaves it unset
# @arg $@ arguments for the linter, after the first two
function run_lint_from() {
  local -r dir="$1"
  local -r ci="$2"
  shift 2
  local -a env_args=("PATH=${tmp_root}/bin:${PATH}")
  if [[ "${ci}" != "${CI_UNSET}" ]]; then
    env_args+=("CI=${ci}")
  fi
  : > "${tmp_root}/linted"
  status=0
  (cd -- "${dir}" && env --unset=CI "${env_args[@]}" "${repo}/.dev/lint-bash.sh" "$@") \
    > /dev/null 2> "${tmp_root}/stderr" || status=$?
  linted="$(< "${tmp_root}/linted")"
  err="$(< "${tmp_root}/stderr")"
}

# @description Run repo's linter from repo; see run_lint_from.
# @arg $1 ci value for CI; CI_UNSET leaves it unset
# @arg $@ arguments for the linter, after the first
function run_lint() {
  run_lint_from "${repo}" "$@"
}

# @description Report a case that passes when status matches and linted
# contains every wanted line and none of the unwanted ones.
# @arg $1 name case name
# @arg $2 want_status expected exit status
# @arg $3 want newline-separated lines linted must contain
# @arg $4 unwanted id substring linted must not contain; empty for none
function expect() {
  local -r name="$1"
  local -r want_status="$2"
  local -r want="$3"
  local -r unwanted="$4"
  local ok='true'
  local -a wanted=()
  local line
  if ((status != want_status)); then
    ok='false'
  fi
  if [[ -n "${want}" ]]; then
    mapfile -t wanted <<< "${want}"
  fi
  for line in "${wanted[@]}"; do
    if [[ $'\n'"${linted}"$'\n' != *$'\n'"${line}"$'\n'* ]]; then
      ok='false'
    fi
  done
  if [[ -n "${unwanted}" && "${linted}" == *"${unwanted}"* ]]; then
    ok='false'
  fi
  suite::report "${name}" "${ok}" "status=${status} want=${want_status} linted=[${linted//$'\n'/; }] err=${err}"
}

# @description Record a case that passes when two strings are equal.
# @arg $1 name case name
# @arg $2 want expected string
# @arg $3 got actual string
function expect_equal() {
  local -r name="$1"
  local -r want="$2"
  local -r got="$3"
  local ok='false'
  if [[ "${got}" == "${want}" ]]; then
    ok='true'
  fi
  suite::report "${name}" "${ok}" "want=[${want//$'\n'/ | }] got=[${got//$'\n'/ | }] err=${err}"
}

# @description Run every case, print a summary, and exit non-zero on any failure.
# @noargs
function main() {
  local chezmoi_source
  # Git exports GIT_DIR, GIT_INDEX_FILE and friends to hooks, and this suite
  # runs as a pre-commit hook. Inherited, they make every git command on a
  # scratch repository act on the real one instead. Unset all of them first.
  local -a git_env_vars
  local git_env_var
  trap suite::cleanup EXIT
  if ! tmp_root="$(mktemp --directory)"; then
    log::err 'cannot create a temp directory'
    exit "${EXIT_CANNOT_RUN}"
  fi
  git rev-parse --local-env-vars > "${tmp_root}/git-env-vars"
  mapfile -t git_env_vars < "${tmp_root}/git-env-vars"
  for git_env_var in "${git_env_vars[@]}"; do
    unset "${git_env_var}"
  done
  mkdir --parents -- "${tmp_root}/bin"
  write_stubs

  new_repo extensionless "${GIT_INIT}"
  add_fixture "${TOOL_PATH}" "${TOOL_CONTENT}"
  add_fixture 'bin/other' $'#!/bin/bash\n# ID: other'
  run_lint "${CI_UNSET}"
  expect 'extensionless bash file is linted' "${EXIT_OK}" \
    $'shellcheck tool\nshfmt tool\nshellcheck other\nshfmt other' ''

  new_repo template "${GIT_INIT}"
  add_fixture "${SETUP_PATH}" "${SETUP_CONTENT}"
  run_lint "${CI_UNSET}"
  expect 'tmpl without .sh is rendered and linted' "${EXIT_OK}" "${SETUP_LINTED}" ''
  if [[ "${err}" != *"${RENDER_NOISE}"* ]]; then
    suite::report 'stderr of a successful render is not shown' 'true' ''
  else
    suite::report 'stderr of a successful render is not shown' 'false' "err=${err}"
  fi

  new_repo elsewhere "${GIT_INIT}"
  add_fixture "${SETUP_PATH}" "${SETUP_CONTENT}"
  add_fixture "${TOOL_PATH}" "${TOOL_CONTENT}"
  : > "${tmp_root}/chezmoi-source"
  run_lint_from "${tmp_root}" "${CI_UNSET}"
  expect 'run from another directory lints its own repository' "${EXIT_OK}" \
    "${SETUP_LINTED}"$'\n'"${TOOL_LINTED}" ''
  chezmoi_source="$(< "${tmp_root}/chezmoi-source")"
  if [[ "${chezmoi_source}" == "${repo}" ]]; then
    suite::report 'run from another directory renders with its own repository as source' 'true' ''
  else
    suite::report 'run from another directory renders with its own repository as source' 'false' \
      "source=${chezmoi_source} want=${repo}"
  fi

  # A grep that cannot search a template (exit 2) must not read as "no
  # shebang".
  new_repo grep-error "${GIT_INIT}"
  add_fixture "${SETUP_PATH}" "${SETUP_CONTENT}"
  add_fixture "${TOOL_PATH}" "${TOOL_CONTENT}"
  printf '#!/usr/bin/env bash\nexit 2\n' > "${tmp_root}/bin/grep"
  chmod +x -- "${tmp_root}/bin/grep"
  run_lint "${CI_UNSET}"
  rm --force -- "${tmp_root:?}/bin/grep"
  expect 'grep error on a template exits 2' "${EXIT_CANNOT_RUN}" '' 'setup'
  if [[ "${err}" == *"cannot read ${SETUP_PATH}"* ]]; then
    suite::report 'grep error names the template' 'true' ''
  else
    suite::report 'grep error names the template' 'false' "err=${err}"
  fi

  new_repo template-not-shell "${GIT_INIT}"
  add_fixture 'config.toml.tmpl' $'[section]\n# example: #!/usr/bin/env bash\n# ID: config\n'"${FAIL_MARKER}"
  add_fixture "${TOOL_PATH}" "${TOOL_CONTENT}"
  run_lint "${CI_UNSET}"
  expect 'tmpl mentioning a shebang but rendering to non-shell skipped' "${EXIT_OK}" \
    "${TOOL_LINTED}" 'config'

  new_repo binary "${GIT_INIT}"
  add_raw_fixture 'blob.bin' '\211BIN\000\000\001\n# ID: blob\n'
  add_raw_fixture 'bin/nul' '#!/usr/bin/env bash\n# ID: nul-script\n\000\n'
  run_lint "${CI_UNSET}"
  expect 'binary file skipped' "${EXIT_OK}" $'shellcheck nul-script\nshfmt nul-script' 'blob'
  if [[ "${err}" != *'null byte'* ]]; then
    suite::report 'NUL bytes read without a warning' 'true' ''
  else
    suite::report 'NUL bytes read without a warning' 'false' "err=${err}"
  fi

  new_repo symlink "${GIT_INIT}"
  add_fixture 'symlink_dot_link' "${BASH_SHEBANG}"$'\n# ID: link\n'"${FAIL_MARKER}"
  add_fixture 'symlink_dot_link.tmpl' "${BASH_SHEBANG}"$'\n# ID: link-tmpl\n'"${FAIL_MARKER}"
  add_fixture "${TOOL_PATH}" "${TOOL_CONTENT}"
  run_lint "${CI_UNSET}"
  expect 'symlink_ source skipped' "${EXIT_OK}" "${TOOL_LINTED}" 'link'

  new_repo non-bash "${GIT_INIT}"
  add_fixture "${NOTES_PATH}" $'# ID: notes\n'"${FAIL_MARKER}"
  add_fixture 'config.sh' $'# ID: no-shebang\n'"${FAIL_MARKER}"
  add_fixture 'script.py' $'#!/usr/bin/env python3\n# ID: python\n'"${FAIL_MARKER}"
  add_fixture "${TOOL_PATH}" "${TOOL_CONTENT}"
  run_lint "${CI_UNSET}"
  expect 'non-bash text file skipped' "${EXIT_OK}" "${TOOL_LINTED}" 'notes'
  expect 'sh file without a shebang skipped' "${EXIT_OK}" '' 'no-shebang'
  expect 'python script skipped' "${EXIT_OK}" '' 'python'

  new_repo posix "${GIT_INIT}"
  add_fixture 'path-helpers.sh' $'#!/usr/bin/env sh\n# ID: posix'
  add_fixture 'profile.sh.tmpl' $'#!/bin/sh\n# ID: posix-tmpl'
  run_lint "${CI_UNSET}"
  expect 'POSIX sh files are linted too' "${EXIT_OK}" \
    $'shellcheck posix\nshfmt posix\nshellcheck posix-tmpl rendered\nshfmt posix-tmpl rendered' ''

  new_repo not-git "${NO_GIT}"
  run_lint "${CI_UNSET}"
  expect 'git failure exits 2' "${EXIT_CANNOT_RUN}" '' ''

  new_repo no-bash "${GIT_INIT}"
  add_fixture "${NOTES_PATH}" '# ID: notes'
  run_lint "${CI_UNSET}"
  expect 'no bash files exits 2' "${EXIT_CANNOT_RUN}" '' ''

  new_repo lint-fail "${GIT_INIT}"
  add_fixture 'a-bad.sh' "${BASH_SHEBANG}"$'\n# ID: bad\n'"${FAIL_MARKER}"
  add_fixture 'b-good.sh' "${BASH_SHEBANG}"$'\n# ID: good'
  run_lint "${CI_UNSET}"
  expect 'lint failure exits 1' "${EXIT_LINT_FAILED}" $'shellcheck bad\nshellcheck good\nshfmt good' ''
  if [[ "${err}" == *'a-bad.sh'* ]]; then
    suite::report 'lint failure names the file' 'true' ''
  else
    suite::report 'lint failure names the file' 'false' "err=${err}"
  fi

  new_repo render-fail "${GIT_INIT}"
  add_fixture "${BROKEN_TEMPLATE}" "${BASH_SHEBANG}"$'\n# ID: x\n'"${BREAK_MARKER}"
  run_lint "${CI_UNSET}"
  expect 'template render failure exits 2' "${EXIT_CANNOT_RUN}" '' ''
  if [[ "${err}" == *"${RENDER_ERROR}"* && "${err}" == *"${BROKEN_TEMPLATE}"* ]]; then
    suite::report 'render failure shows chezmoi stderr and names the file' 'true' ''
  else
    suite::report 'render failure shows chezmoi stderr and names the file' 'false' "err=${err}"
  fi
  run_lint "${CI_UNSET}" "${BROKEN_TEMPLATE}"
  expect 'args: template render failure exits 2' "${EXIT_CANNOT_RUN}" '' ''

  new_repo args "${GIT_INIT}"
  add_fixture "${TOOL_PATH}" "${TOOL_CONTENT}"
  add_fixture 'bin/untouched' "${BASH_SHEBANG}"$'\n# ID: untouched'
  add_fixture "${NOTES_PATH}" $'# ID: notes\n'"${FAIL_MARKER}"
  run_lint "${CI_UNSET}" "${TOOL_PATH}" "${NOTES_PATH}"
  expect 'args: only the given bash files are linted' "${EXIT_OK}" "${TOOL_LINTED}" 'untouched'
  run_lint "${CI_UNSET}" "${NOTES_PATH}"
  expect 'args: no bash file among them exits 0' "${EXIT_OK}" '' 'notes'
  run_lint "${CI_UNSET}" 'missing-file'
  expect 'args: unreadable file exits 2' "${EXIT_CANNOT_RUN}" '' ''

  new_repo format "${GIT_INIT}"
  add_fixture "${TOOL_PATH}" "${TOOL_CONTENT}"
  add_fixture "${SETUP_PATH}" "${SETUP_CONTENT}"
  add_fixture 'symlink_dot_link' "${BASH_SHEBANG}"$'\n# ID: link'
  add_fixture "${NOTES_PATH}" '# ID: notes'
  : > "${tmp_root}/shfmt-args"
  run_lint "${CI_UNSET}" --format
  expect_equal '--format rewrites an extensionless shell file' \
    "${EXIT_OK}"$'\nshfmt tool\n'"${TOOL_CONTENT}"$'\n'"${FORMAT_MARKER}" \
    "${status}"$'\n'"${linted}"$'\n'"$(< "${repo}/${TOOL_PATH}")"
  expect_equal '--format passes shfmt the style the lint checks' \
    $'--list\n--indent\n2\n--case-indent\n--binary-next-line\n--space-redirects\n--write\n--\n'"${TOOL_PATH}" \
    "$(< "${tmp_root}/shfmt-args")"
  expect_equal '--format leaves templates alone' "${SETUP_CONTENT}" "$(< "${repo}/${SETUP_PATH}")"

  add_fixture 'bin/broken' "${BASH_SHEBANG}"$'\n# ID: broken\n'"${FAIL_MARKER}"
  run_lint "${CI_UNSET}" --format
  expect '--format reports a shfmt failure' "${EXIT_LINT_FAILED}" $'shfmt broken\nshfmt tool' 'shellcheck'
  if [[ "${err}" == *'format failed: bin/broken'* ]]; then
    suite::report '--format names the file shfmt failed on' 'true' ''
  else
    suite::report '--format names the file shfmt failed on' 'false' "err=${err}"
  fi

  add_fixture 'bin/my tool' "${BASH_SHEBANG}"$'\n# ID: spaced'
  run_lint "${CI_UNSET}" --format 'bin/my tool'
  expect_equal '--format with a path containing a space formats only that file' "${EXIT_OK} shfmt spaced" \
    "${status} ${linted}"

  run_lint "${CI_UNSET}" --bogus
  expect 'an unknown option exits 2' "${EXIT_CANNOT_RUN}" '' 'tool'
  if [[ "${err}" == *'usage: '* ]]; then
    suite::report 'an unknown option prints the usage line' 'true' ''
  else
    suite::report 'an unknown option prints the usage line' 'false' "err=${err}"
  fi

  new_repo ci "${GIT_INIT}"
  add_fixture 'run_once_secret.tmpl' \
    "${BASH_SHEBANG}"$'\n{{ include ".x.age" | decrypt }}\n# ID: secret\n'"${FAIL_MARKER}"
  add_fixture 'run_once_keys.tmpl' "${BASH_SHEBANG}"$'\nage --decrypt --output key\n# ID: keys'
  add_fixture "${TOOL_PATH}" "${TOOL_CONTENT}"
  run_lint true
  expect 'CI: decrypting template skipped' "${EXIT_OK}" "${TOOL_LINTED}" 'secret'
  expect 'CI: template whose script runs age --decrypt still linted' "${EXIT_OK}" \
    $'shellcheck keys rendered\nshfmt keys rendered' ''
  if [[ "${err}" == *'WARN'*'run_once_secret.tmpl'* ]]; then
    suite::report 'CI: skipped template is named in a warning' 'true' ''
  else
    suite::report 'CI: skipped template is named in a warning' 'false' "err=${err}"
  fi

  printf '%d passed, %d failed\n' "${passed}" "${failed}"
  if ((failed != 0)); then
    exit 1
  fi
}

main "$@"
