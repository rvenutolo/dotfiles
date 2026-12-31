#!/usr/bin/env bash

# @description Test suite for .dev/in-devshell.sh. Copies the wrapper into a
# scratch git repository and runs it with a stub `nix` that records its
# arguments and environment, so no case evaluates a flake or needs Nix.
# Runs from the in-devshell-test pre-commit hook and by hand.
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
readonly WRAPPER="${SCRIPT_DIR}/in-devshell.sh"
# The library the wrapper sources from beside itself.
readonly LOG_LIB="${SCRIPT_DIR}/log.bash"
readonly EXIT_OK=0
readonly EXIT_CANNOT_RUN=2
readonly STUB_MODE='755'
# A status neither the wrapper nor the stub produces by itself.
readonly COMMAND_STATUS=7
# Everything the wrapper needs from the host besides nix.
readonly -a REAL_TOOLS=('bash' 'date' 'dirname' 'env' 'realpath')
# Every variable the shell keeps, and no other.
readonly -a KEPT_VARS=(
  'CI'
  'GITHUB_ACTIONS'
  'GITHUB_TOKEN'
  'GIT_INDEX_FILE'
  'HOME'
  'IN_DEVSHELL'
  'NIX_SSL_CERT_FILE'
  'SHLVL'
  'SKIP'
  'TERM'
)

repo=''
status=0
err=''
nix_env=''
nix_shlvl=''
declare -a nix_args=()

# @description Install the stubs in tmp_root/bin. `nix` writes its arguments,
# one per line, to nix-args, its GIT_* and IN_DEVSHELL variables to nix-env, and
# its SHLVL to nix-shlvl, then exits with STUB_STATUS. bash raises SHLVL as it
# starts, so the stub reads the value it was given from /proc. `tool` writes its arguments to tool-args and
# exits with STUB_STATUS.
# @noargs
function write_stubs() {
  cat > "${tmp_root}/bin/nix" << STUB
#!/usr/bin/env bash
printf '%s\n' "\$@" > '${tmp_root}/nix-args'
for name in GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE IN_DEVSHELL; do
  printf '%s=%s\n' "\${name}" "\${!name-unset}"
done > '${tmp_root}/nix-env'
mapfile -d '' -t given < "/proc/\$\$/environ"
for assignment in "\${given[@]}"; do
  if [[ "\${assignment}" == 'SHLVL='* ]]; then
    printf '%s\n' "\${assignment#SHLVL=}" > '${tmp_root}/nix-shlvl'
  fi
done
exit "\${STUB_STATUS:-0}"
STUB
  cat > "${tmp_root}/bin/tool" << STUB
#!/usr/bin/env bash
printf '%s\n' "\$@" > '${tmp_root}/tool-args'
exit "\${STUB_STATUS:-0}"
STUB
  chmod "${STUB_MODE}" -- "${tmp_root}/bin/nix" "${tmp_root}/bin/tool"
}

# @description Run the wrapper's copy from a directory, capturing its exit
# status, its stderr, and what the stub nix recorded.
# @arg $1 cwd directory to run it from
# @arg $2 path PATH for the run
# @arg $3 assignments newline-separated NAME=value environment for the run, or ''
# @arg $@ arguments for the wrapper, after the first three
# @set status, err, nix_args, nix_env, nix_shlvl
function run_wrapper() {
  local -r cwd="$1"
  local -r path="$2"
  local -r assignments="$3"
  shift 3
  local -a env_args=("PATH=${path}")
  local -a extra=()
  if [[ -n "${assignments}" ]]; then
    mapfile -t extra <<< "${assignments}"
  fi
  env_args+=("${extra[@]}")
  rm --force -- "${tmp_root:?}/nix-args" "${tmp_root:?}/nix-env" "${tmp_root:?}/nix-shlvl" \
    "${tmp_root:?}/tool-args"
  status=0
  # IN_DEVSHELL is set when the suite itself runs inside the shell, and SHLVL
  # whenever a shell runs it.
  (cd -- "${cwd}" && env --unset=IN_DEVSHELL --unset=SHLVL "${env_args[@]}" "${repo}/.dev/in-devshell.sh" "$@") \
    > /dev/null 2> "${tmp_root}/stderr" || status=$?
  err="$(< "${tmp_root}/stderr")"
  nix_args=()
  nix_env=''
  nix_shlvl=''
  if [[ -e "${tmp_root}/nix-args" ]]; then
    mapfile -t nix_args < "${tmp_root}/nix-args"
    nix_env="$(< "${tmp_root}/nix-env")"
  fi
  if [[ -e "${tmp_root}/nix-shlvl" ]]; then
    nix_shlvl="$(< "${tmp_root}/nix-shlvl")"
  fi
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
  suite::report "${name}" "${ok}" "want=[${want//$'\n'/ | }] got=[${got//$'\n'/ | }] status=${status} err=${err}"
}

