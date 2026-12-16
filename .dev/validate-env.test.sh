#!/usr/bin/env bash

# @description Test suite for .chezmoiscripts/run_before_02-validate-env.sh.tmpl.
# Renders the template once per case with the baked distro flags overridden and
# its /etc/os-release path replaced by a fixture file, so the real os-release
# and chezmoi config never decide the result.
# Runs from the validate-env-test pre-commit hook and by hand.
# @noargs
# @stdout one `ok` / `FAIL` line per case, then a summary
# @exitcode 0 every case passed
# @exitcode 1 one or more cases failed
# @exitcode 2 could not run: chezmoi is missing, the template's os-release
# path changed, the template does not render, or the temp directory could not
# be made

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
readonly TEMPLATE="${REPO_ROOT}/.chezmoiscripts/run_before_02-validate-env.sh.tmpl"
readonly EXIT_OK=0
readonly EXIT_FAILED=1
readonly EXIT_CANNOT_RUN=2
# The template's os-release path, which render replaces with a fixture path.
readonly OS_RELEASE_LITERAL="'/etc/os-release'"
# Baked flags, as is_arch is_debian is_fedora.
readonly FLAGS_ARCH='true false false'
readonly FLAGS_DEBIAN='false true false'
readonly FLAGS_NONE='false false false'
readonly FLAGS_TWO='true true false'
# The fixture os-release content, or this value for no os-release file at all.
readonly OS_RELEASE_ABSENT='-'
readonly STALE_HINT="stale flags; rerun 'chezmoi init'"

tmp_root=''
declare -i passed=0
declare -i failed=0
declare -i case_count=0
status=0
err=''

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

# @description Render the template with the given baked flags and a fixture
# os-release, run it, and record its exit status and stderr.
# @arg $1 flags baked is_arch, is_debian, and is_fedora values, space-separated
# @arg $2 os_release fixture os-release content, or OS_RELEASE_ABSENT for none
# @set status, err
function run_with() {
  local -r flags="$1"
  local -r os_release="$2"
  case_count+=1
  local -r dir="${tmp_root}/case-${case_count}"
  mkdir --parents -- "${dir}"
  local -r fixture="${dir}/os-release"
  if [[ "${os_release}" != "${OS_RELEASE_ABSENT}" ]]; then
    printf '%s\n' "${os_release}" > "${fixture}"
  fi
  local arch debian fedora
  IFS=' ' read -r arch debian fedora <<< "${flags}"
  readonly arch debian fedora
  local template_text
  template_text="$(< "${TEMPLATE}")"
  readonly template_text
  printf '%s\n' "${template_text//"${OS_RELEASE_LITERAL}"/"'${fixture}'"}" > "${dir}/script.tmpl"
  if ! chezmoi execute-template --source "${REPO_ROOT}" \
    --override-data "{\"is_arch\":${arch},\"is_debian\":${debian},\"is_fedora\":${fedora}}" \
    < "${dir}/script.tmpl" > "${dir}/script.sh"; then
    log_err "cannot render ${TEMPLATE}"
    exit "${EXIT_CANNOT_RUN}"
  fi
  status=0
  bash "${dir}/script.sh" < /dev/null > /dev/null 2> "${dir}/stderr" || status=$?
  err="$(< "${dir}/stderr")"
}

# @description Run a case that must pass: exit 0 with nothing on stderr.
# @arg $1 name case name
# @arg $2 flags baked flags, as for run_with
# @arg $3 os_release fixture os-release content, as for run_with
function expect_pass() {
  local -r name="$1"
  local -r flags="$2"
  local -r os_release="$3"
  run_with "${flags}" "${os_release}"
  local ok='false'
  if ((status == EXIT_OK)) && [[ -z "${err}" ]]; then
    ok='true'
  fi
  report "${name}" "${ok}" "status=${status} err=${err}"
}

# @description Run a case that must fail: exit 1 with one stderr line holding
# the expected message.
# @arg $1 name case name
# @arg $2 flags baked flags, as for run_with
# @arg $3 os_release fixture os-release content, as for run_with
# @arg $4 message text the stderr line must contain
function expect_fail() {
  local -r name="$1"
  local -r flags="$2"
  local -r os_release="$3"
  local -r message="$4"
  run_with "${flags}" "${os_release}"
  local ok='false'
  if ((status == EXIT_FAILED)) && [[ "${err}" != *$'\n'* && "${err}" == *"${message}"* ]]; then
    ok='true'
  fi
  report "${name}" "${ok}" "status=${status} err=${err}"
}

# @description Run every case, print a summary, and exit non-zero on any failure.
# @noargs
function main() {
  if ! command -v 'chezmoi' > /dev/null 2>&1; then
    log_err 'chezmoi not found'
    exit "${EXIT_CANNOT_RUN}"
  fi
  if ! grep --quiet --fixed-strings -- "${OS_RELEASE_LITERAL}" "${TEMPLATE}"; then
    log_err "os-release path not found in ${TEMPLATE}: ${OS_RELEASE_LITERAL}"
    exit "${EXIT_CANNOT_RUN}"
  fi
  trap cleanup EXIT
  if ! tmp_root="$(mktemp --directory)"; then
    log_err 'cannot create a temp directory'
    exit "${EXIT_CANNOT_RUN}"
  fi

  expect_pass 'matching distro flag passes' "${FLAGS_DEBIAN}" 'ID=debian'
  expect_pass 'ID_LIKE derivative matches its family' "${FLAGS_DEBIAN}" $'ID=ubuntu\nID_LIKE=debian'
  expect_pass 'quoted multi-family ID_LIKE matches' "${FLAGS_ARCH}" $'ID=endeavouros\nID_LIKE="manjaro arch"'
  expect_fail 'no distro flag true fails' "${FLAGS_NONE}" 'ID=debian' \
    'expected exactly one distro flag true, got 0 (is_arch=false is_debian=false is_fedora=false)'
  expect_fail 'two distro flags true fail' "${FLAGS_TWO}" 'ID=debian' \
    'expected exactly one distro flag true, got 2 (is_arch=true is_debian=true is_fedora=false)'
  expect_fail 'stale flag fails naming the family' "${FLAGS_ARCH}" 'ID=debian' \
    "baked is_arch=true but live /etc/os-release says false - ${STALE_HINT}"
  expect_fail 'missing os-release fails as no family' "${FLAGS_DEBIAN}" "${OS_RELEASE_ABSENT}" \
    "baked is_debian=true but live /etc/os-release says false - ${STALE_HINT}"

  printf '%d passed, %d failed\n' "${passed}" "${failed}"
  if ((failed != 0)); then
    exit "${EXIT_FAILED}"
  fi
}

main "$@"
