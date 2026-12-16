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

if ((BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4))); then
  printf '%s\n' 'bash 4.4+ required' >&2
  exit 1
fi
set -Eeuo pipefail
shopt -s inherit_errexit
IFS=$'\n\t'
trap 'printf "error: line %s (exit %s): %s\n" "${LINENO}" "$?" "${BASH_COMMAND}" >&2' ERR

SCRIPT_PATH="$(realpath -- "${BASH_SOURCE[0]}")"
readonly SCRIPT_PATH
SCRIPT_DIR="$(dirname -- "${SCRIPT_PATH}")"
readonly SCRIPT_DIR
readonly LINTER="${SCRIPT_DIR}/lint-bash.sh"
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

TMP_ROOT=''
REPO=''
declare -i PASSED=0
declare -i FAILED=0
LINTED=''
ERR=''
STATUS=0

function cleanup() {
  if [[ -n "${TMP_ROOT}" ]]; then
    rm --recursive --force -- "${TMP_ROOT}"
  fi
}

# @description Record one case result and print its line.
# @arg $1 name case name
# @arg $2 verdict 0 for pass, anything else for fail
# @arg $3 detail context printed on failure
function report() {
  local -r name="$1"
  local -r verdict="$2"
  local -r detail="$3"
  if [[ "${verdict}" == '0' ]]; then
    PASSED+=1
    printf 'ok   %s\n' "${name}"
  else
    FAILED+=1
    printf 'FAIL %s\n' "${name}"
    printf '     %s\n' "${detail}"
  fi
}

# @description Install the stub tools in TMP_ROOT/bin. Each stub linter reads
# the file named by its last argument, or stdin when that is not a file, and
# appends `<tool> <id>` to TMP_ROOT/linted, where id is the fixture's `# ID:`
# value with ` rendered` added when the content carries RENDER_MARKER. It
# exits 1 when the content contains FAIL_MARKER. The stub chezmoi drops lines
# that are a whole `{{ ... }}` action and appends RENDER_MARKER; it writes
# RENDER_NOISE to stderr on success, and RENDER_ERROR and exits 1 when the
# content contains RENDER_BREAKS.
# @noargs
function write_stubs() {
  local tool
  for tool in shellcheck shfmt; do
    cat > "${TMP_ROOT}/bin/${tool}" << STUB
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
printf '%s %s\n' '${tool}' "\${id}" >> '${TMP_ROOT}/linted'
if [[ "\${content}" == *'${FAIL_MARKER}'* ]]; then
  exit 1
fi
STUB
    chmod +x -- "${TMP_ROOT}/bin/${tool}"
  done
  cat > "${TMP_ROOT}/bin/chezmoi" << STUB
#!/usr/bin/env bash
set -Eeuo pipefail
if [[ "\$1" != 'execute-template' ]]; then
  exit 1
fi
content="\$(cat)"
if [[ "\${content}" == *'RENDER_BREAKS'* ]]; then
  printf '%s\n' '${RENDER_ERROR}' >&2
  exit 1
fi
printf '%s\n' '${RENDER_NOISE}' >&2
sed '/^{{.*}}\$/d' <<< "\${content}"
printf '%s\n' '${RENDER_MARKER}'
STUB
  chmod +x -- "${TMP_ROOT}/bin/chezmoi"
}

# @description Create a fresh scratch directory holding a copy of the linter
# in .dev/ and make it REPO. The copy stays untracked, so only fixtures count.
# @arg $1 name directory name under TMP_ROOT
# @arg $2 git `init` to make it a git repository, anything else to leave it plain
function new_repo() {
  local -r name="$1"
  local -r git_mode="$2"
  REPO="${TMP_ROOT}/${name}"
  mkdir --parents -- "${REPO}/.dev"
  cp -- "${LINTER}" "${REPO}/.dev/lint-bash.sh"
  if [[ "${git_mode}" == 'init' ]]; then
    git init --quiet -- "${REPO}"
  fi
}

# @description Write a fixture file into REPO and stage it.
# @arg $1 path path relative to REPO
# @arg $2 content file content, written with a trailing newline
function add_fixture() {
  local -r path="$1"
  local -r content="$2"
  mkdir --parents -- "$(dirname -- "${REPO}/${path}")"
  printf '%s\n' "${content}" > "${REPO}/${path}"
  git -C "${REPO}" add -- "${path}"
}

# @description Write a fixture file from a printf format, for content a bash
# string cannot hold (NUL bytes), and stage it.
# @arg $1 path path relative to REPO
# @arg $2 format printf format producing the content
function add_raw_fixture() {
  local -r path="$1"
  local -r format="$2"
  mkdir --parents -- "$(dirname -- "${REPO}/${path}")"
  # shellcheck disable=SC2059 # the format is the fixture content
  printf "${format}" > "${REPO}/${path}"
  git -C "${REPO}" add -- "${path}"
}