# @description Record a case that passes when the last run exited 2 with one
# error line holding a string, and never reached nix.
# @arg $1 name case name
# @arg $2 needle text stderr must contain
function expect_refusal() {
  local -r name="$1"
  local -r needle="$2"
  local error_lines
  error_lines="$(suite::count_error_lines "${err}")"
  readonly error_lines
  local ok='false'
  if ((status == EXIT_CANNOT_RUN && error_lines == 1 && ${#nix_args[@]} == 0)) && [[ "${err}" == *"${needle}"* ]]; then
    ok='true'
  fi
  suite::report "${name}" "${ok}" "status=${status} error_lines=${error_lines} nix_args=${nix_args[*]} err=${err}"
}

# @description Print the names the last run passed to nix with --keep.
# @noargs
# @stdout one name per line
function kept_names() {
  local previous=''
  local arg
  for arg in "${nix_args[@]}"; do
    if [[ "${previous}" == '--keep' ]]; then
      printf '%s\n' "${arg}"
    fi
    previous="${arg}"
  done
}

# @description Run every case, print a summary, and exit non-zero on any failure.
# @noargs
function main() {
  # Git exports GIT_DIR, GIT_INDEX_FILE and friends to hooks, and this suite
  # runs as a pre-commit hook. Inherited, they make every git command on a
  # scratch repository act on the real one instead. Unset all of them first.
  local -a git_env_vars
  local git_env_var
  local scratch
  trap suite::cleanup EXIT
  if ! scratch="$(mktemp --directory)"; then
    log::err 'cannot create a temp directory'
    exit "${EXIT_CANNOT_RUN}"
  fi
  readonly scratch
  tmp_root="${scratch}"
  # Resolved, so it compares equal to the path the wrapper resolves.
  tmp_root="$(realpath -- "${scratch}")"
  git rev-parse --local-env-vars > "${tmp_root}/git-env-vars"
  mapfile -t git_env_vars < "${tmp_root}/git-env-vars"
  for git_env_var in "${git_env_vars[@]}"; do
    unset "${git_env_var}"
  done

  repo="${tmp_root}/repo"
  local -r other_repo="${tmp_root}/other"
  mkdir --parents -- "${repo}/.dev" "${tmp_root}/bin" "${tmp_root}/tools"
  cp -- "${WRAPPER}" "${LOG_LIB}" "${repo}/.dev/"
  git init --quiet -- "${repo}"
  git init --quiet -- "${other_repo}"
  write_stubs
  # The only tools on PATH in the case without nix.
  local tool tool_path
  for tool in "${REAL_TOOLS[@]}"; do
    if ! tool_path="$(command -v "${tool}")"; then
      log::err "${tool} not found"
      exit "${EXIT_CANNOT_RUN}"
    fi
    ln --symbolic -- "${tool_path}" "${tmp_root}/tools/${tool}"
  done
  local -r stub_path="${tmp_root}/bin:${tmp_root}/tools"

  run_wrapper "${repo}" "${stub_path}" ''
  expect_refusal 'no command exits 2' 'usage: '

  run_wrapper "${repo}" "${stub_path}" '' tool a 'b c'
  expect_equal "enters this repo's flake hermetically: starts with develop, the repo, a wiped environment, and no dirty-tree warning" \
    "${EXIT_OK}"$'\n'"develop"$'\n'"${repo}"$'\n--ignore-environment\n--no-warn-dirty' \
    "${status}"$'\n'"$(printf '%s\n' "${nix_args[@]:0:4}")"
  expect_equal "enters this repo's flake hermetically: ends with the command, its arguments intact" \
    $'--command\ntool\na\nb c' "$(printf '%s\n' "${nix_args[@]: -4}")"
  expect_equal 'keeps the listed variables and no other' "$(printf '%s\n' "${KEPT_VARS[@]}")" "$(kept_names)"
  expect_equal 'tells the command it is inside the shell' 'IN_DEVSHELL=1' "${nix_env##*$'\n'}"

  expect_equal 'gives nix SHLVL=1 when the caller has none' '1' "${nix_shlvl}"
  run_wrapper "${repo}" "${stub_path}" 'SHLVL=0' tool
  expect_equal 'gives nix SHLVL=1 when the caller has 0' '1' "${nix_shlvl}"

  run_wrapper "${other_repo}" "${stub_path}" '' tool
  expect_equal 'finds the flake from its own path' "${EXIT_OK} ${repo}" "${status} ${nix_args[1]:-}"

  run_wrapper "${repo}" "${stub_path}" \
    "GIT_DIR=${other_repo}/.git"$'\n'"GIT_WORK_TREE=${other_repo}"$'\n'"GIT_INDEX_FILE=${other_repo}/index" tool
  expect_equal 'drops GIT_DIR and GIT_WORK_TREE before nix runs, and keeps GIT_INDEX_FILE' \
    $'GIT_DIR=unset\nGIT_WORK_TREE=unset\n'"GIT_INDEX_FILE=${other_repo}/index" "${nix_env%$'\n'*}"

  run_wrapper "${repo}" "${stub_path}" "STUB_STATUS=${COMMAND_STATUS}" tool
  expect_equal "passes the command's status through" "${COMMAND_STATUS} develop" "${status} ${nix_args[0]:-}"

  run_wrapper "${repo}" "${stub_path}" $'IN_DEVSHELL=1\n'"STUB_STATUS=${COMMAND_STATUS}" tool a 'b c'
  expect_equal 'nested call skips nix' "${COMMAND_STATUS}"$'\n0\na\nb c' \
    "${status}"$'\n'"${#nix_args[@]}"$'\n'"$([[ -e "${tmp_root}/tool-args" ]] && cat -- "${tmp_root}/tool-args")"

  run_wrapper "${repo}" "${tmp_root}/tools" '' tool
  expect_refusal 'missing nix exits 2' 'nix not found'

  printf '%d passed, %d failed\n' "${passed}" "${failed}"
  if ((failed != 0)); then
    exit 1
  fi
}

main "$@"
