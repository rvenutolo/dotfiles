#!/usr/bin/env bash

# @description Point core.hooksPath at the tracked .githooks/ directory in the
# repository this script lives in, so its git hooks run. Runs from the dev
# shell's shellHook in flake.nix each time the shell is entered, and prints
# nothing when the value is already right.
#
# The value is relative, which git resolves against the work tree being
# committed, so each linked worktree runs its own copy of the hooks.
# @noargs
# @stderr one line naming the change, when it makes one, or an error line
# @exitcode 0 the tracked hooks are active
# @exitcode 1 git could not write the value
# @exitcode 2 could not run: log.bash is missing, or git could not read the
#   value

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
readonly HOOKS_PATH='.githooks'
readonly EXIT_CANNOT_RUN=2
# git config's exit status when the key is not set.
readonly KEY_UNSET=1

# Inherited from a git hook, these would aim git at another repository.
unset GIT_DIR GIT_WORK_TREE

declare -i get_status=0
current="$(git -C "${REPO_ROOT}" config --local --get core.hooksPath)" || get_status=$?
if ((get_status != 0 && get_status != KEY_UNSET)); then
  log::err "cannot read core.hooksPath in ${REPO_ROOT}"
  exit "${EXIT_CANNOT_RUN}"
fi
if [[ "${current}" == "${HOOKS_PATH}" ]]; then
  exit 0
fi
git -C "${REPO_ROOT}" config --local core.hooksPath "${HOOKS_PATH}"
log::info "core.hooksPath set to ${HOOKS_PATH} (was ${current:-unset})"
