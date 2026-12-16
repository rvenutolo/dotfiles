#!/usr/bin/env bash

# @description Test suite for .dev/check-renovate-digests.sh. Runs the checker
# against scratch `.chezmoiexternal.toml.tmpl` fixtures, each in its own tree
# with a copy of the checker at `.dev/check-renovate-digests.sh`.
# Runs from the check-renovate-digests-test pre-commit hook and by hand.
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
readonly CHECKER="${SCRIPT_DIR}/check-renovate-digests.sh"
# Where each fixture tree holds its copy of the checker and its externals file.
readonly CHECKER_REL='.dev/check-renovate-digests.sh'
readonly EXTERNALS_NAME='.chezmoiexternal.toml.tmpl'
readonly EXIT_OK=0
readonly EXIT_MISSING=1
readonly EXIT_CANNOT_RUN=2
readonly UNREADABLE_MODE='000'
readonly NO_DIGEST='no digest in url after: '
readonly TAG_A='# renovate: datasource=github-digest depName=owner/a branch=main'
readonly TAG_B='# renovate: datasource=github-digest depName=owner/b branch=main'
readonly SHA_A='a1b1c1d1e1f11111111111111111111111111111'
readonly SHA_B='a2b2c2d2e2f22222222222222222222222222222'
readonly URL_A="url = 'https://raw.githubusercontent.com/owner/a/${SHA_A}/file'"
readonly URL_B="url = 'https://raw.githubusercontent.com/owner/b/${SHA_B}/file'"
readonly URL_UNPINNED="url = 'https://raw.githubusercontent.com/owner/a/main/file'"

tmp_root=''
declare -i passed=0
declare -i failed=0
err=''
status=0

# @description Write one timestamped, levelled line to stderr.
# @arg $1 level
# @arg $2 message
# @stderr the line
function log() {
  local -r level="$1"
  local -r message="$2"
  local timestamp
  timestamp="$(date '+%Y-%m-%dT%H:%M:%S%z')"
  readonly timestamp
  printf '[%s] %-5s %s\n' "${timestamp}" "${level}" "${message}" >&2
}

# @description Log at INFO level.
# @arg $1 message
# @stderr the line
function log_info() {
  local -r message="$1"
  log 'INFO' "${message}"
}

# @description Log at WARN level.
# @arg $1 message
# @stderr the line
function log_warn() {
  local -r message="$1"
  log 'WARN' "${message}"
}

# @description Log at ERROR level.
# @arg $1 message
# @stderr the line
function log_err() {
  local -r message="$1"
  log 'ERROR' "${message}"
}

# @description Remove the suite's temp root, if one was made.
# @noargs
function cleanup() {
  if [[ -n "${tmp_root}" ]]; then
    rm --recursive --force -- "${tmp_root}"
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
    passed+=1
    printf 'ok   %s\n' "${name}"
  else
    failed+=1
    printf 'FAIL %s\n' "${name}"
    printf '     %s\n' "${detail}"
  fi
}

# @description Create a fixture tree holding a copy of the checker.
# @arg $1 dir fixture tree root
function make_tree() {
  local -r dir="$1"
  mkdir --parents -- "${dir}/${CHECKER_REL%/*}"
  cp -- "${CHECKER}" "${dir}/${CHECKER_REL}"
}

# @description Write a fixture tree whose externals file holds the given lines,
# each newline-terminated.
# @arg $1 dir fixture tree root
# @arg $@ lines of the externals file
function write_externals() {
  local -r dir="$1"
  shift
  make_tree "${dir}"
  printf '%s\n' "$@" > "${dir}/${EXTERNALS_NAME}"
}

# @description Run a fixture tree's copy of the checker, capturing stderr and
# the exit status into err and status.
# @arg $1 dir fixture tree root
# @arg $2 cwd directory to run it from
function run_checker() {
  local -r dir="$1"
  local -r cwd="$2"
  status=0
  (cd -- "${cwd}" && "${dir}/${CHECKER_REL}") > /dev/null 2> "${tmp_root}/stderr" || status=$?
  err="$(< "${tmp_root}/stderr")"
}

