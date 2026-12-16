#!/usr/bin/env bash

# @description Test suite for .chezmoiscripts/run_once_before_01-get-keys.sh.tmpl.
# Renders the template with the key checksums overridden to match stub content,
# then runs it through its real entry point with HOME set to a scratch
# directory and stub `curl` and `age` first on PATH, so no key is downloaded or
# decrypted and the real keys directory is never touched. Cases that need a
# terminal on stdin run under `script`, which gives the script a pseudo-terminal.
# Runs from the get-keys-test pre-commit hook and by hand.
# @noargs
# @stdout one `ok` / `FAIL` line per case, then a summary
# @exitcode 0 every case passed
# @exitcode 1 one or more cases failed
# @exitcode 2 could not run: a required tool is missing, the template did not
# render as expected, or the temp directory could not be made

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
readonly TEMPLATE="${REPO_ROOT}/.chezmoiscripts/run_once_before_01-get-keys.sh.tmpl"
readonly EXIT_OK=0
readonly EXIT_FAILED=1
readonly EXIT_CANNOT_RUN=2
# The script's passphrase attempt limit.
readonly MAX_PASSPHRASE_TRIES=5
# A failure count no bounded loop reaches; an unbounded one stops there.
readonly AGE_FAILS_ALWAYS=20
readonly AGE_FAILS_TWICE=2
readonly AGE_FAILS_NEVER=0
readonly STUB_MODE='755'
# The keys directory and files under HOME, as .chezmoidata.yaml names them.
readonly KEYS_REL='.keys'
readonly AGE_KEY_NAME='age.key'
readonly SSH_KEY_NAMES=('id_ed25519' 'id_ed25519.pub')
readonly KEY_NAMES=("${AGE_KEY_NAME}" "${SSH_KEY_NAMES[@]}")
# Marks the rendered keys directory as HOME-relative, so a run under a scratch
# HOME can only write there.
# shellcheck disable=SC2016 # literal line expected in the rendered script
readonly KEYS_DIR_LINE='readonly KEYS_DIR="${HOME}/'
# Run with no terminal on stdin, or under a pseudo-terminal.
readonly STDIN_NONE='none'
readonly STDIN_TTY='tty'

tmp_root=''
rendered=''
declare -i passed=0
declare -i failed=0
status=0
err=''
declare -i decrypt_calls=0
declare -i identity_calls=0
declare -i curl_calls=0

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
# @arg $2 ok "true" when the case passed
# @arg $3 detail context printed on failure
function report() {
  local -r name="$1"
  local -r ok="$2"
  local -r detail="$3"
  if [[ "${ok}" == 'true' ]]; then
    passed+=1
    printf 'ok   %s\n' "${name}"
  else
    failed+=1
    printf 'FAIL %s\n' "${name}"
    printf '     %s\n' "${detail}"
  fi
}

# @description Print the content the stub curl serves for a key file.
# @arg $1 name key file name
# @stdout the content
function stub_content() {
  local -r name="$1"
  printf 'stub %s\n' "${name}"
}

# @description Print the SHA-256 the script computes for a key file's stub
# content, which it reads through a substitution and hashes with a newline.
# @arg $1 name key file name
# @stdout the hex digest
function stub_sha256() {
  local -r name="$1"
  local digest
  digest="$(stub_content "${name}" | sha256sum)"
  readonly digest
  printf '%s\n' "${digest%% *}"
}

# @description Render the template into rendered, with the checksums set to
# the stub contents' digests. Exits EXIT_CANNOT_RUN when the rendered keys
# directory is not under HOME, as a run could then reach the real keys, and
# when the template does not render.
# @noargs
# @set rendered Path of the rendered script.
function render() {
  local age_sum id_sum pub_sum
  age_sum="$(stub_sha256 "${AGE_KEY_NAME}")"
  readonly age_sum
  id_sum="$(stub_sha256 'id_ed25519')"
  readonly id_sum
  pub_sum="$(stub_sha256 'id_ed25519.pub')"
  readonly pub_sum
  local -r data="{\"checksums\":{\"crypt_age_key\":\"${age_sum}\",\"crypt_id_ed25519\":\"${id_sum}\",\
\"crypt_id_ed25519_pub\":\"${pub_sum}\"}}"
  rendered="${tmp_root}/get-keys.sh"
  if ! chezmoi execute-template --source "${REPO_ROOT}" --override-data "${data}" < "${TEMPLATE}" > "${rendered}"; then
    log_err "cannot render ${TEMPLATE}"
    exit "${EXIT_CANNOT_RUN}"
  fi
  if ! grep --quiet --fixed-strings -- "${KEYS_DIR_LINE}${KEYS_REL}\"" "${rendered}"; then
    log_err "rendered script keeps its keys outside HOME/${KEYS_REL}: ${rendered}"
    exit "${EXIT_CANNOT_RUN}"
  fi
}

