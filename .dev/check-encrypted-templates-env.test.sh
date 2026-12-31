#!/usr/bin/env bash

# @description Test suite for .dev/check-encrypted-templates-env.sh. Builds a
# throwaway age identity and chezmoi config under a scratch XDG_CONFIG_HOME, so
# the checker's `chezmoi decrypt` uses that identity and never the real one, and
# encrypts fixture templates with it.
# Runs from the encrypted-templates-env-test pre-commit hook and by hand.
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
readonly CHECKER="${SCRIPT_DIR}/check-encrypted-templates-env.sh"
# Stands in for private plaintext on the offending line; must never reach the
# output.
readonly PLAINTEXT_MARKER='PLAINTEXT_MUST_NOT_LEAK'
# The checker's exit codes.
readonly EXIT_OK=0
readonly EXIT_VIOLATIONS=1
readonly EXIT_CANNOT_RUN=2
# run_checker's value for leaving CI unset.
readonly CI_UNSET='-'
readonly FX_CLEAN='encrypted_clean.tmpl'
readonly FX_BARE='encrypted_bare.tmpl'
readonly FX_NESTED='encrypted_nested.tmpl.age'
readonly FX_UNTERMINATED='encrypted_unterminated.tmpl'
readonly FX_GARBAGE='encrypted_garbage.tmpl'

tmp_root=''
declare -i passed=0
declare -i failed=0
out=''
status=0
# Directory run_checker puts first on the checker's PATH; empty for none.
extra_path=''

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

# @description Record one case result and print its line.
# @arg $1 name case name
# @arg $2 verdict 0 for pass, anything else for fail
# @arg $3 detail context printed on failure
function report() {
  local -r name="$1"
  local -r verdict="$2"
  local -r detail="$3"
  if [[ "${verdict}" == '0' ]]; then
    passed+=1
    printf 'ok   %s\n' "${name}"
  else
    failed+=1
    printf 'FAIL %s\n' "${name}"
    printf '     %s\n' "${detail}"
  fi
}

# @description Encrypt stdin to a fixture file with the scratch identity.
# @arg $1 name fixture file name, relative to the fixture dir
function make_fixture() {
  local -r name="$1"
  env "XDG_CONFIG_HOME=${tmp_root}/xdg" chezmoi encrypt > "${tmp_root}/fx/${name}"
}

# @description Run the checker with the scratch config and extra_path, if set,
# first on PATH, capturing combined output and exit status into out and status.
# @arg $1 ci value for CI; CI_UNSET leaves it unset
# @arg $@ arguments for the checker
function run_checker() {
  local -r ci="$1"
  shift
  local -a env_args=("XDG_CONFIG_HOME=${tmp_root}/xdg")
  if [[ "${ci}" != "${CI_UNSET}" ]]; then
    env_args+=("CI=${ci}")
  fi
  if [[ -n "${extra_path}" ]]; then
    env_args+=("PATH=${extra_path}:${PATH}")
  fi
  status=0
  (cd -- "${tmp_root}/fx" && env --unset=CI "${env_args[@]}" "${CHECKER}" "$@") \
    > "${tmp_root}/out" 2>&1 || status=$?
  out="$(< "${tmp_root}/out")"
}

# @description Count the error lines in checker output: ERR-trap lines and
# ERROR log lines.
# @arg $1 checker output
# @stdout the count
function count_error_lines() {
  local -r output="$1"
  local line
  local -i count=0
  while IFS= read -r line; do
    case "${line}" in
      'error: line '* | *'] ERROR '*)
        count+=1
        ;;
      *) ;;
    esac
  done <<< "${output}"
  printf '%d\n' "${count}"
}

# @description Assert the last run's status and that its output contains a
# string and never the plaintext marker. A run that could not check must print
# exactly one error line.
# @arg $1 name case name
# @arg $2 want expected exit status
# @arg $3 needle text the output must contain ('' for no check)
function expect() {
  local -r name="$1"
  local -r want="$2"
  local -r needle="$3"
  local -i error_lines=1
  if ((want == EXIT_CANNOT_RUN)); then
    error_lines="$(count_error_lines "${out}")"
  fi
  if ((status == want && error_lines == 1)) && [[ "${out}" == *"${needle}"* ]] \
    && [[ "${out}" != *"${PLAINTEXT_MARKER}"* ]]; then
    report "${name}" 0 ''
  else
    report "${name}" 1 "status=${status} want=${want} error_lines=${error_lines} out=${out}"
  fi
}

