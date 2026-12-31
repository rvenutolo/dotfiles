#!/usr/bin/env bash

# @description Run a command inside this repo's Nix dev shell with a wiped
# environment, so a tool the flake does not declare is missing instead of
# resolving from the host. Runs by hand, and from anything that needs the
# repo's tools at the versions flake.lock pins.
#
# Only the variables in KEEP_VARS cross into the shell. TMPDIR is not among
# them: `nix develop` makes a temp directory of its own.
#
# The flake is the one in the repo this script lives in, found from its own
# path, while the command runs in the caller's working directory. A call from
# inside the shell runs the command directly, with no second Nix evaluation.
#
# It runs before the shell exists, so it uses only bash, coreutils, git (which
# nix calls to read the flake), and nix from the host.
# @arg $@ the command to run, and its arguments
# @stderr the usage line, or the reason it cannot run
# @exitcode 0 the command succeeded
# @exitcode 2 no command was given, or nix is missing
# @exitcode * otherwise the command's own status, or nix's when it cannot
#   build or enter the shell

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
readonly EXIT_CANNOT_RUN=2
# nix ignores a name that is not set.
readonly -a KEEP_VARS=(
  'CI'
  'GITHUB_ACTIONS'
  'GITHUB_TOKEN'
  'GIT_INDEX_FILE'
  'HOME'
  'IN_DEVSHELL'
  'NIX_SSL_CERT_FILE'
  'SHLVL'
  'SKIP'
  'TERM'
)

if (($# == 0)); then
  log::err "usage: ${0##*/} <command> [args...]"
  exit "${EXIT_CANNOT_RUN}"
fi

if [[ -n "${IN_DEVSHELL:-}" ]]; then
  exec "$@"
fi

if ! command -v 'nix' > /dev/null 2>&1; then
  log::err 'nix not found'
  exit "${EXIT_CANNOT_RUN}"
fi

# Git exports these to hooks. They would point nix's own git calls at the
# repository being committed to, whichever repo the flake is in.
unset GIT_DIR GIT_WORK_TREE
export IN_DEVSHELL=1

nix_args=(develop "${REPO_ROOT}" --ignore-environment --no-warn-dirty)
for keep_var in "${KEEP_VARS[@]}"; do
  nix_args+=(--keep "${keep_var}")
done
# With SHLVL unset or 0 and a socket on stdin, `bash -c` takes itself for a
# remote shell and reads the user's startup files, which put host directories
# on PATH. env sets it because bash lowers its own SHLVL on exec.
exec env SHLVL=1 nix "${nix_args[@]}" --command "$@"