# @description Run REPO's linter from REPO with the stubs first on PATH,
# capturing the stub log, stderr and exit status into LINTED, ERR and STATUS.
# @arg $1 ci value for CI; '-' leaves it unset
# @arg $@ arguments for the linter, after the first
function run_lint() {
  local -r ci="$1"
  shift
  local -a env_args=("PATH=${TMP_ROOT}/bin:${PATH}")
  if [[ "${ci}" != '-' ]]; then
    env_args+=("CI=${ci}")
  fi
  : > "${TMP_ROOT}/linted"
  STATUS=0
  (cd -- "${REPO}" && env --unset=CI "${env_args[@]}" .dev/lint-bash.sh "$@") \
    > /dev/null 2> "${TMP_ROOT}/stderr" || STATUS=$?
  LINTED="$(< "${TMP_ROOT}/linted")"
  ERR="$(< "${TMP_ROOT}/stderr")"
}

# @description Report a case that passes when STATUS matches and LINTED
# contains every wanted line and none of the unwanted ones.
# @arg $1 name case name
# @arg $2 want_status expected exit status
# @arg $3 want newline-separated lines LINTED must contain
# @arg $4 unwanted id substring LINTED must not contain; empty for none
function expect() {
  local -r name="$1"
  local -r want_status="$2"
  local -r want="$3"
  local -r unwanted="$4"
  local verdict=0
  local -a wanted=()
  local line
  if ((STATUS != want_status)); then
    verdict=1
  fi
  if [[ -n "${want}" ]]; then
    mapfile -t wanted <<< "${want}"
  fi
  for line in "${wanted[@]}"; do
    if [[ $'\n'"${LINTED}"$'\n' != *$'\n'"${line}"$'\n'* ]]; then
      verdict=1
    fi
  done
  if [[ -n "${unwanted}" && "${LINTED}" == *"${unwanted}"* ]]; then
    verdict=1
  fi
  report "${name}" "${verdict}" "status=${STATUS} want=${want_status} linted=[${LINTED//$'\n'/; }] err=${ERR}"
}

