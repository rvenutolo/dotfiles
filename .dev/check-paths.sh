#!/usr/bin/env bash

# @description Check that every `paths.*` entry in .chezmoidata.yaml exists
# under $HOME (entries are home-relative; some are files, some are dirs, so
# plain existence is tested), and that every `git_repos` entry has a matching
# `paths.<name>_dir` key (the invariant `topgrade.toml.tmpl`'s `{{ fail }}`
# guard depends on at render time). Reads the .chezmoidata.yaml of the repo it
# lives in, found from its own path, so it runs the same from any directory.
#
# The path-existence check is machine-specific (it stats real paths under the
# current $HOME) and cannot run on a CI runner, which has no dotfiles applied.
# The git_repos cross-check is pure data (.chezmoidata.yaml only) and is
# portable, so `--git-repos-only` runs just that half — this is what the
# check-paths-git-repos pre-commit hook (and therefore CI) invokes. With no
# flag (`.dev/check-paths.sh`, or `just check-paths`) it runs both, by hand.
# @arg $1 optional; `--git-repos-only` to skip the $HOME existence check
# @stderr one `missing: <abs-path> (<key>)` line per missing path
# @stderr one `git_repos entry has no matching paths.<name>_dir: <name>` line
#   per unmatched git_repos entry
# @exitcode 0 all checks pass
# @exitcode 1 one or more paths are missing or git_repos entries are unmatched
# @exitcode 2 usage error, or the data file could not be read or held no
#   entries to check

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
readonly DATA_FILE="${REPO_ROOT}/.chezmoidata.yaml"
readonly EXIT_VIOLATIONS=1
readonly EXIT_CANNOT_RUN=2

# Temp directory for yq output the checks iterate; removed on exit.
tmp_dir=''
# Missing paths and unmatched git_repos entries found so far.
declare -i violations=0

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

# @description Remove the temp directory, if one was made.
# @noargs
function remove_tmp_dir() {
  if [[ -n "${tmp_dir}" ]]; then
    rm --recursive --force -- "${tmp_dir}"
  fi
}

# @description Run a yq query on the data file into a file in the temp
# directory, exiting 2 when yq fails or prints nothing: a check with no input
# has checked nothing.
# @arg $1 name file name in the temp directory
# @arg $@ yq arguments before the data file
function query_data() {
  local -r name="$1"
  shift
  yq "$@" "${DATA_FILE}" > "${tmp_dir}/${name}" || {
    log_err "cannot query ${DATA_FILE}"
    exit "${EXIT_CANNOT_RUN}"
  }
  if [[ ! -s "${tmp_dir}/${name}" ]]; then
    log_err "no entries to check in ${DATA_FILE}"
    exit "${EXIT_CANNOT_RUN}"
  fi
}

# @description Verify every `paths.*` entry exists under $HOME.
# @noargs
# @set violations incremented per missing entry
# @stderr one `missing: <abs-path> (<key>)` line per missing entry
function check_paths_exist() {
  local -a entries
  local entry
  local key
  local value
  query_data 'paths' --output-format=tsv '.paths | to_entries | map([.key, .value]) | .[]'
  mapfile -t entries < "${tmp_dir}/paths"
  readonly entries
  for entry in "${entries[@]}"; do
    key="${entry%%$'\t'*}"
    value="${entry#*$'\t'}"
    if [[ ! -e "${HOME}/${value}" ]]; then
      printf 'missing: %s (%s)\n' "${HOME}/${value}" "${key}" >&2
      violations+=1
    fi
  done
}

# @description Verify every `git_repos` entry has a matching `paths.<name>_dir`
# key. `topgrade.toml.tmpl` ranges over `git_repos` and looks up
# `paths.<name>_dir` for each; a mismatch fails template render at apply time.
# This check catches the mismatch pre-merge instead.
# @noargs
# @set violations incremented per unmatched entry
# @stderr one `git_repos entry has no matching paths.<name>_dir: <name>` line
#   per unmatched entry
function check_git_repos_have_paths() {
  local -a repo_names
  local -a path_keys
  local repo
  query_data 'repo-names' '.git_repos[]'
  query_data 'path-keys' '.paths | keys | .[]'
  mapfile -t repo_names < "${tmp_dir}/repo-names"
  mapfile -t path_keys < "${tmp_dir}/path-keys"
  readonly repo_names path_keys
  for repo in "${repo_names[@]}"; do
    if ! printf '%s\n' "${path_keys[@]}" | grep --line-regexp --fixed-strings "${repo}_dir" > /dev/null; then
      printf 'git_repos entry has no matching paths.%s_dir: %s\n' "${repo}" "${repo}" >&2
      violations+=1
    fi
  done
}

# @description Log the usage line and exit 2.
# @noargs
# @stderr the usage line
# @exitcode 2 always
function usage() {
  log_err "usage: ${0##*/} [--git-repos-only]"
  exit "${EXIT_CANNOT_RUN}"
}

# @description Run the checks the mode selects and exit with the outcome.
# @arg $1 mode optional; `--git-repos-only` to skip the $HOME existence check
# @stderr one line per violation, or one error line
# @exitcode 0 all checks pass
# @exitcode 1 one or more violations
# @exitcode 2 usage error, or the data file could not be read or held no
#   entries to check
function main() {
  local -r mode="${1:-}"

  trap remove_tmp_dir EXIT
  tmp_dir="$(mktemp --directory)"
  readonly tmp_dir
  case "${mode}" in
    --git-repos-only) ;;
    '')
      check_paths_exist
      ;;
    *)
      usage
      ;;
  esac
  check_git_repos_have_paths

  if ((violations != 0)); then
    exit "${EXIT_VIOLATIONS}"
  fi
}

if (($# > 1)); then
  usage
fi
main "$@"
