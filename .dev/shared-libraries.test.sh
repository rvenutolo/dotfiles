#!/usr/bin/env bash

# @description Test suite for the libraries in this directory, log.bash and
# suite.bash, for every checker refusing to run without log.bash, and for
# every other suite telling a failed setup from a failed case. It reports its
# cases itself instead of through suite.bash, which is under test.
# Runs from the shared-libraries-test pre-commit hook and by hand.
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
readonly LOG_LIB="${SCRIPT_DIR}/log.bash"
readonly SUITE_LIB="${SCRIPT_DIR}/suite.bash"
readonly EXIT_CANNOT_RUN=2
readonly DIGITS='0123456789'
# What log.bash writes ahead of the level: a bracketed ISO 8601 timestamp.
readonly STAMP="\\[[${DIGITS}]{4}-[${DIGITS}]{2}-[${DIGITS}]{2}T[${DIGITS}:]{8}[+-][${DIGITS}]{4}\\]"

scratch=''
declare -i ok_count=0
declare -i fail_count=0

# @description Remove the scratch directory, if one was made.
# @noargs
function remove_scratch() {
  if [[ -n "${scratch}" ]]; then
    rm --recursive --force -- "${scratch}"
  fi
}

# @description Record a case that passes when two strings are equal.
# @arg $1 name case name
# @arg $2 want expected string
# @arg $3 got actual string
# @stdout one ok or FAIL line
function check_equal() {
  local -r name="$1"
  local -r want="$2"
  local -r got="$3"
  if [[ "${got}" == "${want}" ]]; then
    ok_count+=1
    printf 'ok   %s\n' "${name}"
  else
    fail_count+=1
    printf 'FAIL %s\n     want: %q\n     got:  %q\n' "${name}" "${want}" "${got}"
  fi
}

# @description Run statements in a fresh strict-mode bash that has sourced a
# library, and print their stdout, stderr, and exit status.
# @arg $1 lib library path
# @arg $2 body statements to run
# @stdout `out=<stdout>`, `err=<stderr>`, `status=<status>`, joined by newlines
function run_with() {
  local -r lib="$1"
  local -r body="$2"
  local -i status=0
  # shellcheck disable=SC2016 # $1 belongs to the child shell
  bash -c 'set -Eeuo pipefail; source "$1"; '"${body}" bash "${lib}" \
    > "${scratch}/out" 2> "${scratch}/err" || status=$?
  printf 'out=%s\nerr=%s\nstatus=%s\n' "$(< "${scratch}/out")" "$(< "${scratch}/err")" "${status}"
}

# @description Cases for log.bash.
# @noargs
function log_cases() {
  local level function_name line pattern matched
  for level in 'INFO ' 'WARN ' 'ERROR'; do
    case "${level}" in
      'INFO ') function_name='log::info' ;;
      'WARN ') function_name='log::warn' ;;
      *) function_name='log::err' ;;
    esac
    line="$(run_with "${LOG_LIB}" "${function_name} 'two words %s'")"
    pattern="^out="$'\n'"err=${STAMP} ${level} two words %s"$'\n'"status=0\$"
    matched='no'
    if [[ "${line}" =~ ${pattern} ]]; then
      matched='yes'
    fi
    check_equal "${function_name}: one stamped ${level%% *} line on stderr, message verbatim" 'yes' "${matched}"
  done
}

