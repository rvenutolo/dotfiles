#!/usr/bin/env bash

# @description Lint: no commit message may be longer than MAX_LINES lines. A
# message that long is a drafting accident, such as `git log --format=%B <sha>`
# without `--max-count=1`, which copies the whole history into one message.
#
# Two forms:
#   --file <path>          one message file, as git passes it to a commit-msg
#                          hook; editor comments and the diff that
#                          `git commit --verbose` appends are not counted
#   --range <base> <head>  every commit reachable from head and not from base,
#                          in the repository of the current directory
#
# Runs from the check-commit-message-length commit-msg hook, and on pull
# requests in the CI lint job, which also covers clones without that hook. The
# merge commit GitHub writes when a pull request merges is never in the range:
# its body is the PR description, which holds release notes on Renovate PRs.
# @arg $1 mode --file or --range
# @arg $@ operands the message file, or the base and head revisions
# @stdout one line with the number of commits checked, for --range
# @stderr one `FAIL:` line per long message, or one error line
# @exitcode 0 every message is within the limit
# @exitcode 1 one or more messages are too long
# @exitcode 2 bad arguments, unreadable input, a failed git command, a shallow
#   repository, or a range with no commit

if ((BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4))); then
  printf '%s\n' 'bash 4.4+ required' >&2
  exit 2
fi
set -Eeuo pipefail
shopt -s inherit_errexit
IFS=$'\n\t'
trap 'printf "error: line %s (exit %s): %s\n" "${LINENO}" "$?" "${BASH_COMMAND}" >&2' ERR

readonly MAX_LINES=200
readonly EXIT_VIOLATIONS=1
readonly EXIT_CANNOT_RUN=2
readonly USAGE='usage: check-commit-message-length.sh --file <path> | --range <base> <head>'
# The line git writes above the diff it appends for `git commit --verbose`,
# after the comment prefix.
readonly SCISSORS='------------------------ >8 ------------------------'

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

# @description Log an error and exit with EXIT_CANNOT_RUN.
# @arg $1 message
# @stderr one error line
# @exitcode 2 always
function die() {
  local -r message="$1"
  log_err "${message}"
  exit "${EXIT_CANNOT_RUN}"
}

# @description Print the number of lines of a message file that git would
# record, dropping the --verbose diff and comment lines.
# @arg $1 file message file
# @stdout the line count
# @exitcode non-zero when the file cannot be read or git fails
function count_file_lines() {
  local -r file="$1"
  sed "/^[^ ]* ${SCISSORS}\$/,\$d" -- "${file}" | git stripspace --strip-comments | wc --lines
}

# @description Print the number of lines in one commit's message.
# @arg $1 commit
# @stdout the line count
# @exitcode non-zero when git fails
function count_commit_lines() {
  local -r commit="$1"
  git log --max-count=1 --format=%B "${commit}" -- | git stripspace | wc --lines
}

# @description Check one message file.
# @arg $1 file message file
# @stderr a FAIL line when the message is too long
# @exitcode 0 within the limit
# @exitcode 1 too long
# @exitcode 2 the file could not be read
function check_file() {
  local -r file="$1"
  local count
  if [[ ! -f "${file}" || ! -r "${file}" ]]; then
    die "cannot read ${file}"
  fi
  count="$(count_file_lines "${file}")" || die "cannot count the lines of ${file}"
  readonly count
  if ((count > MAX_LINES)); then
    printf 'FAIL: the commit message has %s lines; the limit is %s\n' "${count}" "${MAX_LINES}" >&2
    exit "${EXIT_VIOLATIONS}"
  fi
}

# @description Check every commit in base..head.
# @arg $1 base revision
# @arg $2 head revision
# @stdout one line with the number of commits checked
# @stderr a FAIL line per message that is too long
# @exitcode 0 every message is within the limit
# @exitcode 1 one or more messages are too long
# @exitcode 2 git failed, the repository is shallow, or the range is empty
function check_range() {
  local -r base="$1"
  local -r head="$2"
  local shallow commits commit count
  local -i checked=0
  local -i failures=0
  shallow="$(git rev-parse --is-shallow-repository)" || die 'not in a git repository'
  readonly shallow
  # A shallow clone can hide commits of the range.
  if [[ "${shallow}" != 'false' ]]; then
    die 'the repository is shallow; fetch its full history'
  fi
  commits="$(git rev-list "${base}..${head}" --)" || die "cannot list ${base}..${head}"
  readonly commits
  if [[ -z "${commits}" ]]; then
    die "no commit in ${base}..${head}"
  fi
  while IFS= read -r commit; do
    count="$(count_commit_lines "${commit}")" || die "cannot read the message of ${commit}"
    checked+=1
    if ((count > MAX_LINES)); then
      printf 'FAIL: the message of %s has %s lines; the limit is %s\n' "${commit}" "${count}" "${MAX_LINES}" >&2
      failures+=1
    fi
  done <<< "${commits}"
  if ((failures != 0)); then
    log_err "${failures} of ${checked} commit messages are too long"
    exit "${EXIT_VIOLATIONS}"
  fi
  printf 'commit-message-length: %s commit(s) checked\n' "${checked}"
}

# @description Dispatch on the mode.
# @arg $@ args see the file header
# @exitcode see the file header
function main() {
  local -r mode="${1:-}"
  if [[ "${mode}" == '--file' ]] && (($# == 2)); then
    check_file "$2"
  elif [[ "${mode}" == '--range' ]] && (($# == 3)); then
    check_range "$2" "$3"
  else
    die "${USAGE}"
  fi
}

main "$@"