# @description Run every case, print a summary, and exit non-zero on any failure.
# @noargs
function main() {
  # Git exports GIT_DIR, GIT_INDEX_FILE and friends to hooks, and this suite
  # runs as a pre-commit hook. Inherited, they make every git command on a
  # scratch repository act on the real one instead. Unset all of them first.
  local -a git_env_vars
  local git_env_var
  trap cleanup EXIT
  TMP_ROOT="$(mktemp --directory)"
  git rev-parse --local-env-vars > "${TMP_ROOT}/git-env-vars"
  mapfile -t git_env_vars < "${TMP_ROOT}/git-env-vars"
  for git_env_var in "${git_env_vars[@]}"; do
    unset "${git_env_var}"
  done
  mkdir --parents -- "${TMP_ROOT}/bin"
  write_stubs

  new_repo extensionless init
  add_fixture 'bin/tool' "${BASH_SHEBANG}"$'\n# ID: tool'
  add_fixture 'bin/other' $'#!/bin/bash\n# ID: other'
  run_lint '-'
  expect 'extensionless bash file is linted' "${EXIT_OK}" \
    $'shellcheck tool\nshfmt tool\nshellcheck other\nshfmt other' ''

  new_repo template init
  add_fixture 'run_onchange_setup.tmpl' $'{{- /* comment */ -}}\n'"${BASH_SHEBANG}"$'\n# ID: setup'
  run_lint '-'
  expect 'tmpl without .sh is rendered and linted' "${EXIT_OK}" \
    $'shellcheck setup rendered\nshfmt setup rendered' ''
  if [[ "${ERR}" != *"${RENDER_NOISE}"* ]]; then
    report 'stderr of a successful render is not shown' 0 ''
  else
    report 'stderr of a successful render is not shown' 1 "err=${ERR}"
  fi

  new_repo template-not-shell init
  add_fixture 'config.toml.tmpl' $'[section]\n# example: #!/usr/bin/env bash\n# ID: config\n'"${FAIL_MARKER}"
  add_fixture 'bin/tool' "${BASH_SHEBANG}"$'\n# ID: tool'
  run_lint '-'
  expect 'tmpl mentioning a shebang but rendering to non-shell skipped' "${EXIT_OK}" \
    $'shellcheck tool\nshfmt tool' 'config'

  new_repo binary init
  add_raw_fixture 'blob.bin' '\211BIN\000\000\001\n# ID: blob\n'
  add_raw_fixture 'bin/nul' '#!/usr/bin/env bash\n# ID: nul-script\n\000\n'
  run_lint '-'
  expect 'binary file skipped' "${EXIT_OK}" $'shellcheck nul-script\nshfmt nul-script' 'blob'
  if [[ "${ERR}" != *'null byte'* ]]; then
    report 'NUL bytes read without a warning' 0 ''
  else
    report 'NUL bytes read without a warning' 1 "err=${ERR}"
  fi

  new_repo symlink init
  add_fixture 'symlink_dot_link' "${BASH_SHEBANG}"$'\n# ID: link\n'"${FAIL_MARKER}"
  add_fixture 'symlink_dot_link.tmpl' "${BASH_SHEBANG}"$'\n# ID: link-tmpl\n'"${FAIL_MARKER}"
  add_fixture 'bin/tool' "${BASH_SHEBANG}"$'\n# ID: tool'
  run_lint '-'
  expect 'symlink_ source skipped' "${EXIT_OK}" $'shellcheck tool\nshfmt tool' 'link'

  new_repo non-bash init
  add_fixture 'notes.txt' $'# ID: notes\n'"${FAIL_MARKER}"
  add_fixture 'config.sh' $'# ID: no-shebang\n'"${FAIL_MARKER}"
  add_fixture 'script.py' $'#!/usr/bin/env python3\n# ID: python\n'"${FAIL_MARKER}"
  add_fixture 'bin/tool' "${BASH_SHEBANG}"$'\n# ID: tool'
  run_lint '-'
  expect 'non-bash text file skipped' "${EXIT_OK}" $'shellcheck tool\nshfmt tool' 'notes'
  expect 'sh file without a shebang skipped' "${EXIT_OK}" '' 'no-shebang'
  expect 'python script skipped' "${EXIT_OK}" '' 'python'

  new_repo posix init
  add_fixture 'path-helpers.sh' $'#!/usr/bin/env sh\n# ID: posix'
  add_fixture 'profile.sh.tmpl' $'#!/bin/sh\n# ID: posix-tmpl'
  run_lint '-'
  expect 'POSIX sh files are linted too' "${EXIT_OK}" \
    $'shellcheck posix\nshfmt posix\nshellcheck posix-tmpl rendered\nshfmt posix-tmpl rendered' ''

  new_repo not-git plain
  run_lint '-'
  expect 'git failure exits 2' "${EXIT_CANNOT_RUN}" '' ''

  new_repo no-bash init
  add_fixture 'notes.txt' '# ID: notes'
  run_lint '-'
  expect 'no bash files exits 2' "${EXIT_CANNOT_RUN}" '' ''

  new_repo lint-fail init
  add_fixture 'a-bad.sh' "${BASH_SHEBANG}"$'\n# ID: bad\n'"${FAIL_MARKER}"
  add_fixture 'b-good.sh' "${BASH_SHEBANG}"$'\n# ID: good'
  run_lint '-'
  expect 'lint failure exits 1' "${EXIT_LINT_FAILED}" $'shellcheck bad\nshellcheck good\nshfmt good' ''
  if [[ "${ERR}" == *'a-bad.sh'* ]]; then
    report 'lint failure names the file' 0 ''
  else
    report 'lint failure names the file' 1 "err=${ERR}"
  fi

  new_repo render-fail init
  add_fixture 'run_once_x.tmpl' "${BASH_SHEBANG}"$'\n# ID: x\nRENDER_BREAKS'
  run_lint '-'
  expect 'template render failure exits 2' "${EXIT_CANNOT_RUN}" '' ''
  if [[ "${ERR}" == *"${RENDER_ERROR}"* && "${ERR}" == *'run_once_x.tmpl'* ]]; then
    report 'render failure shows chezmoi stderr and names the file' 0 ''
  else
    report 'render failure shows chezmoi stderr and names the file' 1 "err=${ERR}"
  fi
  run_lint '-' 'run_once_x.tmpl'
  expect 'args: template render failure exits 2' "${EXIT_CANNOT_RUN}" '' ''

  new_repo args init
  add_fixture 'bin/tool' "${BASH_SHEBANG}"$'\n# ID: tool'
  add_fixture 'bin/untouched' "${BASH_SHEBANG}"$'\n# ID: untouched'
  add_fixture 'notes.txt' $'# ID: notes\n'"${FAIL_MARKER}"
  run_lint '-' 'bin/tool' 'notes.txt'
  expect 'args: only the given bash files are linted' "${EXIT_OK}" $'shellcheck tool\nshfmt tool' 'untouched'
  run_lint '-' 'notes.txt'
  expect 'args: no bash file among them exits 0' "${EXIT_OK}" '' 'notes'
  run_lint '-' 'missing-file'
  expect 'args: unreadable file exits 2' "${EXIT_CANNOT_RUN}" '' ''

  new_repo ci init
  add_fixture 'run_once_secret.tmpl' \
    "${BASH_SHEBANG}"$'\n{{ include ".x.age" | decrypt }}\n# ID: secret\n'"${FAIL_MARKER}"
  add_fixture 'run_once_keys.tmpl' "${BASH_SHEBANG}"$'\nage --decrypt --output key\n# ID: keys'
  add_fixture 'bin/tool' "${BASH_SHEBANG}"$'\n# ID: tool'
  run_lint true
  expect 'CI: decrypting template skipped' "${EXIT_OK}" $'shellcheck tool\nshfmt tool' 'secret'
  expect 'CI: template whose script runs age --decrypt still linted' "${EXIT_OK}" \
    $'shellcheck keys rendered\nshfmt keys rendered' ''
  if [[ "${ERR}" == *'WARN'*'run_once_secret.tmpl'* ]]; then
    report 'CI: skipped template is named in a warning' 0 ''
  else
    report 'CI: skipped template is named in a warning' 1 "err=${ERR}"
  fi

  printf '%d passed, %d failed\n' "${PASSED}" "${FAILED}"
  if ((FAILED != 0)); then
    exit 1
  fi
}

main "$@"
