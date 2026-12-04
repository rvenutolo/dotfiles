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
# @exitcode 2 no files given, or a file could not be decrypted

set -Eeuo pipefail
IFS=$'\n\t'
trap 'echo "error: line ${LINENO} (exit $?): ${BASH_COMMAND}" >&2' ERR

# Same pattern as the no-env-template-func hook in .pre-commit-config.yaml.
readonly ENV_PATTERN='\benv\s+"'

function main() {
  if [[ "${CI:-}" == 'true' ]]; then
    printf 'skipped: CI has no age identity to decrypt encrypted templates\n'
    exit 0
  fi
  if (($# == 0)); then
    printf 'error: no files given\n' >&2
    exit 2
  fi
  local -i failures=0
  local file plaintext line_no
  for file in "$@"; do
    if ! plaintext="$(chezmoi decrypt < "${file}" 2> /dev/null)"; then
      printf 'error: cannot decrypt %s\n' "${file}" >&2
      exit 2
    fi
    while IFS= read -r line_no; do
      printf '%s:%s: env "..." in an encrypted template; read the value from chezmoidata\n' \
        "${file}" "${line_no}" >&2
      failures+=1
    done < <(grep --line-number --perl-regexp "${ENV_PATTERN}" <<< "${plaintext}" | cut --delimiter=: --fields=1 || true)
  done
  if ((failures != 0)); then
    exit 1
  fi
}

main "$@"
