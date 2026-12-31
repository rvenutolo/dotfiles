#!/usr/bin/env bash

# @description Test suite for .dev/check-commit-message-length.sh. Message
# files and scratch git repositories are built under a temp root; no real
# repository is read.
# Runs from the check-commit-message-length-test pre-commit hook and by hand.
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
REPO_ROOT="$(dirname -- "${SCRIPT_DIR}")"
readonly REPO_ROOT
readonly CHECKER="${SCRIPT_DIR}/check-commit-message-length.sh"
# The limit the checker must enforce.
readonly LIMIT=200
readonly EXIT_OK=0
readonly EXIT_VIOLATIONS=1
readonly EXIT_CANNOT_RUN=2
# Stands in for message text, which must never reach the output.
readonly BODY_MARKER='MESSAGE_TEXT_MUST_NOT_LEAK'
readonly TOO_LONG="has $((LIMIT + 1)) lines; the limit is ${LIMIT}"

tmp_root=''
declare -i passed=0
declare -i failed=0
out=''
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

# @description Print a message of the given number of lines.
# @arg $1 lines total line count, at least 3
# @stdout the message
function make_message() {
  local -r lines="$1"
  local -i i
  printf 'test: subject\n\n'
  for ((i = 3; i <= lines; i++)); do
    printf '%s %s\n' "${BODY_MARKER}" "${i}"
  done
}

# @description Run git in a fixture repository with a fixed identity and none
# of the caller's git configuration.
# @arg $1 repo repository path
# @arg $@ args git arguments
function fixture_git() {
  local -r repo="$1"
  shift
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 \
    GIT_AUTHOR_NAME='Test' GIT_AUTHOR_EMAIL='test@example.invalid' \
    GIT_COMMITTER_NAME='Test' GIT_COMMITTER_EMAIL='test@example.invalid' \
    git -C "${repo}" "$@"
}

# @description Add an empty commit whose message has the given line count.
# @arg $1 repo repository path
# @arg $2 lines message line count
function add_commit() {
  local -r repo="$1"
  local -r lines="$2"
  make_message "${lines}" > "${tmp_root}/draft"
  fixture_git "${repo}" commit --quiet --allow-empty --file="${tmp_root}/draft"
}

# @description Run the checker from a directory, capturing its combined output
# and exit status into out and status.
# @arg $1 dir directory to run it from
# @arg $@ args checker arguments
# @set out
# @set status
function run_checker() {
  local -r dir="$1"
  shift
  status=0
  out="$(cd -- "${dir}" && GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 "${CHECKER}" "$@" 2>&1)" || status=$?
}

# @description Record a case that passes when the last run exited with a
# status, printed a string, and leaked no message text.
# @arg $1 name case name
# @arg $2 want_status expected exit status
# @arg $3 want string the output must contain; empty requires no output
# @stdout one ok or FAIL line
function expect() {
  local -r name="$1"
  local -r want_status="$2"
  local -r want="$3"
  local verdict='pass'
  if ((status != want_status)) || [[ "${out}" == *"${BODY_MARKER}"* ]]; then
    verdict='fail'
  elif [[ -z "${want}" && -n "${out}" ]] || [[ "${out}" != *"${want}"* ]]; then
    verdict='fail'
  fi
  if [[ "${verdict}" == 'pass' ]]; then
    passed+=1
    printf 'ok   %s\n' "${name}"
  else
    failed+=1
    printf 'FAIL %s\n     status=%s want=%s out=%s\n' "${name}" "${status}" "${want_status}" "${out}"
  fi
}

# @description Cases for --file.
# @noargs
function file_cases() {
  local -r file="${tmp_root}/message"
  local -r scissors='# ------------------------ >8 ------------------------'

  make_message "${LIMIT}" > "${file}"
  run_checker "${tmp_root}" --file "${file}"
  expect 'file: a message at the limit passes' "${EXIT_OK}" ''

  make_message "$((LIMIT + 1))" > "${file}"
  run_checker "${tmp_root}" --file "${file}"
  expect 'file: a message over the limit fails' "${EXIT_VIOLATIONS}" "${TOO_LONG}"

  { make_message 5 && printf '%s\n' "${scissors}" && seq "$((LIMIT * 2))"; } > "${file}"
  run_checker "${tmp_root}" --file "${file}"
  expect 'file: the diff below the scissors line is not counted' "${EXIT_OK}" ''

  { make_message "$((LIMIT + 1))" && printf '%s\n' "${scissors}" && seq 5; } > "${file}"
  run_checker "${tmp_root}" --file "${file}"
  expect 'file: a long message above the scissors line fails' "${EXIT_VIOLATIONS}" "${TOO_LONG}"

  { make_message 5 && seq --format='# file %g' "$((LIMIT * 2))"; } > "${file}"
  run_checker "${tmp_root}" --file "${file}"
  expect 'file: comment lines are not counted' "${EXIT_OK}" ''

  run_checker "${tmp_root}" --file "${tmp_root}/absent"
  expect 'file: a missing file exits 2' "${EXIT_CANNOT_RUN}" 'cannot read'
}

