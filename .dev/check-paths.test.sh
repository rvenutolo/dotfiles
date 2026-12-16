#!/usr/bin/env bash

# @description Test suite for .dev/check-paths.sh. Runs its `--git-repos-only`
# check against scratch `.chezmoidata.yaml` fixtures, each in its own tree with
# a copy of the checker at `.dev/check-paths.sh`.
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
# Where each fixture tree holds its copy of the checker.
readonly CHECKER_REL='.dev/check-paths.sh'
readonly EXIT_OK=0
readonly EXIT_MISSING=1
readonly UNMATCHED='git_repos entry has no matching paths'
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

# @description Write a fixture tree: a copy of the checker, and a data file
# whose `paths` map holds `<repo>_dir` first, then FILLER_KEYS more keys, and
# whose `git_repos` lists one repo.
# @arg $1 dir fixture tree root
# @arg $2 repo the git_repos entry
# @arg $3 key the first paths key
function write_data() {
  local -r dir="$1"
  local -r repo="$2"
  local -r key="$3"
  local -i i
  mkdir --parents -- "${dir}/${CHECKER_REL%/*}"
  cp -- "${CHECKER}" "${dir}/${CHECKER_REL}"
  {
    printf 'git_repos:\n  - %s\npaths:\n  %s: projects/%s\n' "${repo}" "${key}" "${repo}"
    for ((i = 0; i < FILLER_KEYS; i++)); do
      printf '  filler_key_%s_dir: filler/%s\n' "${i}" "${i}"
    done
  } > "${dir}/.chezmoidata.yaml"
}

# @description Run a fixture tree's copy of the checker from the tree root,
# capturing stderr and the exit status into ERR and STATUS.
# @arg $1 dir fixture tree root
function run_checker() {
  local -r dir="$1"
  STATUS=0
  (cd -- "${dir}" && "${dir}/${CHECKER_REL}" --git-repos-only) > /dev/null 2> "${TMP_ROOT}/stderr" || STATUS=$?
  ERR="$(< "${TMP_ROOT}/stderr")"
}

# @description Run every case, print a summary, and exit non-zero on any failure.
# @noargs
function main() {
  trap cleanup EXIT
  TMP_ROOT="$(mktemp --directory)"

  write_data "${TMP_ROOT}/matched" 'scripts' 'scripts_dir'
  run_checker "${TMP_ROOT}/matched"
  if ((STATUS == EXIT_OK)) && [[ "${ERR}" != *"${UNMATCHED}"* ]]; then
    report 'matching key ahead of many others is found' 0 ''
  else
    report 'matching key ahead of many others is found' 1 "status=${STATUS} err=${ERR}"
  fi

  write_data "${TMP_ROOT}/unmatched" 'scripts' 'other_dir'
  run_checker "${TMP_ROOT}/unmatched"
  if ((STATUS == EXIT_MISSING)) && [[ "${ERR}" == *"${UNMATCHED}.scripts_dir: scripts"* ]]; then
    report 'git_repos entry without a key is reported' 0 ''
  else
    report 'git_repos entry without a key is reported' 1 "status=${STATUS} err=${ERR}"
  fi

  printf '%d passed, %d failed\n' "${PASSED}" "${FAILED}"
  if ((FAILED != 0)); then
    exit 1
  fi
}

main "$@"
