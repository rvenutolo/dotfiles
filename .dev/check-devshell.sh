#!/usr/bin/env bash

# @description Check that the Nix dev shell holds the tools the repo's scripts
# and hooks call, and nothing that would change what they do:
#   - every tool listed in .dev/required-tools comes from a package flake.nix
#     declares, not from elsewhere on PATH;
#   - every declared package provides at least one listed tool;
#   - PATH holds only Nix store directories, so no tool can come from the host;
#   - PYTHONPATH is not set, because a host python started from the shell would
#     import the Nix python's modules, which it cannot load;
#   - no program a template looks up with `lookPath` is in the shell, because
#     the template would then render differently inside it. Encrypted templates
#     are read as ciphertext, so a call inside one is not seen.
# Run it inside the shell: .dev/in-devshell.sh .dev/check-devshell.sh.
# @noargs
# @stderr one line per violation, then a count, or one error line
# @exitcode 0 no violations
# @exitcode 1 one or more violations
# @exitcode 2 could not run: not inside the shell, no temp directory, the tool
#   list or a template could not be read, or either held nothing to check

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
REPO_ROOT="$(dirname -- "${SCRIPT_DIR}")"
readonly REPO_ROOT
readonly TOOLS_FILE="${SCRIPT_DIR}/required-tools"
readonly EXIT_VIOLATIONS=1
readonly EXIT_CANNOT_RUN=2
# grep's exit status when nothing matched, as distinct from an error.
readonly GREP_NO_MATCH=1
# The suite rewrites this line, whole, in the copy it runs.
readonly STORE_PREFIX='/nix/store/'
# A directory that does not exist, which Nix's stdenv puts on PATH.
readonly NIX_PLACEHOLDER='/no-such-path'
# Files chezmoi renders as templates.
readonly -a TEMPLATE_PATHSPECS=('*.tmpl' '.chezmoiignore' '.chezmoiremove' '.chezmoitemplates/*')
# Matches the program name alone in `lookPath "<name>"`.
readonly LOOK_PATH_NAME='\blookPath\s+"\K[^"]+(?=")'

# Temp directory for command output the checks iterate; removed on exit.
tmp_dir=''
declare -a tools=()
declare -a bin_dirs=()
declare -i violations=0

# @description Remove the temp directory, if one was made.
# @noargs
function remove_tmp_dir() {
  if [[ -n "${tmp_dir}" ]]; then
    rm --recursive --force -- "${tmp_dir}"
  fi
}

# @description Log one error line and exit 2.
# @arg $1 message
# @stderr the line
# @exitcode 2 always
function die() {
  local -r message="$1"
  log::err "${message}"
  exit "${EXIT_CANNOT_RUN}"
}

# @description Print one violation and count it.
# @arg $1 message
# @set violations incremented
# @stderr the message
function violation() {
  local -r message="$1"
  printf '%s\n' "${message}" >&2
  violations+=1
}

# @description Read the tool names from TOOLS_FILE, skipping comments and
# blank lines.
# @noargs
# @set tools
# @exitcode 2 the file could not be read or lists no tool
function read_tools() {
  local line
  if [[ ! -f "${TOOLS_FILE}" || ! -r "${TOOLS_FILE}" ]]; then
    die "cannot read ${TOOLS_FILE}"
  fi
  while IFS= read -r line || [[ -n "${line}" ]]; do
    if [[ -n "${line}" && "${line}" != '#'* ]]; then
      tools+=("${line}")
    fi
  done < "${TOOLS_FILE}"
  if ((${#tools[@]} == 0)); then
    die "no tool listed in ${TOOLS_FILE}"
  fi
}

# @description Write every lookPath call in the tracked templates to a file,
# as the template's path, a NUL, the program's name, and a newline.
# @arg $1 output file to write
# @exitcode 2 the repository could not be entered, git failed, a template could
#   not be read, or none has a call
function find_look_paths() {
  local -r output="$1"
  local -a templates
  local -i status=0
  cd -- "${REPO_ROOT}" || die "cannot enter ${REPO_ROOT}"
  git ls-files -z -- "${TEMPLATE_PATHSPECS[@]}" > "${tmp_dir}/templates" || die 'git ls-files failed'
  mapfile -d '' -t templates < "${tmp_dir}/templates"
  # --text: an encrypted template can hold bytes grep takes for binary data.
  # With no template at all, grep reads the empty stdin and matches nothing.
  grep --only-matching --with-filename --null --text --perl-regexp -- "${LOOK_PATH_NAME}" "${templates[@]}" \
    > "${output}" < /dev/null || status=$?
  case "${status}" in
    0) ;;
    "${GREP_NO_MATCH}") die 'no lookPath call in any tracked template' ;;
    *) die 'cannot search the templates' ;;
  esac
}

