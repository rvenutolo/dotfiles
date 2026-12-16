#!/usr/bin/env bash

# @description Test suite for
# exact_dot_etc/executable_network-manager-aws-vpn-dns-fix.tmpl. Renders the
# template with its encrypted domain list replaced by placeholder domains, so
# nothing is decrypted and no real domain is read, then runs it with a PATH
# holding only a stub `resolvectl` (which records every write instead of
# changing DNS), a stub `sleep`, and the few real tools the script needs.
# Runs from the vpn-dns-fix-test pre-commit hook and by hand.
# @noargs
# @stdout one `ok` / `FAIL` line per case, then a summary
# @exitcode 0 every case passed
# @exitcode 1 one or more cases failed
# @exitcode 2 could not run: chezmoi is missing, the template's encrypted
# include changed, the template does not render, a real tool is missing, or the
# temp directory could not be made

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
readonly TEMPLATE="${REPO_ROOT}/exact_dot_etc/executable_network-manager-aws-vpn-dns-fix.tmpl"
# The template's encrypted domain source, which render replaces with a Go
# template string literal of placeholder domains.
readonly DOMAINS_SOURCE='include ".work-vpn-dns-domains.age" | decrypt'
readonly EXIT_OK=0
readonly EXIT_FAILED=1
readonly EXIT_USAGE=2
readonly EXIT_CANNOT_RUN=2
readonly STUB_MODE='755'
# Real tools the script and the stubs' shebang need.
readonly -a REAL_TOOLS=('bash' 'date' 'grep' 'mktemp' 'rm' 'sed' 'tr')
readonly INTERFACE='tun0'
readonly CATCH_ALL='~.'
# Placeholder routing domains, and a search domain the VPN client pushes.
readonly DOMAIN_A='~a.example.test'
readonly DOMAIN_B='~b.example.test'
readonly SEARCH_DOMAIN='search.example.test'
readonly HEADER="Link 5 (${INTERFACE}):"
readonly MAX_ATTEMPTS=50

tmp_root=''
declare -i passed=0
declare -i failed=0
declare -i case_count=0
status=0
err=''
writes=''
reads=0
tmp_left=''
# How many of the stub resolvectl's first domain reads fail.
stub_failed_reads=0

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

# @description Write a stub command whose body is read from stdin.
# @arg $1 dir directory to write it in
# @arg $2 name command name
# @stdin script body after the shebang
function write_stub() {
  local -r dir="$1"
  local -r name="$2"
  {
    printf '%s\n' '#!/usr/bin/env bash'
    cat
  } > "${dir}/${name}"
  chmod "${STUB_MODE}" -- "${dir}/${name}"
}

# @description Render the template with placeholder domains.
# @arg $1 domains Go template string literal body standing for the decrypted
# file, lines separated by \n
# @arg $2 out path to write the rendered script to
function render() {
  local -r domains="$1"
  local -r out="$2"
  local template_text
  template_text="$(< "${TEMPLATE}")"
  readonly template_text
  printf '%s\n' "${template_text//"${DOMAINS_SOURCE}"/"\"${domains}\""}" > "${out}.tmpl"
  if ! chezmoi execute-template --source "${REPO_ROOT}" < "${out}.tmpl" > "${out}"; then
    log_err "cannot render ${TEMPLATE}"
    exit "${EXIT_CANNOT_RUN}"
  fi
}

