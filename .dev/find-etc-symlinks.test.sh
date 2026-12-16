#!/usr/bin/env bash

# @description Test suite for exact_dot_etc/executable_find-etc-symlinks. Copies
# the script into a scratch directory standing for ~/.etc, beside fixture files,
# and runs it from elsewhere against a stub `find-symlinks` that records its
# arguments (paths resolved against its working directory), so the real /etc
# is never searched.
# Runs from the find-etc-symlinks-test pre-commit hook and by hand.
# @noargs
# @stdout one `ok` / `FAIL` line per case, then a summary
# @exitcode 0 every case passed
# @exitcode 1 one or more cases failed
# @exitcode 2 could not run: a real tool is missing or the temp directory could
# not be made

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
readonly SUBJECT="${SCRIPT_DIR}/../exact_dot_etc/executable_find-etc-symlinks"
readonly SUBJECT_NAME='find-etc-symlinks'
readonly EXIT_OK=0
readonly EXIT_FAILED=1
readonly EXIT_CANNOT_RUN=2
# Real tools the script and the stub find-symlinks need.
readonly -a REAL_TOOLS=('bash' 'date' 'dirname' 'realpath')
readonly STUB_MODE='755'

tmp_root=''
declare -i passed=0
declare -i failed=0
status=0
err=''

# @description Remove the suite's temp root, if one was made.
# @noargs
function cleanup() {
  if [[ -n "${tmp_root}" ]]; then
    rm --recursive --force -- "${tmp_root}"
  fi
}

# @description Record one case result and print its line.
# @arg $1 name case name
# @arg $2 ok "true" when the case passed
# @arg $3 detail context printed on failure
function report() {
  local -r name="$1"
  local -r ok="$2"
  local -r detail="$3"
  if [[ "${ok}" == 'true' ]]; then
    passed+=1
    printf 'ok   %s\n' "${name}"
  else
    failed+=1
    printf 'FAIL %s\n' "${name}"
    printf '     %s\n' "${detail}"
  fi
}

# @description Run the installed copy from a working directory with a PATH,
# and record its exit status and stderr.
# @arg $1 cwd working directory to run from
# @arg $2 path PATH for the run
# @set status, err
function run_subject() {
  local -r cwd="$1"
  local -r path="$2"
  : > "${STUB_LOG}"
  status=0
  (cd "${cwd}" && PATH="${path}" "${BASH}" "${tmp_root}/etc/${SUBJECT_NAME}") < /dev/null > /dev/null \
    2> "${tmp_root}/stderr" || status=$?
  err="$(< "${tmp_root}/stderr")"
}

# @description Print "true" when the stub received --dir /etc followed by every
# entry of the installed copy's directory and nothing else.
# @noargs
function args_are_own_dir() {
  local -ra expected=('--dir' '/etc' "${tmp_root}/etc/"*)
  local actual
  actual="$(< "${STUB_LOG}")"
  readonly actual
  local joined
  joined="$(printf '%s\n' "${expected[@]}")"
  readonly joined
  if [[ "${actual}" == "${joined}" ]]; then
    printf '%s' 'true'
  fi
}

# @description Run every case, print a summary, and exit non-zero on any failure.
# @noargs
function main() {
  trap cleanup EXIT
  local scratch
  if ! scratch="$(mktemp --directory)"; then
    printf '%s\n' 'cannot create a temp directory' >&2
    exit "${EXIT_CANNOT_RUN}"
  fi
  readonly scratch
  # Resolved, so it compares equal to the stub's realpath output.
  tmp_root="$(realpath -- "${scratch}")"
  export STUB_LOG="${tmp_root}/stub.log"
  mkdir --parents -- "${tmp_root}/etc" "${tmp_root}/elsewhere" "${tmp_root}/bin" "${tmp_root}/tools"
  local tool tool_path
  for tool in "${REAL_TOOLS[@]}"; do
    if ! tool_path="$(command -v "${tool}")"; then
      printf '%s not found\n' "${tool}" >&2
      exit "${EXIT_CANNOT_RUN}"
    fi
    ln --symbolic -- "${tool_path}" "${tmp_root}/tools/${tool}"
  done
  cp -- "${SUBJECT}" "${tmp_root}/etc/${SUBJECT_NAME}"
  printf 'conf\n' > "${tmp_root}/etc/a.conf"
  printf 'conf\n' > "${tmp_root}/etc/b.conf"
  printf 'decoy\n' > "${tmp_root}/elsewhere/decoy.conf"
  cat > "${tmp_root}/bin/find-symlinks" << 'STUB'
#!/usr/bin/env bash
printf '%s\n' "$1" "$2" > "${STUB_LOG}"
shift 2
realpath -- "$@" >> "${STUB_LOG}"
STUB
  chmod "${STUB_MODE}" -- "${tmp_root}/bin/find-symlinks"
  local -r stub_path="${tmp_root}/bin:${tmp_root}/tools"

  run_subject "${tmp_root}/elsewhere" "${stub_path}"
  report 'run from another directory: exits 0' \
    "$([[ "${status}" -eq "${EXIT_OK}" && -z "${err}" ]] && printf '%s' 'true')" "status=${status} err=${err}"
  report 'run from another directory: searches /etc for its own directory' \
    "$(args_are_own_dir)" "args=$(< "${STUB_LOG}")"

  run_subject "${tmp_root}/etc" "${stub_path}"
  report 'run from its own directory: searches /etc for its own directory' \
    "$(args_are_own_dir)" "args=$(< "${STUB_LOG}")"

  run_subject "${tmp_root}/elsewhere" "${tmp_root}/tools"
  report 'find-symlinks missing: exits 1 with one ERROR line naming it' \
    "$([[ "${status}" -eq "${EXIT_FAILED}" && "${err}" == *'ERROR '*'find-symlinks'* && "${err}" != *$'\n'* ]] \
      && printf '%s' 'true')" "status=${status} err=${err}"

  printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
  if ((failed > 0)); then
    exit 1
  fi
}

main "$@"
