#!/usr/bin/env bash

if ((BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4))); then
  printf '%s\n' 'bash 4.4+ required' >&2
  exit 1
fi

set -Eeuo pipefail
shopt -s inherit_errexit
IFS=$'\n\t'
trap 'printf "error: line %s (exit %s): %s\n" "${LINENO}" "$?" "${BASH_COMMAND}" >&2' ERR

# Import this host's bash history into atuin, once, then leave a marker so later
# applies skip it.
#
# Runs on every apply (run_ prefix, not run_once_): a run_once_ script that
# skipped because atuin was not installed yet would never run again on that
# host. A host without atuin, or without a bash history file yet, is skipped
# and retried on the next apply. A failed import fails the apply and writes no
# marker, so it is retried too.

# Self-test scratch directory, removed by the EXIT trap self_test arms.
tmp_root=''

# @description Log a timestamped message to stderr.
# @arg $1 level Severity label (INFO, WARN).
# @arg $2 message Text to log.
function log() {
  printf '[%s] %-5s %s\n' "$(date '+%Y-%m-%dT%H:%M:%S%z')" "$1" "$2" >&2
}
function log_info() { log 'INFO' "$*"; }
function log_warn() { log 'WARN' "$*"; }

# @description Import a bash history file into atuin unless already done.
# @arg $1 histfile Bash history file to import.
# @arg $2 marker File whose existence records a finished import.
# @exitcode 0 when imported, already imported, or skipped; non-zero when the import fails.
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
    log_warn "atuin history import: importing ${histfile} failed"
    return 1
  fi
  mkdir --parents -- "${marker%/*}"
  touch -- "${marker}"
  log_info "atuin history import: imported ${histfile}"
}

# @description Record one self-test result.
# @arg $1 desc Case description.
# @arg $2 ok "true" if the case passed.
# @set failures Incremented when the case failed.
function check() {
  if [[ "$2" == 'true' ]]; then
    printf 'ok   %s\n' "$1"
  else
    printf 'FAIL %s\n' "$1"
    failures=$((failures + 1))
  fi
}

# @description Run the built-in test suite in a temp dir against a stub atuin.
# The real atuin is never run: PATH holds only the stub and the tools
# import_history needs.
# @set failures Count of failed cases.
# @set tmp_root Scratch directory, removed on exit.
# @exitcode 0 if every case passes, 1 otherwise.
function self_test() {
  failures=0
  trap '[[ -z "${tmp_root}" ]] || rm --recursive --force -- "${tmp_root}"' EXIT
  tmp_root="$(mktemp --directory)"
  local -r root="${tmp_root}"
  local -r tools="${root}/bin-tools"
  local -r stub="${root}/bin-atuin"
  local -r calls="${root}/calls"
  local -r exit_code="${root}/exit-code"
  local -r histfile="${root}/history"
  local -r marker="${root}/state/atuin/bash-history-imported"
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

  local -r fail_marker="${root}/state-fail/atuin/bash-history-imported"
  printf '1\n' > "${exit_code}"
  rc=0
  output="$( (PATH="${stub}:${tools}" && import_history "${histfile}" "${fail_marker}") 2>&1)" || rc=$?
  check 'failed import exits non-zero without marker' \
    "$([[ "${rc}" != 0 && ! -e "${fail_marker}" ]] && printf 'true')"

  local script_path
  script_path="$(realpath -- "${BASH_SOURCE[0]}")"
  readonly script_path
  local -r interactive="${script_path%/*}/../dot_config/exact_bash/interactive.bash"
  # shellcheck disable=SC2016 # literal line expected in interactive.bash
  local -r histfile_line='export HISTFILE="${XDG_STATE_HOME}/bash/history"'
  check 'HISTFILE matches interactive.bash' \
    "$([[ -r "${interactive}" ]] && grep --quiet --line-regexp --fixed-strings -- "${histfile_line}" "${interactive}" \
      && printf 'true')"

  if ((failures > 0)); then
    printf '\n%d case(s) failed\n' "${failures}"
    return 1
  fi
  printf '\nall cases passed\n'
}

# @description Exit with a usage line unless the arguments are none or exactly
# --self-test, so a mistyped flag cannot fall through to the live import.
# @arg $@ args Command-line arguments of the script.
# @stderr One-line usage message when an argument is not accepted.
# @exitcode 0 for no arguments or exactly --self-test, exits 2 otherwise.
function validate_args() {
  if (($# == 0)); then
    return 0
  fi
  if (($# == 1)) && [[ "$1" == '--self-test' ]]; then
    return 0
  fi
  printf 'usage: run_after_80-import-atuin-history.sh [--self-test]\n' >&2
  exit 2
}

# @description Import bash history into atuin, or run the self-test.
# @arg $@ args Nothing, or --self-test.
# @exitcode 0 on success or skip, 2 for an unexpected argument, non-zero when the import fails.
function main() {
  validate_args "$@"
  if [[ "${1:-}" == '--self-test' ]]; then
    local rc=0
    # `|| rc=$?` keeps a failing suite from firing the ERR trap on top of its own report.
    self_test || rc=$?
    exit "${rc}"
  fi
  local -r state="${XDG_STATE_HOME:-${HOME}/.local/state}"
  import_history "${state}/bash/history" "${state}/atuin/bash-history-imported"
}

main "$@"
