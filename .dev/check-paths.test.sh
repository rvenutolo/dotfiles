#!/usr/bin/env bash

# @description Test suite for .dev/check-paths.sh. Runs the checker against
# scratch `.chezmoidata.yaml` fixtures, each in its own tree with a copy of the
# checker at `.dev/check-paths.sh` and a scratch HOME at `home/`.
# Runs from the check-paths-test pre-commit hook and by hand.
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
readonly CHECKER="${SCRIPT_DIR}/check-paths.sh"
# Where each fixture tree holds its copy of the checker and its data file.
readonly CHECKER_REL='.dev/check-paths.sh'
readonly DATA_NAME='.chezmoidata.yaml'
readonly GIT_REPOS_ONLY='--git-repos-only'
readonly EXIT_OK=0
readonly EXIT_MISSING=1
readonly EXIT_CANNOT_RUN=2
readonly UNREADABLE_MODE='000'
readonly UNMATCHED='git_repos entry has no matching paths'
readonly MISSING='missing: '
readonly USAGE='usage: '
# Enough filler keys after the match that their text exceeds a pipe buffer.
readonly FILLER_KEYS=20000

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

# @description Create a fixture tree holding a copy of the checker and an
# empty scratch HOME.
# @arg $1 dir fixture tree root
function make_tree() {
  local -r dir="$1"
  mkdir --parents -- "${dir}/${CHECKER_REL%/*}" "${dir}/home"
  cp -- "${CHECKER}" "${dir}/${CHECKER_REL}"
}

# @description Write a fixture tree whose data file's `paths` map holds
# `<repo>_dir` first, then FILLER_KEYS more keys, and whose `git_repos` lists
# one repo.
# @arg $1 dir fixture tree root
# @arg $2 repo the git_repos entry
# @arg $3 key the first paths key
function write_data() {
  local -r dir="$1"
  local -r repo="$2"
  local -r key="$3"
  local -i i
  make_tree "${dir}"
  {
    printf 'git_repos:\n  - %s\npaths:\n  %s: projects/%s\n' "${repo}" "${key}" "${repo}"
    for ((i = 0; i < FILLER_KEYS; i++)); do
      printf '  filler_key_%s_dir: filler/%s\n' "${i}" "${i}"
    done
  } > "${dir}/${DATA_NAME}"
}

# @description Run a fixture tree's copy of the checker with HOME set to the
# tree's scratch HOME, capturing stderr and the exit status into err and status.
# @arg $1 dir fixture tree root
# @arg $2 cwd directory to run it from
# @arg $@ arguments for the checker
function run_checker() {
  local -r dir="$1"
  local -r cwd="$2"
  shift 2
  status=0
  (cd -- "${cwd}" && HOME="${dir}/home" "${dir}/${CHECKER_REL}" "$@") \
    > /dev/null 2> "${tmp_root}/stderr" || status=$?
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
# string. A run that could not check must print exactly one error line.
# @arg $1 name case name
# @arg $2 want expected exit status
# @arg $3 needle text stderr must contain ('' for no check)
function expect() {
  local -r name="$1"
  local -r want="$2"
  local -r needle="$3"
  local -i error_lines=1
  if ((want == EXIT_CANNOT_RUN)); then
    error_lines="$(count_error_lines "${err}")"
  fi
  if ((status == want && error_lines == 1)) && [[ "${err}" == *"${needle}"* ]]; then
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

  tree="${tmp_root}/matched"
  write_data "${tree}" 'scripts' 'scripts_dir'
  run_checker "${tree}" "${tree}" "${GIT_REPOS_ONLY}"
  if ((status == EXIT_OK)) && [[ "${err}" != *"${UNMATCHED}"* ]]; then
    report 'matching key ahead of many others is found' 0 ''
  else
    report 'matching key ahead of many others is found' 1 "status=${status} err=${err}"
  fi

  tree="${tmp_root}/unmatched"
  write_data "${tree}" 'scripts' 'other_dir'
  run_checker "${tree}" "${tree}" "${GIT_REPOS_ONLY}"
  expect 'git_repos entry without a key is reported' "${EXIT_MISSING}" "${UNMATCHED}.scripts_dir: scripts"

  run_checker "${tree}" "${tmp_root}" "${GIT_REPOS_ONLY}"
  expect 'run from another directory reads its own data file' "${EXIT_MISSING}" "${UNMATCHED}.scripts_dir: scripts"

  tree="${tmp_root}/unreadable"
  write_data "${tree}" 'scripts' 'scripts_dir'
  chmod "${UNREADABLE_MODE}" -- "${tree}/${DATA_NAME}"
  run_checker "${tree}" "${tree}" "${GIT_REPOS_ONLY}"
  expect 'unreadable data file exits non-zero' "${EXIT_CANNOT_RUN}" "${DATA_NAME}"

  tree="${tmp_root}/absent"
  make_tree "${tree}"
  run_checker "${tree}" "${tree}" "${GIT_REPOS_ONLY}"
  expect 'missing data file exits non-zero' "${EXIT_CANNOT_RUN}" "${DATA_NAME}"

  tree="${tmp_root}/empty"
  make_tree "${tree}"
  : > "${tree}/${DATA_NAME}"
  run_checker "${tree}" "${tree}" "${GIT_REPOS_ONLY}"
  expect 'empty data file exits non-zero' "${EXIT_CANNOT_RUN}" "${DATA_NAME}"

  tree="${tmp_root}/no-repos"
  make_tree "${tree}"
  printf 'git_repos: []\npaths:\n  scripts_dir: projects/scripts\n' > "${tree}/${DATA_NAME}"
  run_checker "${tree}" "${tree}" "${GIT_REPOS_ONLY}"
  expect 'empty git_repos list exits non-zero' "${EXIT_CANNOT_RUN}" "${DATA_NAME}"

  tree="${tmp_root}/paths-present"
  make_tree "${tree}"
  printf 'git_repos:\n  - scripts\npaths:\n  scripts_dir: projects/scripts\n  conf: conf.toml\n' \
    > "${tree}/${DATA_NAME}"
  mkdir --parents -- "${tree}/home/projects/scripts"
  : > "${tree}/home/conf.toml"
  run_checker "${tree}" "${tree}"
  expect 'full run passes when every path exists' "${EXIT_OK}" ''

  rm --force -- "${tmp_root}/paths-present/home/conf.toml"
  run_checker "${tree}" "${tree}"
  expect 'full run reports a missing path' "${EXIT_MISSING}" "${MISSING}${tree}/home/conf.toml (conf)"

  run_checker "${tree}" "${tree}" '--bogus'
  expect 'unknown argument exits 2' "${EXIT_CANNOT_RUN}" "${USAGE}"

  run_checker "${tree}" "${tree}" '--git-repos-only' 'extra'
  expect 'extra argument exits 2' "${EXIT_CANNOT_RUN}" "${USAGE}"

  printf '%d passed, %d failed\n' "${passed}" "${failed}"
  if ((failed != 0)); then
    exit 1
  fi
}

main "$@"
