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
# Enough filler keys after the match that their text exceeds a pipe buffer.
readonly FILLER_KEYS=20000

TMP_ROOT=''
declare -i PASSED=0
declare -i FAILED=0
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
# tree's scratch HOME, capturing stderr and the exit status into ERR and STATUS.
# @arg $1 dir fixture tree root
# @arg $2 cwd directory to run it from
# @arg $@ arguments for the checker
function run_checker() {
  local -r dir="$1"
  local -r cwd="$2"
  shift 2
  STATUS=0
  (cd -- "${cwd}" && HOME="${dir}/home" "${dir}/${CHECKER_REL}" "$@") \
    > /dev/null 2> "${TMP_ROOT}/stderr" || STATUS=$?
  ERR="$(< "${TMP_ROOT}/stderr")"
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
    error_lines="$(count_error_lines "${ERR}")"
  fi
  if ((STATUS == want && error_lines == 1)) && [[ "${ERR}" == *"${needle}"* ]]; then
    report "${name}" 0 ''
  else
    report "${name}" 1 "status=${STATUS} want=${want} error_lines=${error_lines} err=${ERR}"
  fi
}

# @description Run every case, print a summary, and exit non-zero on any failure.
# @noargs
function main() {
  trap cleanup EXIT
  TMP_ROOT="$(mktemp --directory)"
  local tree

  tree="${TMP_ROOT}/matched"
  write_data "${tree}" 'scripts' 'scripts_dir'
  run_checker "${tree}" "${tree}" "${GIT_REPOS_ONLY}"
  if ((STATUS == EXIT_OK)) && [[ "${ERR}" != *"${UNMATCHED}"* ]]; then
    report 'matching key ahead of many others is found' 0 ''
  else
    report 'matching key ahead of many others is found' 1 "status=${STATUS} err=${ERR}"
  fi

  tree="${TMP_ROOT}/unmatched"
  write_data "${tree}" 'scripts' 'other_dir'
  run_checker "${tree}" "${tree}" "${GIT_REPOS_ONLY}"
  expect 'git_repos entry without a key is reported' "${EXIT_MISSING}" "${UNMATCHED}.scripts_dir: scripts"

  run_checker "${tree}" "${TMP_ROOT}" "${GIT_REPOS_ONLY}"
  expect 'run from another directory reads its own data file' "${EXIT_MISSING}" "${UNMATCHED}.scripts_dir: scripts"

  tree="${TMP_ROOT}/unreadable"
  write_data "${tree}" 'scripts' 'scripts_dir'
  chmod "${UNREADABLE_MODE}" -- "${tree}/${DATA_NAME}"
  run_checker "${tree}" "${tree}" "${GIT_REPOS_ONLY}"
  expect 'unreadable data file exits non-zero' "${EXIT_CANNOT_RUN}" "${DATA_NAME}"

  tree="${TMP_ROOT}/absent"
  make_tree "${tree}"
  run_checker "${tree}" "${tree}" "${GIT_REPOS_ONLY}"
  expect 'missing data file exits non-zero' "${EXIT_CANNOT_RUN}" "${DATA_NAME}"

  tree="${TMP_ROOT}/empty"
  make_tree "${tree}"
  : > "${tree}/${DATA_NAME}"
  run_checker "${tree}" "${tree}" "${GIT_REPOS_ONLY}"
  expect 'empty data file exits non-zero' "${EXIT_CANNOT_RUN}" "${DATA_NAME}"

  tree="${TMP_ROOT}/no-repos"
  make_tree "${tree}"
  printf 'git_repos: []\npaths:\n  scripts_dir: projects/scripts\n' > "${tree}/${DATA_NAME}"
  run_checker "${tree}" "${tree}" "${GIT_REPOS_ONLY}"
  expect 'empty git_repos list exits non-zero' "${EXIT_CANNOT_RUN}" "${DATA_NAME}"

  tree="${TMP_ROOT}/paths-present"
  make_tree "${tree}"
  printf 'git_repos:\n  - scripts\npaths:\n  scripts_dir: projects/scripts\n  conf: conf.toml\n' \
    > "${tree}/${DATA_NAME}"
  mkdir --parents -- "${tree}/home/projects/scripts"
  : > "${tree}/home/conf.toml"
  run_checker "${tree}" "${tree}"
  expect 'full run passes when every path exists' "${EXIT_OK}" ''

  rm --force -- "${TMP_ROOT}/paths-present/home/conf.toml"
  run_checker "${tree}" "${tree}"
  expect 'full run reports a missing path' "${EXIT_MISSING}" "${MISSING}${tree}/home/conf.toml (conf)"

  printf '%d passed, %d failed\n' "${PASSED}" "${FAILED}"
  if ((FAILED != 0)); then
    exit 1
  fi
}

main "$@"
