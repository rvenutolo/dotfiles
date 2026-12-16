#!/usr/bin/env bash

# @description Verify every "# renovate:" tagged entry in
# .chezmoiexternal.toml.tmpl is followed by a `url = ` line containing a
# pinned 40-hex-char SHA before the next "# renovate:" comment or EOF.
# Reads the externals file of the repo it lives in, found from its own path,
# so it runs the same from any directory.
#
# Renovate's custom regex manager compiles matchStrings with RE2, which has
# no negative lookahead, so the bridge between the "# renovate:" comment and
# its `url = ` line cannot be anchored to stop at the next comment. Without
# that anchor, a renovate-tagged entry whose own block has no digest lets the
# bridge cross into the *next* block and silently bind that entry's SHA to
# the wrong package (see renovate.json5). This script is the
# enforcement fallback: it fails the commit before that mismatch can land.
# Runs from the check-renovate-digests pre-commit hook, and so in CI.
# @noargs
# @stderr one `no digest in url after: <comment>` line per violation
# @exitcode 0 every renovate-tagged entry has a pinned digest
# @exitcode 1 one or more renovate-tagged entries lack a digest
# @exitcode 2 the externals file could not be read or holds no
#   renovate-tagged entry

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
readonly EXTERNALS_FILE="${REPO_ROOT}/.chezmoiexternal.toml.tmpl"
readonly EXIT_VIOLATIONS=1
readonly EXIT_CANNOT_RUN=2
# Bracket-class members spelled out: a range such as `0-9` or `a-f` in a regex
# can match non-ASCII characters under some UTF-8 locales.
readonly DIGITS='0123456789'
readonly HEX="${DIGITS}abcdef"
readonly DIGEST_PATTERN="[${HEX}]{40}"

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

# @description Check every renovate-tagged entry for a pinned digest and exit
# with the outcome.
# @noargs
# @stderr one `no digest in url after: <comment>` line per violation, then a
#   count, or one error line
# @exitcode 0 every renovate-tagged entry has a pinned digest
# @exitcode 1 one or more renovate-tagged entries lack a digest
# @exitcode 2 the externals file could not be read or holds no
#   renovate-tagged entry
function main() {
  local -i failures=0
  local block_comment=''
  local block_has_digest='false'
  local block_url_seen='false'
  local line
  if [[ ! -f "${EXTERNALS_FILE}" || ! -r "${EXTERNALS_FILE}" ]]; then
    log_err "cannot read ${EXTERNALS_FILE}"
    exit "${EXIT_CANNOT_RUN}"
  fi
  # The `|| [[ -n ... ]]` keeps a last line that has no trailing newline.
  while IFS= read -r line || [[ -n "${line}" ]]; do
    if [[ "${line}" == '# renovate:'* ]]; then
      if [[ -n "${block_comment}" && "${block_has_digest}" == 'false' ]]; then
        printf 'no digest in url after: %s\n' "${block_comment}" >&2
        failures+=1
      fi
      block_comment="${line}"
      block_has_digest='false'
      block_url_seen='false'
    elif [[ -n "${block_comment}" && "${block_url_seen}" == 'false' && "${line}" =~ ^url\ =\  ]]; then
      # Only the first `url = ` line after a tag belongs to that tagged
      # entry; each externals entry has exactly one url line, so a later one
      # before the next tag belongs to an untagged entry and must not count.
      block_url_seen='true'
      if [[ "${line}" =~ ${DIGEST_PATTERN} ]]; then
        block_has_digest='true'
      fi
    fi
  done < "${EXTERNALS_FILE}"
  # A file with no tagged entry has nothing to check, so the gate cannot pass.
  if [[ -z "${block_comment}" ]]; then
    log_err "no renovate-tagged entry in ${EXTERNALS_FILE}"
    exit "${EXIT_CANNOT_RUN}"
  fi
  if [[ "${block_has_digest}" == 'false' ]]; then
    printf 'no digest in url after: %s\n' "${block_comment}" >&2
    failures+=1
  fi
  if ((failures != 0)); then
    log_err "${failures} renovate-tagged entries lack a pinned digest"
    exit "${EXIT_VIOLATIONS}"
  fi
}

main "$@"