# @description Cases for --range.
# @noargs
function range_cases() {
  local -r repo="${tmp_root}/repo"
  local long_commit
  fixture_git "${tmp_root}" init --quiet --initial-branch=main -- "${repo}"
  # A long message on the base side must not count against the branch.
  add_commit "${repo}" "$((LIMIT + 1))"
  fixture_git "${repo}" switch --quiet --create topic
  add_commit "${repo}" "${LIMIT}"
  add_commit "${repo}" 3
  run_checker "${repo}" --range main topic
  expect 'range: only the commits of the range are checked' "${EXIT_OK}" '2 commit(s) checked'

  add_commit "${repo}" "$((LIMIT + 1))"
  long_commit="$(fixture_git "${repo}" rev-parse HEAD)"
  readonly long_commit
  add_commit "${repo}" 3
  run_checker "${repo}" --range main topic
  expect 'range: a long message below the tip fails and is named' "${EXIT_VIOLATIONS}" "${long_commit} ${TOO_LONG}"

  run_checker "${repo}" --range topic topic
  expect 'range: an empty range exits 2' "${EXIT_CANNOT_RUN}" 'no commit in topic..topic'

  run_checker "${repo}" --range no-such-ref topic
  expect 'range: an unknown base exits 2' "${EXIT_CANNOT_RUN}" 'cannot list no-such-ref..topic'

  run_checker "${tmp_root}" --range main topic
  expect 'range: outside a repository exits 2' "${EXIT_CANNOT_RUN}" 'not in a git repository'

  fixture_git "${tmp_root}" clone --quiet --depth=1 --branch=topic -- "file://${repo}" "${tmp_root}/shallow"
  run_checker "${tmp_root}/shallow" --range HEAD~1 HEAD
  expect 'range: a shallow repository exits 2' "${EXIT_CANNOT_RUN}" 'the repository is shallow'
}

# @description Cases for bad arguments.
# @noargs
function usage_cases() {
  run_checker "${tmp_root}"
  expect 'usage: no arguments exits 2' "${EXIT_CANNOT_RUN}" 'usage: '
  run_checker "${tmp_root}" --file
  expect 'usage: --file without a path exits 2' "${EXIT_CANNOT_RUN}" 'usage: '
  run_checker "${tmp_root}" --range main
  expect 'usage: --range without a head exits 2' "${EXIT_CANNOT_RUN}" 'usage: '
}

# @description Commit through the repository's real hook config and require
# that only the length check runs at the commit-msg stage and that it blocks a
# long message.
# @noargs
function hook_cases() {
  local -r file="${tmp_root}/message"
  local -r repo="${tmp_root}/hooked"
  if ! command -v 'pre-commit' > /dev/null 2>&1; then
    log_err 'pre-commit not found'
    exit "${EXIT_CANNOT_RUN}"
  fi
  fixture_git "${tmp_root}" init --quiet -- "${repo}"
  mkdir -- "${repo}/.dev"
  cp -- "${REPO_ROOT}/.pre-commit-config.yaml" "${repo}/"
  cp -- "${CHECKER}" "${repo}/.dev/"
  fixture_git "${repo}" add -- .pre-commit-config.yaml .dev

  make_message 3 > "${file}"
  status=0
  out="$(cd -- "${repo}" && pre-commit run --color=never --hook-stage commit-msg --commit-msg-filename "${file}" 2>&1)" \
    || status=$?
  # pre-commit prints one line per hook, so a second line is a second hook.
  if [[ "${out}" == *$'\n'* ]]; then
    status="${EXIT_VIOLATIONS}"
  fi
  expect 'hook: only the length check runs at commit-msg, and passes' "${EXIT_OK}" 'Passed'

  make_message "$((LIMIT + 1))" > "${file}"
  status=0
  out="$(cd -- "${repo}" && pre-commit run --color=never --hook-stage commit-msg --commit-msg-filename "${file}" 2>&1)" \
    || status=$?
  expect 'hook: a long message is blocked' "${EXIT_VIOLATIONS}" "${TOO_LONG}"
}

# @description Run every case, print a summary, and exit non-zero on any failure.
# @noargs
function main() {
  trap cleanup EXIT
  if ! tmp_root="$(mktemp --directory)"; then
    log_err 'cannot create a temp directory'
    exit "${EXIT_CANNOT_RUN}"
  fi
  # A git hook exports these; inherited, they would aim the fixtures' git
  # commands at the real repository.
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR GIT_PREFIX

  file_cases
  range_cases
  usage_cases
  hook_cases

  printf '\n%s passed, %s failed\n' "${passed}" "${failed}"
  if ((failed != 0)); then
    exit 1
  fi
}

main "$@"