# @description Make a case directory with a scratch HOME and stub curl and age.
# The curl stub appends its arguments to curl.calls and prints the contents of
# curl.body when that file exists, else stub content for the URL's file name.
# The age stub appends its arguments to age.calls and fails while the call count
# is at most the number in age.fails; a succeeding call writes its --output file.
# @arg $1 dir case directory
# @arg $2 fails how many age calls fail before one succeeds
function make_case() {
  local -r dir="$1"
  local -r fails="$2"
  mkdir --parents -- "${dir}/home" "${dir}/bin"
  printf '%s\n' "${fails}" > "${dir}/age.fails"
  cat > "${dir}/bin/curl" << 'STUB'
#!/usr/bin/env bash
state="${0%/*}/.."
printf '%s\n' "$*" >> "${state}/curl.calls"
if [[ -e "${state}/curl.body" ]]; then
  cat -- "${state}/curl.body"
  exit 0
fi
url="${!#}"
printf 'stub %s\n' "${url##*/}"
STUB
  cat > "${dir}/bin/age" << 'STUB'
#!/usr/bin/env bash
state="${0%/*}/.."
printf '%s\n' "$*" >> "${state}/age.calls"
read -r fails < "${state}/age.fails"
mapfile -t calls < "${state}/age.calls"
if ((${#calls[@]} <= fails)); then
  exit 1
fi
while (($# > 0)); do
  if [[ "$1" == '--output' ]]; then
    printf 'PAYLOAD_RAN\n' > "$2"
  fi
  shift
done
STUB
  chmod "${STUB_MODE}" -- "${dir}/bin/curl" "${dir}/bin/age"
}

# @description Run the rendered script in a case directory and record its exit
# status, stderr, how many age calls decrypted with a passphrase or with the
# identity file, and how many downloads curl made.
# @arg $1 dir case directory from make_case
# @arg $2 stdin STDIN_NONE for /dev/null on stdin, STDIN_TTY for a pseudo-terminal
# @set status, err, decrypt_calls, identity_calls, curl_calls
function run_case() {
  local -r dir="$1"
  local -r stdin="$2"
  local -ra cmd=(env "HOME=${dir}/home" "PATH=${dir}/bin:${PATH}" bash "${rendered}")
  status=0
  case "${stdin}" in
    "${STDIN_NONE}")
      "${cmd[@]}" < /dev/null > "${dir}/stdout" 2> "${dir}/stderr" || status=$?
      ;;
    "${STDIN_TTY}")
      local command_line
      command_line="$(printf '%q ' "${cmd[@]}")"
      readonly command_line
      SHELL="${BASH}" script --quiet --return \
        --command "${command_line} > $(printf '%q' "${dir}/stdout") 2> $(printf '%q' "${dir}/stderr")" \
        /dev/null < /dev/null > /dev/null || status=$?
      ;;
    *)
      log_err "run_case: unknown stdin mode: ${stdin}"
      exit "${EXIT_CANNOT_RUN}"
      ;;
  esac
  err="$(< "${dir}/stderr")"
  decrypt_calls=0
  identity_calls=0
  local -a calls=()
  if [[ -e "${dir}/age.calls" ]]; then
    mapfile -t calls < "${dir}/age.calls"
  fi
  local -a downloads=()
  if [[ -e "${dir}/curl.calls" ]]; then
    mapfile -t downloads < "${dir}/curl.calls"
  fi
  curl_calls="${#downloads[@]}"
  local call
  for call in "${calls[@]}"; do
    if [[ "${call}" == *'--identity'* ]]; then
      identity_calls+=1
    else
      decrypt_calls+=1
    fi
  done
}

# @description Run every case, print a summary, and exit non-zero on any failure.
# @noargs
function main() {
  local tool
  for tool in 'chezmoi' 'script' 'sha256sum'; do
    if ! command -v "${tool}" > /dev/null 2>&1; then
      log_err "${tool} not found"
      exit "${EXIT_CANNOT_RUN}"
    fi
  done
  trap cleanup EXIT
  if ! tmp_root="$(mktemp --directory)"; then
    log_err 'cannot create a temp directory'
    exit "${EXIT_CANNOT_RUN}"
  fi
  render
  local dir name ok

  dir="${tmp_root}/no-terminal"
  make_case "${dir}" "${AGE_FAILS_ALWAYS}"
  run_case "${dir}" "${STDIN_NONE}"
  ok='false'
  if ((status == EXIT_FAILED && decrypt_calls == 0)) && [[ "${err}" == *'needs a terminal'* ]] \
    && [[ ! -e "${dir}/home/${KEYS_REL}/${AGE_KEY_NAME}" ]]; then
    ok='true'
  fi
  report 'no terminal on stdin fails before any passphrase prompt' "${ok}" \
    "status=${status} decrypt_calls=${decrypt_calls} err=${err}"

  dir="${tmp_root}/always-fails"
  make_case "${dir}" "${AGE_FAILS_ALWAYS}"
  run_case "${dir}" "${STDIN_TTY}"
  ok='false'
  if ((status == EXIT_FAILED && decrypt_calls == MAX_PASSPHRASE_TRIES && identity_calls == 0)) \
    && [[ "${err}" == *"failed after ${MAX_PASSPHRASE_TRIES} tries"* ]] \
    && [[ ! -e "${dir}/home/${KEYS_REL}/${AGE_KEY_NAME}" ]]; then
    ok='true'
  fi
  report "failing passphrase stops after ${MAX_PASSPHRASE_TRIES} tries" "${ok}" \
    "status=${status} decrypt_calls=${decrypt_calls} identity_calls=${identity_calls} err=${err}"

  dir="${tmp_root}/third-try"
  make_case "${dir}" "${AGE_FAILS_TWICE}"
  run_case "${dir}" "${STDIN_TTY}"
  ok='true'
  if ((status != EXIT_OK || decrypt_calls != AGE_FAILS_TWICE + 1 || identity_calls != ${#SSH_KEY_NAMES[@]})); then
    ok='false'
  fi
  for name in "${KEY_NAMES[@]}"; do
    if [[ ! -e "${dir}/home/${KEYS_REL}/${name}" ]]; then
      ok='false'
    fi
  done
  report 'passphrase right on the third try decrypts every key' "${ok}" \
    "status=${status} decrypt_calls=${decrypt_calls} identity_calls=${identity_calls} err=${err}"

  dir="${tmp_root}/keys-present"
  make_case "${dir}" "${AGE_FAILS_ALWAYS}"
  mkdir --parents -- "${dir}/home/${KEYS_REL}"
  for name in "${KEY_NAMES[@]}"; do
    printf 'PAYLOAD_RAN\n' > "${dir}/home/${KEYS_REL}/${name}"
  done
  run_case "${dir}" "${STDIN_NONE}"
  ok='false'
  if ((status == EXIT_OK && curl_calls == 0 && decrypt_calls == 0 && identity_calls == 0)); then
    ok='true'
  fi
  report 'keys already present need no terminal, download, or decrypt' "${ok}" \
    "status=${status} curl_calls=${curl_calls} decrypt_calls=${decrypt_calls} err=${err}"

  dir="${tmp_root}/checksum-mismatch"
  make_case "${dir}" "${AGE_FAILS_NEVER}"
  printf 'tampered\n' > "${dir}/curl.body"
  run_case "${dir}" "${STDIN_TTY}"
  ok='false'
  if ((status == EXIT_FAILED && decrypt_calls == 0 && identity_calls == 0)) \
    && [[ "${err}" == *"checksum mismatch for ${AGE_KEY_NAME}"* ]]; then
    ok='true'
  fi
  report 'checksum mismatch fails before decrypting' "${ok}" \
    "status=${status} decrypt_calls=${decrypt_calls} err=${err}"

  dir="${tmp_root}/empty-download"
  make_case "${dir}" "${AGE_FAILS_NEVER}"
  : > "${dir}/curl.body"
  run_case "${dir}" "${STDIN_TTY}"
  ok='false'
  if ((status == EXIT_FAILED && decrypt_calls == 0 && identity_calls == 0)) \
    && [[ "${err}" == *'age key file content is empty'* ]]; then
    ok='true'
  fi
  report 'empty download fails before decrypting' "${ok}" \
    "status=${status} decrypt_calls=${decrypt_calls} err=${err}"

  printf '%d passed, %d failed\n' "${passed}" "${failed}"
  if ((failed != 0)); then
    exit "${EXIT_FAILED}"
  fi
}

main "$@"
