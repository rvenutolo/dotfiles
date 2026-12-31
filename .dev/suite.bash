#!/usr/bin/env bash

# State and helpers for the *.test.sh suites in this directory. Sourced, never
# run; the shebang is what lint-bash.sh finds shell files by.

# The suite's scratch directory; suite::cleanup removes it.
tmp_root=''
# Case counts, incremented by suite::report.
declare -i passed=0
declare -i failed=0

# @description Remove the suite's temp root, tmp_root, if one was made.
# @noargs
function suite::cleanup() {
  if [[ -n "${tmp_root}" ]]; then
    rm --recursive --force -- "${tmp_root}"
  fi
}

# @description Record one case result and print its line.
# @arg $1 name case name
# @arg $2 ok "true" when the case passed
# @arg $3 detail context printed on failure
# @set passed incremented when the case passed
# @set failed incremented when the case failed
# @stdout one ok line, or a FAIL line and the detail
function suite::report() {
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

# @description Count the error lines in checker output: ERR-trap lines and
# ERROR log lines. An operational failure is one fact, so it must print one
# error line, not one per command substitution the exit passes through.
# @arg $1 output checker output
# @stdout the count
function suite::count_error_lines() {
  local -r output="$1"
  local line
  local -i count=0
  while IFS= read -r line; do
    case "${line}" in
      'error: line '* | *'] ERROR '*)
        count+=1
        ;;
      *) ;;
    esac
  done <<< "${output}"
  printf '%d\n' "${count}"
}
