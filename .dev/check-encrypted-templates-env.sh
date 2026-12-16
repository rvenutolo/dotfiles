#!/usr/bin/env bash

# @description Fail on `env "..."` inside age-encrypted chezmoi templates. The
# no-env-template-func pygrep hook reads files as text, so a call sitting inside
# ciphertext never reaches it; this decrypts each file with `chezmoi decrypt`
# and applies the same pattern. Reports file:line only, never the line itself,
# because the plaintext may hold secrets.
#
# CI has no age identity, so under CI=true it prints a skip line and exits 0.
# Run the hook with `verbose: true` so that line shows in the CI log.
# @arg $@ encrypted template files to check
# @stdout `skipped: ...` under CI
# @stderr one `<file>:<line>: env "..." in an encrypted template` per violation
# @exitcode 0 no violations, or skipped under CI
# @exitcode 1 one or more violations
# @exitcode 2 no files given, a file could not be decrypted, or grep failed

set -Eeuo pipefail
IFS=$'\n\t'
trap 'echo "error: line ${LINENO} (exit $?): ${BASH_COMMAND}" >&2' ERR

# Same pattern as the no-env-template-func hook in .pre-commit-config.yaml.
readonly ENV_PATTERN='\benv\s+"'
# grep's exit status when nothing matched, as distinct from an error.
readonly GREP_NO_MATCH=1

# Temp directory for the line numbers of each file's matches; removed on exit.
tmp_dir=''

# @description Remove the temp directory, if one was made.
# @noargs
function remove_tmp_dir() {
  if [[ -n "${tmp_dir}" ]]; then
    rm --recursive --force -- "${tmp_dir}"
  fi
}

function main() {
  if [[ "${CI:-}" == 'true' ]]; then
    printf 'skipped: CI has no age identity to decrypt encrypted templates\n'
    exit 0
  fi
  if (($# == 0)); then
    printf 'error: no files given\n' >&2
    exit 2
  fi
  trap remove_tmp_dir EXIT
  tmp_dir="$(mktemp --directory)"
  readonly tmp_dir
  local -r line_numbers_file="${tmp_dir}/line-numbers"
  local -i failures=0
  local -a line_numbers
  local -a pipe_status
  local file plaintext line_no
  for file in "$@"; do
    if ! plaintext="$(chezmoi decrypt < "${file}" 2> /dev/null)"; then
      printf 'error: cannot decrypt %s\n' "${file}" >&2
      exit 2
    fi
    # cut keeps only the line numbers, so no plaintext reaches the temp file.
    pipe_status=(0 0)
    grep --line-number --perl-regexp "${ENV_PATTERN}" <<< "${plaintext}" \
      | cut --delimiter=: --fields=1 > "${line_numbers_file}" || pipe_status=("${PIPESTATUS[@]}")
    if ((pipe_status[0] != 0 && pipe_status[0] != GREP_NO_MATCH || pipe_status[1] != 0)); then
      printf 'error: cannot search %s\n' "${file}" >&2
      exit 2
    fi
    mapfile -t line_numbers < "${line_numbers_file}"
    for line_no in "${line_numbers[@]}"; do
      printf '%s:%s: env "..." in an encrypted template; read the value from chezmoidata\n' \
        "${file}" "${line_no}" >&2
      failures+=1
    done
  done
  if ((failures != 0)); then
    exit 1
  fi
}

main "$@"