# @description Count the error lines in checker output: ERR-trap lines and
# ERROR log lines.
# @arg $1 checker output
# @stdout the count
function count_error_lines() {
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

# @description Assert the last run's status and that its stderr contains a
# string and, optionally, not another. A run that could not check must print
# exactly one error line.
# @arg $1 name case name
# @arg $2 want expected exit status
# @arg $3 needle text stderr must contain ('' for no check)
# @arg $4 unwanted text stderr must not contain (optional)
function expect() {
  local -r name="$1"
  local -r want="$2"
  local -r needle="$3"
  local -r unwanted="${4:-}"
  local -i error_lines=1
  if ((want == EXIT_CANNOT_RUN)); then
    error_lines="$(count_error_lines "${err}")"
  fi
  if ((status == want && error_lines == 1)) && [[ "${err}" == *"${needle}"* ]] \
    && [[ -z "${unwanted}" || "${err}" != *"${unwanted}"* ]]; then
    report "${name}" 0 ''
  else
    report "${name}" 1 "status=${status} want=${want} error_lines=${error_lines} err=${err}"
  fi
}

# @description Run every case, print a summary, and exit non-zero on any failure.
# @noargs
function main() {
  trap cleanup EXIT
  tmp_root="$(mktemp --directory)"
  local tree

  tree="${tmp_root}/pinned"
  write_externals "${tree}" "${TAG_A}" "['a']" "${URL_A}" '' "${TAG_B}" "['b']" "${URL_B}"
  run_checker "${tree}" "${tree}"
  expect 'every tagged entry with a digest passes' "${EXIT_OK}" ''

  tree="${tmp_root}/unpinned-first"
  write_externals "${tree}" "${TAG_A}" "['a']" "${URL_UNPINNED}" '' "${TAG_B}" "['b']" "${URL_B}"
  run_checker "${tree}" "${tree}"
  expect 'tagged entry without a digest is reported' "${EXIT_MISSING}" "${NO_DIGEST}${TAG_A}" "${TAG_B}"

  run_checker "${tree}" "${tmp_root}"
  expect 'run from another directory reads its own externals file' "${EXIT_MISSING}" "${NO_DIGEST}${TAG_A}"

  tree="${tmp_root}/unpinned-last"
  write_externals "${tree}" "${TAG_A}" "['a']" "${URL_A}" '' "${TAG_B}" "['b']" "${URL_UNPINNED}"
  run_checker "${tree}" "${tree}"
  expect 'last tagged entry without a digest is reported' "${EXIT_MISSING}" "${NO_DIGEST}${TAG_B}" "${TAG_A}"

  tree="${tmp_root}/untagged-after"
  write_externals "${tree}" "${TAG_A}" "['a']" "${URL_UNPINNED}" '' "['untagged']" "${URL_B}"
  run_checker "${tree}" "${tree}"
  expect 'untagged entry digest does not count for the tagged one' "${EXIT_MISSING}" "${NO_DIGEST}${TAG_A}"

  tree="${tmp_root}/no-url"
  write_externals "${tree}" "${TAG_A}" "['a']" "type = 'file'" '' "${TAG_B}" "['b']" "${URL_B}"
  run_checker "${tree}" "${tree}"
  expect 'next tagged entry digest does not count' "${EXIT_MISSING}" "${NO_DIGEST}${TAG_A}" "${TAG_B}"

  tree="${tmp_root}/unterminated-tag"
  write_externals "${tree}" "${TAG_A}" "['a']" "${URL_A}" '' "${TAG_B}"
  truncate --size=-1 -- "${tree}/${EXTERNALS_NAME}"
  run_checker "${tree}" "${tree}"
  expect 'tagged comment on an unterminated last line is reported' "${EXIT_MISSING}" "${NO_DIGEST}${TAG_B}" "${TAG_A}"

  tree="${tmp_root}/unterminated-url"
  write_externals "${tree}" "${TAG_A}" "['a']" "${URL_A}"
  truncate --size=-1 -- "${tree}/${EXTERNALS_NAME}"
  run_checker "${tree}" "${tree}"
  expect 'digest url on an unterminated last line passes' "${EXIT_OK}" ''

  tree="${tmp_root}/absent"
  make_tree "${tree}"
  run_checker "${tree}" "${tree}"
  expect 'missing externals file exits non-zero' "${EXIT_CANNOT_RUN}" "${EXTERNALS_NAME}"

  tree="${tmp_root}/unreadable"
  write_externals "${tree}" "${TAG_A}" "['a']" "${URL_A}"
  chmod "${UNREADABLE_MODE}" -- "${tree}/${EXTERNALS_NAME}"
  run_checker "${tree}" "${tree}"
  expect 'unreadable externals file exits non-zero' "${EXIT_CANNOT_RUN}" "${EXTERNALS_NAME}"

  tree="${tmp_root}/empty"
  make_tree "${tree}"
  : > "${tree}/${EXTERNALS_NAME}"
  run_checker "${tree}" "${tree}"
  expect 'empty externals file exits non-zero' "${EXIT_CANNOT_RUN}" "${EXTERNALS_NAME}"

  tree="${tmp_root}/untagged-only"
  write_externals "${tree}" "['untagged']" "${URL_B}"
  run_checker "${tree}" "${tree}"
  expect 'externals file with no tagged entry exits non-zero' "${EXIT_CANNOT_RUN}" "${EXTERNALS_NAME}"

  printf '%d passed, %d failed\n' "${passed}" "${failed}"
  if ((failed != 0)); then
    exit 1
  fi
}

main "$@"
