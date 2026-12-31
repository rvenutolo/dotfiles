#!/usr/bin/env bash

# Logging for the scripts in this directory. Sourced, never run; the shebang
# is what lint-bash.sh finds shell files by. A script that sources it runs only
# with this file beside it, so a suite that copies a checker elsewhere copies
# this too.

# @description Write one timestamped, levelled line to stderr. Called through
# the log:: functions.
# @arg $1 level
# @arg $2 message
# @stderr the line
function log_line() {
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
function log::info() {
  local -r message="$1"
  log_line 'INFO' "${message}"
}

# @description Log at WARN level.
# @arg $1 message
# @stderr the line
function log::warn() {
  local -r message="$1"
  log_line 'WARN' "${message}"
}

# @description Log at ERROR level.
# @arg $1 message
# @stderr the line
function log::err() {
  local -r message="$1"
  log_line 'ERROR' "${message}"
}