# @description Run the rendered script with dispatcher arguments and a sequence
# of resolvectl domain listings, and record its exit status, stderr, the
# resolvectl writes, and how many times it read the domains.
# @arg $1 script rendered script
# @arg $2 with_resolvectl "true" to put the stub resolvectl on PATH
# @arg $@ args dispatcher arguments, then `--`, then one listing per read (the
#   last repeats)
# @set status, err, writes, reads, tmp_left (a temp entry left behind, if any)
function run_script() {
  local -r script="$1"
  local -r with_resolvectl="$2"
  shift 2
  local -a args=()
  while (($# > 0)) && [[ "$1" != '--' ]]; do
    args+=("$1")
    shift
  done
  shift
  case_count+=1
  local -r dir="${tmp_root}/case-${case_count}"
  mkdir --parents -- "${dir}/listings" "${dir}/tmp"
  local -i index=0
  local listing
  for listing in "$@"; do
    index+=1
    printf '%s\n' "${listing}" > "${dir}/listings/${index}"
  done
  : > "${dir}/writes"
  printf '0\n' > "${dir}/reads"
  local path="${tmp_root}/tools:${tmp_root}/common"
  if [[ "${with_resolvectl}" == 'true' ]]; then
    path="${tmp_root}/bin:${path}"
  fi
  status=0
  env --ignore-environment "PATH=${path}" "STUB_DIR=${dir}" "TMPDIR=${dir}/tmp" \
    "STUB_FAILED_READS=${stub_failed_reads}" "${BASH}" "${script}" "${args[@]}" \
    < /dev/null > /dev/null 2> "${dir}/stderr" || status=$?
  err="$(< "${dir}/stderr")"
  writes="$(< "${dir}/writes")"
  reads="$(< "${dir}/reads")"
  tmp_left="$(find "${dir}/tmp" -mindepth 1 -print -quit)"
}

# @description Print the resolvectl writes expected for a rewrite to a domain
# list.
# @arg $@ domains the domains the rewrite sets
function rewrite_writes() {
  printf 'domain %s' "${INTERFACE}"
  printf ' %s' "$@"
  printf '\n'
  printf 'default-route %s false\n' "${INTERFACE}"
  printf 'flush-caches'
}

# @description Run every case, print a summary, and exit non-zero on any failure.
# @noargs
function main() {
  if ! command -v 'chezmoi' > /dev/null 2>&1; then
    log_err 'chezmoi not found'
    exit "${EXIT_CANNOT_RUN}"
  fi
  if ! grep --quiet --fixed-strings -- "${DOMAINS_SOURCE}" "${TEMPLATE}"; then
    log_err "domain source not found in ${TEMPLATE}: ${DOMAINS_SOURCE}"
    exit "${EXIT_CANNOT_RUN}"
  fi
  trap cleanup EXIT
  if ! tmp_root="$(mktemp --directory)"; then
    log_err 'cannot create a temp directory'
    exit "${EXIT_CANNOT_RUN}"
  fi
  mkdir --parents -- "${tmp_root}/bin" "${tmp_root}/tools" "${tmp_root}/common"
  local tool tool_path
  for tool in "${REAL_TOOLS[@]}"; do
    if ! tool_path="$(command -v "${tool}")"; then
      log_err "${tool} not found"
      exit "${EXIT_CANNOT_RUN}"
    fi
    ln --symbolic -- "${tool_path}" "${tmp_root}/tools/${tool}"
  done
  printf '%s\n' ':' | write_stub "${tmp_root}/common" 'sleep'
  write_stub "${tmp_root}/bin" 'resolvectl' << 'STUB'
if [[ "$1" == 'domain' && $# -eq 2 ]]; then
  reads="$(< "${STUB_DIR}/reads")"
  reads=$((reads + 1))
  printf '%s\n' "${reads}" > "${STUB_DIR}/reads"
  listing="${STUB_DIR}/listings/${reads}"
  if [[ ! -f "${listing}" ]]; then
    listings=("${STUB_DIR}/listings/"*)
    listing="${STUB_DIR}/listings/${#listings[@]}"
  fi
  printf '%s' "$(< "${listing}")"
  if ((reads <= STUB_FAILED_READS)); then
    printf '%s\n' 'stub read failure' >&2
    exit 1
  fi
  exit 0
fi
printf '%s\n' "$*" >> "${STUB_DIR}/writes"
STUB

  local -r script="${tmp_root}/script.sh"
  render "${DOMAIN_A}\\n\\n  ${DOMAIN_B}  \\n" "${script}"
  local -r pushed="${HEADER} ${SEARCH_DOMAIN} ${CATCH_ALL}"
  local expected
  expected="$(rewrite_writes "${SEARCH_DOMAIN}" "${DOMAIN_A}" "${DOMAIN_B}")"
  readonly expected

  run_script "${script}" 'true' 'eth0' 'up' -- "${pushed}"
  report 'other interface: exits 0 without touching DNS' \
    "$([[ "${status}" -eq "${EXIT_OK}" && -z "${err}" && "${reads}" -eq 0 && -z "${writes}" ]] && printf '%s' 'true')" \
    "status=${status} reads=${reads} writes=${writes} err=${err}"

  run_script "${script}" 'true' "${INTERFACE}" 'down' -- "${pushed}"
  report 'down action: exits 0 without touching DNS' \
    "$([[ "${status}" -eq "${EXIT_OK}" && -z "${err}" && "${reads}" -eq 0 && -z "${writes}" ]] && printf '%s' 'true')" \
    "status=${status} reads=${reads} writes=${writes} err=${err}"

  run_script "${script}" 'false' "${INTERFACE}" 'up' -- "${pushed}"
  report 'resolvectl missing: exits 1 naming it' \
    "$([[ "${status}" -eq "${EXIT_FAILED}" && "${err}" == *'resolvectl not found'* ]] && printf '%s' 'true')" \
    "status=${status} err=${err}"

  run_script "${script}" 'true' "${INTERFACE}" 'up' -- "${pushed}"
  report 'catch-all pushed: replaced by the work domains, search domain kept' \
    "$([[ "${status}" -eq "${EXIT_OK}" && -z "${err}" && "${writes}" == "${expected}" ]] && printf '%s' 'true')" \
    "status=${status} writes=${writes} err=${err}"
  report 'catch-all pushed: no temp files left' "$([[ -z "${tmp_left}" ]] && printf '%s' 'true')" \
    "temp entry left: ${tmp_left}"

  run_script "${script}" 'true' "${INTERFACE}" 'vpn-up' -- "${pushed}"
  report 'vpn-up action: rewritten' \
    "$([[ "${status}" -eq "${EXIT_OK}" && "${writes}" == "${expected}" ]] && printf '%s' 'true')" \
    "status=${status} writes=${writes} err=${err}"

  run_script "${script}" 'true' "${INTERFACE}" 'up' -- \
    "${HEADER} ${SEARCH_DOMAIN}"$'\n'"             ${CATCH_ALL} ${DOMAIN_B}"
  report 'wrapped listing: every domain read, a pushed work domain not doubled' \
    "$([[ "${status}" -eq "${EXIT_OK}" && "${writes}" == "${expected}" ]] && printf '%s' 'true')" \
    "status=${status} writes=${writes} err=${err}"

  run_script "${script}" 'true' "${INTERFACE}" 'up' -- "${HEADER} ${SEARCH_DOMAIN} ${DOMAIN_A} ${DOMAIN_B}"
  report 'already rewritten: exits 0 without writing' \
    "$([[ "${status}" -eq "${EXIT_OK}" && -z "${err}" && -z "${writes}" ]] && printf '%s' 'true')" \
    "status=${status} writes=${writes} err=${err}"

  run_script "${script}" 'true' "${INTERFACE}" 'up' -- "${HEADER}" "${HEADER} ${SEARCH_DOMAIN}" "${pushed}"
  report 'catch-all arrives late: waits for it, then rewrites' \
    "$([[ "${status}" -eq "${EXIT_OK}" && "${reads}" -eq 3 && "${writes}" == "${expected}" ]] && printf '%s' 'true')" \
    "status=${status} reads=${reads} writes=${writes} err=${err}"

  run_script "${script}" 'true' "${INTERFACE}" 'up' -- "${HEADER} ${SEARCH_DOMAIN}"
  report "catch-all never arrives: ${MAX_ATTEMPTS} reads, warns, exits 0 without writing" \
    "$([[ "${status}" -eq "${EXIT_OK}" && "${reads}" -eq "${MAX_ATTEMPTS}" && -z "${writes}"
      && "${err}" == *"${INTERFACE} never received ${CATCH_ALL}"* && "${err}" != *$'\n'* ]] && printf '%s' 'true')" \
    "status=${status} reads=${reads} writes=${writes} err=${err}"

  # A failed read prints a catch-all listing too, so using it would rewrite.
  stub_failed_reads=1
  run_script "${script}" 'true' "${INTERFACE}" 'up' -- "${pushed}"
  report 'resolvectl read fails once: retried, then rewritten' \
    "$([[ "${status}" -eq "${EXIT_OK}" && "${reads}" -eq 2 && "${writes}" == "${expected}" ]] && printf '%s' 'true')" \
    "status=${status} reads=${reads} writes=${writes} err=${err}"

  stub_failed_reads="${MAX_ATTEMPTS}"
  run_script "${script}" 'true' "${INTERFACE}" 'up' -- "${pushed}"
  stub_failed_reads=0
  report "resolvectl read keeps failing: ${MAX_ATTEMPTS} reads, exit 1, one ERROR line naming resolvectl" \
    "$([[ "${status}" -eq "${EXIT_FAILED}" && "${reads}" -eq "${MAX_ATTEMPTS}" && -z "${writes}"
      && "${err}" == *"ERROR resolvectl domain ${INTERFACE} failed"*'stub read failure'*
      && "${err}" != *$'\n'* ]] && printf '%s' 'true')" \
    "status=${status} reads=${reads} writes=${writes} err=${err}"

  local -r empty_script="${tmp_root}/empty-script.sh"
  render '\n  \n' "${empty_script}"
  run_script "${empty_script}" 'true' "${INTERFACE}" 'up' -- "${pushed}"
  report 'no work domains rendered: exits 1 with one ERROR line, DNS untouched' \
    "$([[ "${status}" -eq "${EXIT_FAILED}" && "${err}" == *'ERROR '*'no work routing domains'*
      && "${err}" != *$'\n'* && "${reads}" -eq 0 && -z "${writes}" ]] && printf '%s' 'true')" \
    "status=${status} reads=${reads} writes=${writes} err=${err}"

  run_script "${script}" 'true' -- "${pushed}"
  report "no arguments: exit ${EXIT_USAGE} with one usage line naming the script" \
    "$([[ "${status}" -eq "${EXIT_USAGE}" && "${err}" == *"ERROR usage: ${script##*/} <interface> <action>"*
      && "${err}" != *$'\n'*
      && "${reads}" -eq 0 ]] && printf '%s' 'true')" "status=${status} reads=${reads} err=${err}"
  run_script "${script}" 'true' "${INTERFACE}" -- "${pushed}"
  report "interface only: exit ${EXIT_USAGE} with one usage line" \
    "$([[ "${status}" -eq "${EXIT_USAGE}" && "${err}" == *'ERROR usage: '* && "${err}" != *$'\n'*
      && "${reads}" -eq 0 ]] && printf '%s' 'true')" "status=${status} reads=${reads} err=${err}"

  printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
  if ((failed > 0)); then
    exit 1
  fi
}

main "$@"
