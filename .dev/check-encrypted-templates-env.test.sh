#!/usr/bin/env bash

# @description Test suite for .dev/check-encrypted-templates-env.sh. Builds a
# throwaway age identity and chezmoi config under a scratch XDG_CONFIG_HOME, so
# the checker's `chezmoi decrypt` uses that identity and never the real one, and
# encrypts fixture templates with it.
# @noargs
# @stdout one `ok` / `FAIL` line per case, then a summary
# @exitcode 0 every case passed
# @exitcode 1 one or more cases failed

set -Eeuo pipefail
IFS=$'\n\t'
trap 'echo "error: line ${LINENO} (exit $?): ${BASH_COMMAND}" >&2' ERR

SCRIPT_DIR="$(cd -- "${BASH_SOURCE[0]%/*}" && pwd)"
readonly SCRIPT_DIR
readonly CHECKER="${SCRIPT_DIR}/check-encrypted-templates-env.sh"
# Stands in for private plaintext on the offending line; must never reach the
# output.
readonly PLAINTEXT_MARKER='PLAINTEXT_MUST_NOT_LEAK'

TMP_ROOT=''
declare -i PASSED=0
declare -i FAILED=0
OUT=''
STATUS=0
# Directory run_checker puts first on the checker's PATH; empty for none.
EXTRA_PATH=''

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

# @description Encrypt stdin to a fixture file with the scratch identity.
# @arg $1 name fixture file name, relative to the fixture dir
function make_fixture() {
  local -r name="$1"
  env "XDG_CONFIG_HOME=${TMP_ROOT}/xdg" chezmoi encrypt > "${TMP_ROOT}/fx/${name}"
}

# @description Run the checker with the scratch config and EXTRA_PATH, if set,
# first on PATH, capturing combined output and exit status into OUT and STATUS.
# @arg $1 ci value for CI; '-' leaves it unset
# @arg $@ arguments for the checker
function run_checker() {
  local -r ci="$1"
  shift
  local -a env_args=("XDG_CONFIG_HOME=${TMP_ROOT}/xdg")
  if [[ "${ci}" != '-' ]]; then
    env_args+=("CI=${ci}")
  fi
  if [[ -n "${EXTRA_PATH}" ]]; then
    env_args+=("PATH=${EXTRA_PATH}:${PATH}")
  fi
  STATUS=0
  (cd -- "${TMP_ROOT}/fx" && env --unset=CI "${env_args[@]}" "${CHECKER}" "$@") \
    > "${TMP_ROOT}/out" 2>&1 || STATUS=$?
  OUT="$(< "${TMP_ROOT}/out")"
}

# @description Assert the last run's status and that its output contains a
# string and never the plaintext marker.
# @arg $1 name case name
# @arg $2 want expected exit status
# @arg $3 needle text the output must contain ('' for no check)
function expect() {
  local -r name="$1"
  local -r want="$2"
  local -r needle="$3"
  if ((STATUS == want)) && [[ "${OUT}" == *"${needle}"* ]] && [[ "${OUT}" != *"${PLAINTEXT_MARKER}"* ]]; then
    report "${name}" 0 ''
  else
    report "${name}" 1 "status=${STATUS} want=${want} out=${OUT}"
  fi
}

function main() {
  TMP_ROOT="$(mktemp --directory)"
  trap cleanup EXIT
  mkdir --parents -- "${TMP_ROOT}/xdg/chezmoi" "${TMP_ROOT}/fx"
  chezmoi age-keygen --output "${TMP_ROOT}/key.txt" 2> /dev/null
  local recipient
  recipient="$(chezmoi age-keygen --convert "${TMP_ROOT}/key.txt")"
  printf 'encryption = "age"\n[age]\n  identity = "%s"\n  recipient = "%s"\n' \
    "${TMP_ROOT}/key.txt" "${recipient}" > "${TMP_ROOT}/xdg/chezmoi/chezmoi.toml"

  printf 'signingKey = {{ .chezmoi.homeDir }}/{{ .paths.key }}\n' | make_fixture 'encrypted_clean.tmpl'
  printf 'value = %s\nkey = {{ env "SOME_VAR" }}\n' "${PLAINTEXT_MARKER}" | make_fixture 'encrypted_bare.tmpl'
  printf 'key = %s{{ (env "SOME_VAR") | trim }}\n' "${PLAINTEXT_MARKER}" | make_fixture 'encrypted_nested.tmpl.age'
  printf 'a = 1\nkey = {{ env "SOME_VAR" }}' | make_fixture 'encrypted_unterminated.tmpl'
  printf 'not ciphertext\n' > "${TMP_ROOT}/fx/encrypted_garbage.tmpl"

  run_checker '-' encrypted_clean.tmpl
  expect 'clean encrypted template passes' 0 ''

  run_checker '-' encrypted_bare.tmpl
  expect 'bare env call fails and names file:line' 1 'encrypted_bare.tmpl:2'

  run_checker '-' encrypted_nested.tmpl.age
  expect 'nested env call fails' 1 'encrypted_nested.tmpl.age:1'

  run_checker '-' encrypted_unterminated.tmpl
  expect 'env call on an unterminated last line fails' 1 'encrypted_unterminated.tmpl:2'

  run_checker '-' encrypted_clean.tmpl encrypted_bare.tmpl
  expect 'one bad file among good ones fails' 1 'encrypted_bare.tmpl:2'

  run_checker '-' encrypted_garbage.tmpl
  expect 'undecryptable file exits 2' 2 'encrypted_garbage.tmpl'

  run_checker '-'
  expect 'no files exits 2' 2 ''

  # A grep that cannot search (exit 2), such as one built without PCRE, must
  # not read as "no match".
  mkdir --parents -- "${TMP_ROOT}/grep-error-bin"
  printf '#!/usr/bin/env bash\nexit 2\n' > "${TMP_ROOT}/grep-error-bin/grep"
  chmod +x -- "${TMP_ROOT}/grep-error-bin/grep"
  EXTRA_PATH="${TMP_ROOT}/grep-error-bin"
  run_checker '-' encrypted_bare.tmpl
  EXTRA_PATH=''
  expect 'grep error exits 2' 2 'encrypted_bare.tmpl'

  run_checker 'true' encrypted_bare.tmpl
  expect 'CI skips with a visible message' 0 'skipped'

  printf '%d passed, %d failed\n' "${PASSED}" "${FAILED}"
  if ((FAILED != 0)); then
    exit 1
  fi
}

main "$@"