# @description Cases for suite.bash.
# @noargs
function suite_cases() {
  local errors
  # shellcheck disable=SC2016 # the variables belong to the child shell
  check_equal 'suite::report: counts a pass and hides its detail' \
    $'out=ok   a case\n1 0\nerr=\nstatus=0' \
    "$(run_with "${SUITE_LIB}" 'suite::report "a case" true "hidden"; printf "%s %s\n" "${passed}" "${failed}"')"
  # shellcheck disable=SC2016 # the variables belong to the child shell
  check_equal 'suite::report: counts a failure and shows its detail' \
    $'out=FAIL a case\n     why\n0 1\nerr=\nstatus=0' \
    "$(run_with "${SUITE_LIB}" 'suite::report "a case" false "why"; printf "%s %s\n" "${passed}" "${failed}"')"
  check_equal 'suite::report: an empty verdict is a failure' \
    $'out=FAIL a case\n     why\nerr=\nstatus=0' \
    "$(run_with "${SUITE_LIB}" 'suite::report "a case" "" "why"')"

  mkdir -- "${scratch}/root" "${scratch}/sibling"
  : > "${scratch}/root/file"
  check_equal 'suite::cleanup: runs' $'out=\nerr=\nstatus=0' \
    "$(run_with "${SUITE_LIB}" "tmp_root='${scratch}/root'; suite::cleanup")"
  check_equal 'suite::cleanup: removes tmp_root and nothing beside it' 'gone kept' \
    "$([[ -e "${scratch}/root" ]] || printf 'gone ')$([[ -d "${scratch}/sibling" ]] && printf 'kept')"
  check_equal 'suite::cleanup: succeeds when no temp root was made' $'out=\nerr=\nstatus=0' \
    "$(run_with "${SUITE_LIB}" 'suite::cleanup')"

  errors=$'error: line 3 (exit 1): false\nplain ERROR text\n[stamp] WARN  a warning\n[stamp] ERROR a failure'
  check_equal 'suite::count_error_lines: counts ERR-trap and ERROR log lines only' \
    $'out=2\nerr=\nstatus=0' \
    "$(run_with "${SUITE_LIB}" "suite::count_error_lines '${errors}'")"
  check_equal 'suite::count_error_lines: no output has none' $'out=0\nerr=\nstatus=0' \
    "$(run_with "${SUITE_LIB}" "suite::count_error_lines ''")"
}

# @description A checker that cannot load log.bash exits 2, not the 1 that
# means it found violations.
# @noargs
function missing_library_cases() {
  local checker
  local -i status
  local -i checkers=0
  mkdir -- "${scratch}/alone"
  for checker in "${SCRIPT_DIR}"/*.sh; do
    if [[ "${checker}" == *.test.sh ]]; then
      continue
    fi
    checkers+=1
    cp -- "${checker}" "${scratch}/alone/"
    status=0
    "${scratch}/alone/${checker##*/}" > /dev/null 2> "${scratch}/err" || status=$?
    check_equal "${checker##*/}: exits ${EXIT_CANNOT_RUN} naming log.bash when it is missing" "${EXIT_CANNOT_RUN} named" \
      "${status} $(grep --quiet --fixed-strings 'alone/log.bash: No such file' -- "${scratch}/err" && printf 'named')"
  done
  if ((checkers == 0)); then
    printf 'no checker found in %s\n' "${SCRIPT_DIR}" >&2
    exit "${EXIT_CANNOT_RUN}"
  fi
}

# @description A suite that cannot make its temp directory exits 2, not the 1
# that means a case failed, with one error line.
# @noargs
function suite_setup_cases() {
  local suite got
  local -i status
  local -i suites=0
  for suite in "${SCRIPT_DIR}"/*.test.sh; do
    if [[ "${suite}" == "${SCRIPT_PATH}" ]]; then
      continue
    fi
    suites+=1
    status=0
    TMPDIR="${scratch}/absent" "${suite}" > "${scratch}/out" 2> "${scratch}/err" || status=$?
    # mktemp writes its own line first.
    got="$(grep --invert-match '^mktemp: ' -- "${scratch}/err" || true)"
    if [[ "${got}" =~ ^${STAMP}\ ERROR\ (.*)$ ]]; then
      got="${BASH_REMATCH[1]}"
    fi
    check_equal "${suite##*/}: exits ${EXIT_CANNOT_RUN} with one error line when it cannot set up" \
      "${EXIT_CANNOT_RUN} cannot create a temp directory" "${status} ${got}$(< "${scratch}/out")"
  done
  if ((suites == 0)); then
    printf 'no other suite found in %s\n' "${SCRIPT_DIR}" >&2
    exit "${EXIT_CANNOT_RUN}"
  fi
}

# @description Run every case, print a summary, and exit non-zero on any failure.
# @noargs
function main() {
  trap remove_scratch EXIT
  if ! scratch="$(mktemp --directory)"; then
    printf 'cannot create a temp directory\n' >&2
    exit "${EXIT_CANNOT_RUN}"
  fi
  # bash words the missing-file error in the user's language.
  export LC_ALL=C

  log_cases
  suite_cases
  missing_library_cases
  suite_setup_cases

  printf '\n%d passed, %d failed\n' "${ok_count}" "${fail_count}"
  if ((fail_count != 0)); then
    exit 1
  fi
}

main "$@"
