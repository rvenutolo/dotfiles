#!/usr/bin/env bash

# @description Test suite for
# .chezmoiscripts/run_onchange_before_00-install-packages.sh.tmpl. Renders the
# template once per distro family, with the osRelease lookup replaced by a fixed
# id, and runs each rendering with a stub `sudo` first on PATH that records its
# arguments and runs nothing, so no package manager is ever invoked.
# Runs from the install-packages-test pre-commit hook and by hand.
# @noargs
# @stdout one `ok` / `FAIL` line per case, then a summary
# @exitcode 0 every case passed
# @exitcode 1 one or more cases failed
# @exitcode 2 could not run: chezmoi is missing, the template's osRelease
# lookup changed, the template does not render, or the temp directory could not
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
readonly TEMPLATE="${REPO_ROOT}/.chezmoiscripts/run_onchange_before_00-install-packages.sh.tmpl"
readonly EXIT_OK=0
readonly EXIT_FAILED=1
readonly EXIT_CANNOT_RUN=2
# The template's osRelease lookup, which render replaces with a fixed value.
readonly OS_RELEASE_LOOKUP='get .chezmoi "osRelease" | default dict'
readonly STUB_MODE='755'

tmp_root=''
declare -i passed=0
declare -i failed=0
status=0
err=''
calls=''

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

# @description Render the template as on a host whose os-release has the given
# ID and ID_LIKE, and run it with the stub sudo, recording its exit status,
# stderr, and the stub's calls, one per line.
# @arg $1 id os-release ID
# @arg $2 id_like os-release ID_LIKE, space-separated
# @set status, err, calls
function run_as() {
  local -r id="$1"
  local -r id_like="$2"
  local -r dir="${tmp_root}/${id}"
  mkdir --parents -- "${dir}/bin"
  local template_text
  template_text="$(< "${TEMPLATE}")"
  readonly template_text
  printf '%s\n' "${template_text/"${OS_RELEASE_LOOKUP}"/"dict \"id\" \"${id}\" \"idLike\" \"${id_like}\""}" \
    > "${dir}/script.tmpl"
  if ! chezmoi execute-template --source "${REPO_ROOT}" < "${dir}/script.tmpl" > "${dir}/script.sh"; then
    log_err "cannot render ${TEMPLATE} for ${id}"
    exit "${EXIT_CANNOT_RUN}"
  fi
  cat > "${dir}/bin/sudo" << 'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${0%/*}/../calls"
STUB
  chmod "${STUB_MODE}" -- "${dir}/bin/sudo"
  : > "${dir}/calls"
  status=0
  PATH="${dir}/bin:${PATH}" bash "${dir}/script.sh" < /dev/null > /dev/null 2> "${dir}/stderr" || status=$?
  err="$(< "${dir}/stderr")"
  calls="$(< "${dir}/calls")"
}

# @description Run a distro case and report whether it exited 0 having made
# exactly the expected sudo calls.
# @arg $1 name case name
# @arg $2 id os-release ID
# @arg $3 id_like os-release ID_LIKE
# @arg $@ expected sudo calls, in order, one argument each
function expect_calls() {
  local -r name="$1"
  local -r id="$2"
  local -r id_like="$3"
  shift 3
  local want
  want="$(printf '%s\n' "$@")"
  readonly want
  run_as "${id}" "${id_like}"
  local ok='false'
  if ((status == EXIT_OK)) && [[ "${calls}" == "${want}" ]]; then
    ok='true'
  fi
  report "${name}" "${ok}" "status=${status} calls=${calls} err=${err}"
}

# @description Run every case, print a summary, and exit non-zero on any failure.
# @noargs
function main() {
  if ! command -v 'chezmoi' > /dev/null 2>&1; then
    log_err 'chezmoi not found'
    exit "${EXIT_CANNOT_RUN}"
  fi
  if ! grep --quiet --fixed-strings -- "${OS_RELEASE_LOOKUP}" "${TEMPLATE}"; then
    log_err "osRelease lookup not found in ${TEMPLATE}: ${OS_RELEASE_LOOKUP}"
    exit "${EXIT_CANNOT_RUN}"
  fi
  trap cleanup EXIT
  if ! tmp_root="$(mktemp --directory)"; then
    log_err 'cannot create a temp directory'
    exit "${EXIT_CANNOT_RUN}"
  fi

  expect_calls 'debian upgrades and installs unattended with apt-get' 'debian' '' \
    'apt-get update' \
    'apt-get upgrade --yes' \
    'apt-get install --yes age curl git jq openssh-client'
  expect_calls 'debian derivative takes the apt-get arm' 'ubuntu' 'debian' \
    'apt-get update' \
    'apt-get upgrade --yes' \
    'apt-get install --yes age curl git jq openssh-client'
  expect_calls 'fedora upgrades and installs unattended' 'fedora' '' \
    'dnf upgrade --assumeyes' \
    'dnf install --assumeyes age curl git jq openssh'
  expect_calls 'arch upgrades and installs unattended, refreshing once' 'arch' '' \
    'pacman --sync --refresh --sysupgrade --noconfirm' \
    'pacman --sync --needed --noconfirm age curl git jq openssh'

  run_as 'unknown' ''
  local ok='false'
  if ((status == EXIT_FAILED)) && [[ -z "${calls}" && "${err}" == *'Unknown distro'* ]]; then
    ok='true'
  fi
  report 'unknown distro fails without running a package manager' "${ok}" \
    "status=${status} calls=${calls} err=${err}"

  printf '%d passed, %d failed\n' "${passed}" "${failed}"
  if ((failed != 0)); then
    exit "${EXIT_FAILED}"
  fi
}

main "$@"
