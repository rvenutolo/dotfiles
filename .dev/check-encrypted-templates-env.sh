#!/usr/bin/env bash

# @description Fail on `env "..."` inside age-encrypted chezmoi templates. The
# no-env-template-func pygrep hook reads files as text, so a call sitting inside
# ciphertext never reaches it; this decrypts each file with `chezmoi decrypt`
# and applies the same pattern. Reports file:line only, never the line itself,
# because the plaintext may hold secrets.
#
# Runs from the no-env-in-encrypted-templates pre-commit hook, which passes the
# encrypted templates. CI has no age identity, so under CI=true it prints a
# skip line and exits 0. Run the hook with `verbose: true` so that line shows
# in the CI log.
# @arg $@ encrypted template files to check
# @stdout `skipped: ...` under CI
# @stderr one `<file>:<line>: env "..." in an encrypted template` per violation
# @exitcode 0 no violations, or skipped under CI
# @exitcode 1 one or more violations
# @exitcode 2 no files given, a file could not be decrypted, or grep failed

if ((BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4))); then
  printf '%s\n' 'bash 4.4+ required' >&2
  exit 2
fi
set -Eeuo pipefail
shopt -s inherit_errexit
IFS=$'\n\t'
trap 'printf "error: line %s (exit %s): %s\n" "${LINENO}" "$?" "${BASH_COMMAND}" >&2' ERR

# Same pattern as the no-env-template-func hook in .pre-commit-config.yaml.
readonly ENV_PATTERN='\benv\s+"'
readonly EXIT_VIOLATIONS=1
readonly EXIT_CANNOT_RUN=2
# grep's exit status when nothing matched, as distinct from an error.
readonly GREP_NO_MATCH=1
readonly LINE_NUMBERS_NAME='line-numbers'

# Temp directory for the line numbers of each file's matches; removed on exit.
tmp_dir=''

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

# @description Remove the temp directory, if one was made.
# @noargs
function remove_tmp_dir() {
  if [[ -n "${tmp_dir}" ]]; then
    rm --recursive --force -- "${tmp_dir}"
  fi
}

# @description Decrypt each file and report every line that calls `env`.
# @arg $@ encrypted template files to check
# @stdout `skipped: ...` under CI
# @stderr one line per violation, or one error line
# @exitcode 0 no violations, or skipped under CI
# @exitcode 1 one or more violations
# @exitcode 2 no files given, a file could not be decrypted, or grep failed
function main() {
  if [[ "${CI:-}" == 'true' ]]; then
    printf 'skipped: CI has no age identity to decrypt encrypted templates\n'
    exit 0
  fi
  if (($# == 0)); then
    log_err 'no files given'
    exit "${EXIT_CANNOT_RUN}"
  fi
  trap remove_tmp_dir EXIT
  tmp_dir="$(mktemp --directory)"
  readonly tmp_dir
  local -r line_numbers_file="${tmp_dir}/${LINE_NUMBERS_NAME}"
  local -i failures=0
  local -a line_numbers
  local -a pipe_status
  local file plaintext line_no
  for file in "$@"; do
    if ! plaintext="$(chezmoi decrypt < "${file}" 2> /dev/null)"; then
      log_err "cannot decrypt ${file}"
      exit "${EXIT_CANNOT_RUN}"
    fi
    # cut keeps only the line numbers, so no plaintext reaches the temp file.
    pipe_status=(0 0)
    grep --line-number --perl-regexp "${ENV_PATTERN}" <<< "${plaintext}" \
      | cut --delimiter=: --fields=1 > "${line_numbers_file}" || pipe_status=("${PIPESTATUS[@]}")
    if ((pipe_status[0] != 0 && pipe_status[0] != GREP_NO_MATCH || pipe_status[1] != 0)); then
      log_err "cannot search ${file}"
      exit "${EXIT_CANNOT_RUN}"
    fi
    mapfile -t line_numbers < "${line_numbers_file}"
    for line_no in "${line_numbers[@]}"; do
      printf '%s:%s: env "..." in an encrypted template; read the value from chezmoidata\n' \
        "${file}" "${line_no}" >&2
      failures+=1
    done
  done
  if ((failures != 0)); then
    exit "${EXIT_VIOLATIONS}"
  fi
}

main "$@"
