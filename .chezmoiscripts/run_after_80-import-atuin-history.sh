#!/usr/bin/env bash

# Import this host's bash history into atuin, once, then leave a marker so later
# applies skip it.
#
# Runs on every apply (run_ prefix, not run_once_): a run_once_ script that
# skipped because atuin was not installed yet would never run again on that
# host. A host without atuin, or without a bash history file yet, is skipped
# and retried on the next apply. A failed import fails the apply and writes no
# marker, so it is retried too.
#
# Runs with no arguments from chezmoi; --self-test runs the built-in suite
# (the atuin-import-self-test pre-commit hook).

if ((BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4))); then
  printf '%s\n' 'bash 4.4+ required' >&2
  exit 1
fi
set -Eeuo pipefail
shopt -s inherit_errexit
IFS=$'\n\t'
trap 'printf "error: line %s (exit %s): %s\n" "${LINENO}" "$?" "${BASH_COMMAND}" >&2' ERR

# Where the history file and the import marker live under XDG_STATE_HOME.
readonly HISTORY_REL='bash/history'
readonly MARKER_REL='atuin/bash-history-imported'
readonly SELF_TEST_FLAG='--self-test'
# How a self-test whose scratch directory cannot be made reports it.
readonly TMP_DIR_ERROR='cannot create a temp directory for the self-test'
readonly EXIT_USAGE=2
# Level field of an ERROR log line, as the self-test matches it.
readonly ERROR_FIELD='ERROR '

# Set once the self-test makes its scratch directory; the EXIT trap removes it.
self_test_root=''

# @description Write one timestamped, levelled line to stderr.
# @arg $1 level Severity label (INFO, WARN, ERROR).
# @arg $2 message Message body.
# @stderr The line.
function log() {
  local -r level="$1"
  local -r message="$2"
  local timestamp
  timestamp="$(date '+%Y-%m-%dT%H:%M:%S%z')"
  readonly timestamp
  printf '[%s] %-5s %s\n' "${timestamp}" "${level}" "${message}" >&2
}

# @description Log at INFO level.
# @arg $1 message Message body.
# @stderr The line.
function log_info() {
  local -r message="$1"
  log 'INFO' "${message}"
}

# @description Log at WARN level.
# @arg $1 message Message body.
# @stderr The line.
function log_warn() {
  local -r message="$1"
  log 'WARN' "${message}"
}

# @description Log at ERROR level.
# @arg $1 message Message body.
# @stderr The line.
function log_err() {
  local -r message="$1"
  log 'ERROR' "${message}"
}

# @description Remove the self-test's scratch directory, if one is left.
# @noargs
function cleanup() {
  if [[ -n "${self_test_root}" ]]; then
    rm --recursive --force -- "${self_test_root}"
  fi
}

# @description Import a bash history file into atuin unless already done.
# @arg $1 histfile Bash history file to import.
# @arg $2 marker File whose existence records a finished import.
# @stderr An INFO line when skipped or imported, and one ERROR line when the
# import fails.
# @exitcode 0 when imported, already imported, or skipped; exits 1 when the import fails.
function import_history() {
  local -r histfile="$1"
  local -r marker="$2"
  if ! command -v 'atuin' > /dev/null 2>&1; then
    log_info 'atuin history import: atuin not installed; skipping'
    return 0
  fi
  if [[ -e "${marker}" ]]; then
    return 0
  fi
  if [[ ! -e "${histfile}" ]]; then
    log_info "atuin history import: ${histfile} does not exist; skipping"
    return 0
  fi
  if ! HISTFILE="${histfile}" atuin import bash; then
    log_err "atuin history import: importing ${histfile} failed"
    exit 1
  fi
  mkdir --parents -- "${marker%/*}"
  touch -- "${marker}"
  log_info "atuin history import: imported ${histfile}"
}

# @description Record one self-test result.
# @arg $1 desc Case description.
# @arg $2 ok "true" if the case passed.
# @set failures Incremented when the case failed: self_test's local, which
# bash's dynamic scope makes visible here.
# @stdout One ok or FAIL line.
function check() {
  local -r desc="$1"
  local -r ok="$2"
  if [[ "${ok}" == 'true' ]]; then
    printf 'ok   %s\n' "${desc}"
  else
    printf 'FAIL %s\n' "${desc}"
    failures=$((failures + 1))
  fi
}

