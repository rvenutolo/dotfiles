#!/usr/bin/env bash

# @description Test suite for the XDG_DATA_DIRS that dot_config/profile.sh.tmpl
# exports. Renders the template and sources it in a clean sh under a scratch
# HOME, with only the tools it needs on PATH and its system-wide Nix profile
# script, which adds directories of its own, pointed at a missing file.
# Runs from the profile-data-dirs-test pre-commit hook and by hand.
# @noargs
# @stdout one `ok` / `FAIL` line per case, then a summary
# @exitcode 0 every case passed
# @exitcode 1 one or more cases failed
# @exitcode 2 the suite could not set itself up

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
# shellcheck source-path=SCRIPTDIR source=log.bash
source "${SCRIPT_DIR}/log.bash" || exit 2
# shellcheck source-path=SCRIPTDIR source=suite.bash
source "${SCRIPT_DIR}/suite.bash" || exit 2
REPO_ROOT="$(dirname -- "${SCRIPT_DIR}")"
readonly REPO_ROOT
readonly TEMPLATE="${REPO_ROOT}/dot_config/profile.sh.tmpl"
readonly PATH_HELPERS="${REPO_ROOT}/dot_config/path-helpers.sh"
readonly EXIT_CANNOT_RUN=2
# The template's system-wide Nix profile script, which render replaces.
readonly NIX_PROFILE="'/etc/profile.d/nix.sh'"
readonly REAL_TOOLS=('awk' 'id' 'mkdir' 'sed' 'sh')
# run_profile's value for leaving XDG_DATA_DIRS unset.
readonly UNSET='-'
# The XDG Base Directory spec's value for an unset or empty XDG_DATA_DIRS.
readonly SPEC_DEFAULT='/usr/local/share:/usr/share'

data_dirs=''
err=''
status=0

# @description Render the template and build the scratch HOME and tool
# directory.
# @noargs
# @exitcode 2 a tool is missing or the template cannot be rendered
function set_up() {
  local tool tool_path rendered
  mkdir --parents -- "${tmp_root}/home/.config" "${tmp_root}/bin"
  cp -- "${PATH_HELPERS}" "${tmp_root}/home/.config/"
  for tool in "${REAL_TOOLS[@]}"; do
    if ! tool_path="$(command -v "${tool}")"; then
      log::err "${tool} not found"
      exit "${EXIT_CANNOT_RUN}"
    fi
    ln --symbolic -- "${tool_path}" "${tmp_root}/bin/${tool}"
  done
  if ! rendered="$(chezmoi execute-template --source "${REPO_ROOT}" < "${TEMPLATE}")"; then
    log::err "cannot render ${TEMPLATE}"
    exit "${EXIT_CANNOT_RUN}"
  fi
  if [[ "${rendered}" != *"${NIX_PROFILE}"* ]]; then
    log::err "Nix profile script not found in ${TEMPLATE}: ${NIX_PROFILE}"
    exit "${EXIT_CANNOT_RUN}"
  fi
  printf '%s\n' "${rendered//"${NIX_PROFILE}"/"'${tmp_root}/absent'"}" > "${tmp_root}/profile.sh"
}

# @description Source the rendered profile in a clean sh and record the
# XDG_DATA_DIRS it leaves.
# @arg $1 inherited XDG_DATA_DIRS of the session; UNSET leaves it unset
# @set data_dirs, err, status
function run_profile() {
  local -r inherited="$1"
  local -a session=("HOME=${tmp_root}/home" "PATH=${tmp_root}/bin")
  if [[ "${inherited}" != "${UNSET}" ]]; then
    session+=("XDG_DATA_DIRS=${inherited}")
  fi
  status=0
  # shellcheck disable=SC2016 # the variables belong to the child shell
  data_dirs="$(env --ignore-environment "${session[@]}" "${tmp_root}/bin/sh" -c \
    '. "$1" > /dev/null; printf "%s\n" "${XDG_DATA_DIRS}"' sh "${tmp_root}/profile.sh" \
    2> "${tmp_root}/stderr")" || status=$?
  err="$(< "${tmp_root}/stderr")"
}

# @description Report a case that passes when the last run left exactly the
# wanted XDG_DATA_DIRS.
# @arg $1 name case name
# @arg $2 want expected value
# @stdout one ok or FAIL line
function expect() {
  local -r name="$1"
  local -r want="$2"
  local ok='false'
  if ((status == 0)) && [[ "${data_dirs}" == "${want}" ]]; then
    ok='true'
  fi
  suite::report "${name}" "${ok}" "status=${status} got=${data_dirs} want=${want} err=${err}"
}

# @description Run every case, print a summary, and exit non-zero on any failure.
# @noargs
function main() {
  local home added
  if ! command -v 'chezmoi' > /dev/null 2>&1; then
    log::err 'chezmoi not found'
    exit "${EXIT_CANNOT_RUN}"
  fi
  trap suite::cleanup EXIT
  if ! tmp_root="$(mktemp --directory)"; then
    log::err 'cannot create a temp directory'
    exit "${EXIT_CANNOT_RUN}"
  fi
  set_up
  home="${tmp_root}/home"
  readonly home
  added="${home}/.nix-profile/share:${home}/.local/share/flatpak/exports/share:/var/lib/flatpak/exports/share"
  readonly added

  run_profile "${UNSET}"
  expect 'unset: the spec default follows the added directories' "${added}:${SPEC_DEFAULT}"
  run_profile ''
  expect 'empty: treated as unset' "${added}:${SPEC_DEFAULT}"
  run_profile '/opt/session/share'
  expect 'set: the session value is kept, with no default added' "${added}:/opt/session/share"
  run_profile "${added}:${SPEC_DEFAULT}"
  expect 'nested login shell: the list does not grow' "${added}:${SPEC_DEFAULT}"

  printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
  if ((failed != 0)); then
    exit 1
  fi
}

main "$@"