# @description Succeed when a directory holds an executable of that name.
# @arg $1 dir directory
# @arg $2 tool executable name
function provides() {
  local -r dir="$1"
  local -r tool="$2"
  [[ -f "${dir}/${tool}" && -x "${dir}/${tool}" ]]
}

# @description Compare the listed tools with the packages, both ways.
# @noargs
# @set violations incremented per missing tool and per unaccounted package
function check_packages() {
  local tool dir found
  for tool in "${tools[@]}"; do
    found='false'
    for dir in "${bin_dirs[@]}"; do
      if provides "${dir}" "${tool}"; then
        found='true'
      fi
    done
    if [[ "${found}" == 'false' ]]; then
      violation "no package provides ${tool}"
    fi
  done
  for dir in "${bin_dirs[@]}"; do
    found='false'
    for tool in "${tools[@]}"; do
      if provides "${dir}" "${tool}"; then
        found='true'
      fi
    done
    if [[ "${found}" == 'false' ]]; then
      violation "no required tool is in ${dir}"
    fi
  done
}

# @description Check that PATH holds only Nix store directories.
# @noargs
# @set violations incremented per other entry
function check_path() {
  local -a entries
  local entry
  # The added colon keeps an empty last entry, which read would drop.
  IFS=':' read -r -a entries <<< "${PATH}:"
  for entry in "${entries[@]}"; do
    if [[ "${entry}" != "${STORE_PREFIX}"* && "${entry}" != "${NIX_PLACEHOLDER}" ]]; then
      violation "not a Nix store directory on PATH: ${entry:-(empty)}"
    fi
  done
}

# @description Check that the shell exports no PYTHONPATH.
# @noargs
# @set violations incremented when it does
function check_python_path() {
  if [[ -v PYTHONPATH ]]; then
    violation "PYTHONPATH is set: ${PYTHONPATH}"
  fi
}

# @description Check that no program a template looks up is in the shell.
# @arg $1 calls file written by find_look_paths
# @set violations incremented per call that finds its program
function check_look_paths() {
  local -r calls="$1"
  local template program
  while IFS= read -r -d '' template && IFS= read -r program; do
    if type -P "${program}" > /dev/null; then
      violation "${template}: lookPath finds ${program} in the dev shell"
    fi
  done < "${calls}"
}

# @description Run every check and exit with the outcome.
# @noargs
# @stderr one line per violation, then a count, or one error line
# @exitcode 0 no violations
# @exitcode 1 one or more violations
# @exitcode 2 could not run
function main() {
  if [[ -z "${DEV_SHELL_BIN_DIRS:-}" ]]; then
    die 'DEV_SHELL_BIN_DIRS is not set; run this through .dev/in-devshell.sh'
  fi
  IFS=':' read -r -a bin_dirs <<< "${DEV_SHELL_BIN_DIRS}"
  read_tools
  trap remove_tmp_dir EXIT
  if ! tmp_dir="$(mktemp --directory)"; then
    die 'cannot create a temp directory'
  fi
  readonly tmp_dir
  local -r look_paths="${tmp_dir}/look-paths"
  find_look_paths "${look_paths}"

  check_packages
  check_path
  check_python_path
  check_look_paths "${look_paths}"

  if ((violations != 0)); then
    log::err "${violations} dev shell violations"
    exit "${EXIT_VIOLATIONS}"
  fi
}

main "$@"