# @description Run the built-in test suite in a temp dir against a stub atuin,
# and exit.
# The real atuin is never run: PATH holds only the stub and the tools
# import_history needs.
# @noargs
# @set self_test_root Scratch directory, removed on exit.
# @exitcode 0 if every case passes, 1 otherwise.
function self_test() {
  local failures=0
  if ! self_test_root="$(mktemp --directory)"; then
    log_err "${TMP_DIR_ERROR}"
    exit 1
  fi
  local -r root="${self_test_root}"
  local -r tools="${root}/bin-tools"
  local -r stub="${root}/bin-atuin"
  local -r calls="${root}/calls"
  local -r exit_code="${root}/exit-code"
  local -r histfile="${root}/history"
  local -r marker="${root}/state/${MARKER_REL}"
  mkdir --parents -- "${tools}" "${stub}"
  local tool tool_path
  for tool in 'date' 'mkdir' 'touch'; do
    tool_path="$(command -v "${tool}")"
    ln --symbolic -- "${tool_path}" "${tools}/${tool}"
  done
  # Records its arguments and HISTFILE in calls, then exits with the code in
  # exit-code; both files sit one level above the stub's own directory.
  {
    printf '#!%s\n' "${BASH}"
    cat << 'STUB'
root="${0%/*}/.."
printf '%s|%s\n' "$*" "${HISTFILE}" >> "${root}/calls"
read -r code < "${root}/exit-code"
exit "${code}"
STUB
  } > "${stub}/atuin"
  chmod 0755 -- "${stub}/atuin"
  printf '0\n' > "${exit_code}"
  local output rc

  rc=0
  output="$( (PATH="${tools}" && import_history "${histfile}" "${marker}") 2>&1)" || rc=$?
  check 'atuin missing skips without marker' \
    "$([[ "${rc}" == 0 && ! -e "${marker}" && "${output}" == *'skipping'* ]] && printf 'true')"

  rc=0
  output="$( (PATH="${stub}:${tools}" && import_history "${histfile}" "${marker}") 2>&1)" || rc=$?
  check 'missing history file skips without marker' \
    "$([[ "${rc}" == 0 && ! -e "${marker}" && ! -e "${calls}" && "${output}" == *'skipping'* ]] && printf 'true')"

  printf '%s\n' '#1735314626' 'echo PAYLOAD_RAN' > "${histfile}"
  rc=0
  output="$( (PATH="${stub}:${tools}" && import_history "${histfile}" "${marker}") 2>&1)" || rc=$?
  check 'imports and writes marker' \
    "$([[ "${rc}" == 0 && -e "${marker}" && "$(< "${calls}")" == "import bash|${histfile}" ]] && printf 'true')"

  rc=0
  output="$( (PATH="${stub}:${tools}" && import_history "${histfile}" "${marker}") 2>&1)" || rc=$?
  local -a call_lines=()
  if [[ -e "${calls}" ]]; then
    mapfile -t call_lines < "${calls}"
  fi
  check 'marker present skips import' \
    "$([[ "${rc}" == 0 && "${#call_lines[@]}" == 1 ]] && printf 'true')"

  local -r fail_marker="${root}/state-fail/${MARKER_REL}"
  printf '1\n' > "${exit_code}"
  rc=0
  output="$( (PATH="${stub}:${tools}" && import_history "${histfile}" "${fail_marker}") 2>&1)" || rc=$?
  check 'failed import exits non-zero without marker' \
    "$([[ "${rc}" != 0 && ! -e "${fail_marker}" ]] && printf 'true')"

  # Through the real entry point in a child process, so set -e and the ERR trap
  # are in force as on a live apply.
  local script_path
  script_path="$(realpath -- "${BASH_SOURCE[0]}")"
  readonly script_path
  local -r e2e_state="${root}/state-e2e"
  mkdir --parents -- "${e2e_state}/${HISTORY_REL%/*}"
  printf '%s\n' 'echo PAYLOAD_RAN' > "${e2e_state}/${HISTORY_REL}"
  rc=0
  output="$(env --ignore-environment "PATH=${stub}:${tools}" "HOME=${root}" "XDG_STATE_HOME=${e2e_state}" \
    "${BASH}" -- "${script_path}" 2>&1)" || rc=$?
  check 'failed import through main: exit 1 with one ERROR line and no ERR trap line' \
    "$([[ "${rc}" -eq 1 && "${output}" == *"${ERROR_FIELD}atuin history import: importing"*'failed'
      && "${output}" != *$'\n'* && "${output}" != *'error: line'* ]] && printf 'true')"
  rc=0
  output="$(TMPDIR="${root}/does-not-exist" "${BASH}" -- "${script_path}" "${SELF_TEST_FLAG}" 2>&1)" || rc=$?
  check 'self-test with an unwritable TMPDIR: exit 1 with one ERROR line and no ERR trap line' \
    "$([[ "${rc}" -eq 1 && "${output}" == *"${ERROR_FIELD}${TMP_DIR_ERROR}"*
      && "${output}" != *"${ERROR_FIELD}"*"${ERROR_FIELD}"* && "${output}" != *'error: line'* ]] \
      && printf 'true')"

  local -r interactive="${script_path%/*}/../dot_config/exact_bash/interactive.bash"
  local -r histfile_line="export HISTFILE=\"\${XDG_STATE_HOME}/${HISTORY_REL}\""
  check 'HISTFILE matches interactive.bash' \
    "$([[ -r "${interactive}" ]] && grep --quiet --line-regexp --fixed-strings -- "${histfile_line}" "${interactive}" \
      && printf 'true')"

  if ((failures > 0)); then
    printf '\n%d case(s) failed\n' "${failures}"
    exit 1
  fi
  printf '\nall cases passed\n'
  exit 0
}

# @description Exit with a usage line unless the arguments are none or exactly
# --self-test, so a mistyped flag cannot fall through to the live import.
# @arg $@ args Command-line arguments of the script.
# @stderr One-line usage message when an argument is not accepted.
# @exitcode 0 for no arguments or exactly --self-test, exits 2 otherwise.
function validate_args() {
  local -r mode="${1:-}"
  if (($# == 0)); then
    return 0
  fi
  if (($# == 1)) && [[ "${mode}" == "${SELF_TEST_FLAG}" ]]; then
    return 0
  fi
  log_err "usage: run_after_80-import-atuin-history.sh [${SELF_TEST_FLAG}]"
  exit "${EXIT_USAGE}"
}

# @description Import bash history into atuin, or run the self-test.
# @arg $1 mode Optional --self-test.
# @exitcode 0 on success or skip, 1 when the import or the self-test fails.
function main() {
  local -r mode="${1:-}"
  trap cleanup EXIT
  if [[ "${mode}" == "${SELF_TEST_FLAG}" ]]; then
    self_test
  fi
  local -r state="${XDG_STATE_HOME:-${HOME}/.local/state}"
  import_history "${state}/${HISTORY_REL}" "${state}/${MARKER_REL}"
}

validate_args "$@"
main "$@"