# @description Run every case, print a summary, and exit non-zero on any failure.
# @noargs
function main() {
  trap cleanup EXIT
  tmp_root="$(mktemp --directory)"
  mkdir --parents -- "${tmp_root}/xdg/chezmoi" "${tmp_root}/fx"
  chezmoi age-keygen --output "${tmp_root}/key.txt" 2> /dev/null
  local recipient
  recipient="$(sed --quiet 's/^# public key: //p' "${tmp_root}/key.txt")"
  readonly recipient
  if [[ -z "${recipient}" ]]; then
    log_err 'chezmoi age-keygen wrote no public key line'
    exit 1
  fi
  printf 'encryption = "age"\n[age]\n  identity = "%s"\n  recipient = "%s"\n' \
    "${tmp_root}/key.txt" "${recipient}" > "${tmp_root}/xdg/chezmoi/chezmoi.toml"

  printf 'signingKey = {{ .chezmoi.homeDir }}/{{ .paths.key }}\n' | make_fixture "${FX_CLEAN}"
  printf 'value = %s\nkey = {{ env "SOME_VAR" }}\n' "${PLAINTEXT_MARKER}" | make_fixture "${FX_BARE}"
  printf 'key = %s{{ (env "SOME_VAR") | trim }}\n' "${PLAINTEXT_MARKER}" | make_fixture "${FX_NESTED}"
  printf 'a = 1\nkey = {{ env "SOME_VAR" }}' | make_fixture "${FX_UNTERMINATED}"
  printf 'not ciphertext\n' > "${tmp_root}/fx/${FX_GARBAGE}"

  run_checker "${CI_UNSET}" "${FX_CLEAN}"
  expect 'clean encrypted template passes' "${EXIT_OK}" ''

  run_checker "${CI_UNSET}" "${FX_BARE}"
  expect 'bare env call fails and names file:line' "${EXIT_VIOLATIONS}" "${FX_BARE}:2"

  run_checker "${CI_UNSET}" "${FX_NESTED}"
  expect 'nested env call fails' "${EXIT_VIOLATIONS}" "${FX_NESTED}:1"

  run_checker "${CI_UNSET}" "${FX_UNTERMINATED}"
  expect 'env call on an unterminated last line fails' "${EXIT_VIOLATIONS}" "${FX_UNTERMINATED}:2"

  run_checker "${CI_UNSET}" "${FX_CLEAN}" "${FX_BARE}"
  expect 'one bad file among good ones fails' "${EXIT_VIOLATIONS}" "${FX_BARE}:2"

  run_checker "${CI_UNSET}" "${FX_GARBAGE}"
  expect 'undecryptable file exits 2' "${EXIT_CANNOT_RUN}" "${FX_GARBAGE}"

  run_checker "${CI_UNSET}"
  expect 'no files exits 2' "${EXIT_CANNOT_RUN}" ''

  # A grep that cannot search (exit 2), such as one built without PCRE, must
  # not read as "no match".
  local -r grep_error_bin="${tmp_root}/grep-error-bin"
  mkdir --parents -- "${grep_error_bin}"
  printf '#!/usr/bin/env bash\nexit 2\n' > "${grep_error_bin}/grep"
  chmod +x -- "${grep_error_bin}/grep"
  extra_path="${grep_error_bin}"
  run_checker "${CI_UNSET}" "${FX_BARE}"
  extra_path=''
  expect 'grep error exits 2' "${EXIT_CANNOT_RUN}" "${FX_BARE}"

  run_checker 'true' "${FX_BARE}"
  expect 'CI skips with a visible message' "${EXIT_OK}" 'skipped'

  printf '%d passed, %d failed\n' "${passed}" "${failed}"
  if ((failed != 0)); then
    exit 1
  fi
}

main "$@"
