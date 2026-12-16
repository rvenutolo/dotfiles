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
# @noargs
# @stderr one `no digest in url after: <comment>` line per violation
# @exitcode 0 every renovate-tagged entry has a pinned digest
# @exitcode 1 one or more renovate-tagged entries lack a digest
# @exitcode 2 the externals file could not be read or holds no
#   renovate-tagged entry

set -Eeuo pipefail
IFS=$'\n\t'
trap 'echo "error: line ${LINENO} (exit $?): ${BASH_COMMAND}" >&2' ERR

SCRIPT_PATH="$(realpath -- "${BASH_SOURCE[0]}")"
readonly SCRIPT_PATH
SCRIPT_DIR="$(dirname -- "${SCRIPT_PATH}")"
readonly SCRIPT_DIR
REPO_ROOT="$(dirname -- "${SCRIPT_DIR}")"
readonly REPO_ROOT
readonly EXTERNALS_FILE="${REPO_ROOT}/.chezmoiexternal.toml.tmpl"
readonly EXIT_CANNOT_RUN=2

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

# @description Print an error message to stderr and exit non-zero.
# @arg $@ message to print
function die() {
  printf 'error: %s\n' "$*" >&2
  exit 1
}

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
      if [[ "${line}" =~ [0-9a-f]{40} ]]; then
        block_has_digest='true'
      fi
    fi
  done < "${EXTERNALS_FILE}"
  # A file with no tagged entry has nothing to check, so the gate cannot pass.
  if [[ -z "${block_comment}" ]]; then
    log_err "no renovate-tagged entry in ${EXTERNALS_FILE}"
    exit "${EXIT_CANNOT_RUN}"
  fi
  if [[ -n "${block_comment}" && "${block_has_digest}" == 'false' ]]; then
    printf 'no digest in url after: %s\n' "${block_comment}" >&2
    failures+=1
  fi
  ((failures == 0)) || die "${failures} renovate-tagged entries lack a pinned digest"
}

main "$@"
