#!/usr/bin/env bash

# @description Test suite for the tracked git hooks in .githooks/ and for
# .dev/activate-githooks.sh. Copies both into a scratch git repository beside a
# stub .dev/in-devshell.sh that records how it was called, then makes real
# commits there, so no case enters the dev shell or runs pre-commit.
# Runs from the githooks-test pre-commit hook and by hand.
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
readonly HOOKS_DIR="${REPO_ROOT}/.githooks"
readonly ACTIVATE="${SCRIPT_DIR}/activate-githooks.sh"
# The library the activation script sources from beside itself.
readonly LOG_LIB="${SCRIPT_DIR}/log.bash"
readonly EXIT_OK=0
readonly EXIT_CANNOT_RUN=2
readonly STUB_MODE='755'
readonly HOOKS_PATH='.githooks'
readonly OTHER_HOOKS_PATH='some/other/hooks'
# Tracked files the commit cases change.
readonly TRACKED='tracked.txt'
readonly SUB_TRACKED='sub/nested.txt'
readonly PRE_COMMIT_CALL='<pre-commit><run><--hook-stage><pre-commit>'
readonly COMMIT_MSG_CALL='<pre-commit><run><--hook-stage><commit-msg><--commit-msg-filename>'

# The scratch repositories take nothing from the caller's git configuration.
export GIT_CONFIG_GLOBAL='/dev/null'
export GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME='Test'
export GIT_AUTHOR_EMAIL='test@example.invalid'
export GIT_COMMITTER_NAME='Test'
export GIT_COMMITTER_EMAIL='test@example.invalid'

repo=''
status=0
err=''
calls=''
hook_dir=''
hook_index=''
hook_staged=''

# @description Write the stub wrapper into repo. It appends each call's
# arguments, bracketed, to tmp_root/calls. At the pre-commit stage it also
# writes its directory, its GIT_INDEX_FILE, and the names staged in that index
# to tmp_root/dir, index, and staged. It exits 1 at the stage STUB_FAIL_STAGE
# names. Like the real wrapper it drops GIT_DIR and GIT_WORK_TREE.
# @noargs
function write_stub_wrapper() {
  cat > "${repo}/.dev/in-devshell.sh" << STUB
#!/usr/bin/env bash
set -Eeuo pipefail
unset GIT_DIR GIT_WORK_TREE
printf '<%s>' "\$@" >> '${tmp_root}/calls'
printf '\n' >> '${tmp_root}/calls'
stage="\$4"
if [[ "\${stage}" == 'pre-commit' ]]; then
  pwd > '${tmp_root}/dir'
  printf '%s\n' "\${GIT_INDEX_FILE:-unset}" > '${tmp_root}/index'
  git diff --cached --name-only > '${tmp_root}/staged'
fi
if [[ "\${stage}" == "\${STUB_FAIL_STAGE:-}" ]]; then
  exit 1
fi
STUB
  chmod "${STUB_MODE}" -- "${repo}/.dev/in-devshell.sh"
}

# @description Print a repository's own core.hooksPath.
# @arg $1 dir repository path
# @stdout the value, or `unset`
function hooks_path_of() {
  local -r dir="$1"
  git -C "${dir}" config --local --get core.hooksPath || printf 'unset\n'
}

# @description Run repo's activation script from a directory, capturing its
# exit status and combined output into status and err.
# @arg $1 cwd directory to run it from
# @arg $@ assignments NAME=value environment for the run, after the first
# @set status, err
function run_activate() {
  local -r cwd="$1"
  shift
  status=0
  (cd -- "${cwd}" && env "$@" "${repo}/.dev/activate-githooks.sh") > "${tmp_root}/out" 2>&1 || status=$?
  err="$(< "${tmp_root}/out")"
}

# @description Run git commit from a directory, capturing its exit status and
# stderr, and what the stub wrapper recorded.
# @arg $1 cwd directory to commit from
# @arg $2 fail_stage hook stage the stub fails at, or '' for none
# @arg $@ arguments for git commit, after the first two
# @set status, err, calls, hook_dir, hook_index, hook_staged
function run_commit() {
  local -r cwd="$1"
  local -r fail_stage="$2"
  shift 2
  local record
  for record in calls dir index staged; do
    : > "${tmp_root}/${record}"
  done
  status=0
  STUB_FAIL_STAGE="${fail_stage}" git -C "${cwd}" commit --quiet --message='test: change' "$@" \
    > /dev/null 2> "${tmp_root}/stderr" || status=$?
  err="$(< "${tmp_root}/stderr")"
  calls="$(< "${tmp_root}/calls")"
  hook_dir="$(< "${tmp_root}/dir")"
  hook_index="$(< "${tmp_root}/index")"
  hook_staged="$(< "${tmp_root}/staged")"
}

# @description Append a line to a file.
# @arg $1 file path
function change() {
  local -r file="$1"
  printf 'changed\n' >> "${file}"
}

# @description Record a case that passes when two strings are equal.
# @arg $1 name case name
# @arg $2 want expected string
# @arg $3 got actual string
function expect_equal() {
  local -r name="$1"
  local -r want="$2"
  local -r got="$3"
  local ok='false'
  if [[ "${got}" == "${want}" ]]; then
    ok='true'
  fi
  suite::report "${name}" "${ok}" "want=[${want//$'\n'/ | }] got=[${got//$'\n'/ | }] status=${status} err=${err}"
}

# @description Cases for activate-githooks.sh. They leave repo's hooks active.
# @noargs
function activation_cases() {
  local -r other_repo="${tmp_root}/other"
  git init --quiet -- "${other_repo}"

  run_activate "${repo}"
  expect_equal "activation sets core.hooksPath to ${HOOKS_PATH}" "${EXIT_OK} ${HOOKS_PATH}" \
    "${status} $(hooks_path_of "${repo}")"
  run_activate "${repo}"
  expect_equal 'a second activation prints nothing' "${EXIT_OK} " "${status} ${err}"

  git -C "${repo}" config --local core.hooksPath "${OTHER_HOOKS_PATH}"
  run_activate "${repo}"
  expect_equal 'activation replaces another value' "${EXIT_OK} ${HOOKS_PATH}" "${status} $(hooks_path_of "${repo}")"
  expect_equal 'activation says which value it replaced' 'named' \
    "$([[ "${err}" == *"${OTHER_HOOKS_PATH}"* ]] && printf 'named')"

  git -C "${repo}" config --local --unset core.hooksPath
  run_activate "${other_repo}"
  expect_equal 'activation acts on its own repo' "${EXIT_OK} ${HOOKS_PATH} unset" \
    "${status} $(hooks_path_of "${repo}") $(hooks_path_of "${other_repo}")"

  git -C "${repo}" config --local --unset core.hooksPath
  run_activate "${other_repo}" "GIT_DIR=${other_repo}/.git" "GIT_WORK_TREE=${other_repo}"
  expect_equal 'activation acts on its own repo when GIT_DIR names another' "${EXIT_OK} ${HOOKS_PATH} unset" \
    "${status} $(hooks_path_of "${repo}") $(hooks_path_of "${other_repo}")"
}

# @description Cases for the hooks, through real commits in repo.
# @noargs
function commit_cases() {
  local -r worktree="${repo}/.claude/worktrees/linked"
  local head_before stage last_call

  change "${repo}/${TRACKED}"
  git -C "${repo}" add -- "${TRACKED}"
  run_commit "${repo}" ''
  expect_equal 'commit runs both hooks' \
    "${EXIT_OK}"$'\n'"${PRE_COMMIT_CALL}"$'\n'"${COMMIT_MSG_CALL}<.git/COMMIT_EDITMSG>" "${status}"$'\n'"${calls}"
  # git names the index relative to the work tree for a commit of what is staged.
  expect_equal 'a commit of staged content passes an absolute GIT_INDEX_FILE' "${repo}/.git/index" "${hook_index}"

  change "${repo}/${TRACKED}"
  run_commit "${repo}" '' --all
  expect_equal 'commit -a checks the content being committed' "${EXIT_OK} ${TRACKED}" "${status} ${hook_staged}"

  # The staged change to the other file is not part of a pathspec commit.
  change "${repo}/${TRACKED}"
  git -C "${repo}" add -- "${TRACKED}"
  change "${repo}/${SUB_TRACKED}"
  run_commit "${repo}/${SUB_TRACKED%/*}" '' -- "${SUB_TRACKED##*/}"
  expect_equal 'a pathspec commit from a subdirectory checks only that path' "${EXIT_OK} ${SUB_TRACKED}" \
    "${status} ${hook_staged}"
  expect_equal 'a pathspec commit from a subdirectory passes an absolute GIT_INDEX_FILE' "${repo}/.git/" \
    "${hook_index:0:${#repo}+6}"

  git -C "${repo}" worktree add --quiet -b linked "${worktree}"
  change "${worktree}/${TRACKED}"
  run_commit "${worktree}" '' --all
  expect_equal 'a commit in a linked worktree runs in the worktree' "${EXIT_OK} ${worktree} ${TRACKED}" \
    "${status} ${hook_dir} ${hook_staged}"

  for stage in pre-commit commit-msg; do
    change "${repo}/${TRACKED}"
    head_before="$(git -C "${repo}" rev-parse HEAD)"
    run_commit "${repo}" "${stage}" --all
    last_call="${calls##*$'\n'}"
    expect_equal "a failing ${stage} hook blocks the commit" "1 ${head_before} called" \
      "${status} $(git -C "${repo}" rev-parse HEAD) $([[ "${last_call}" == *"<${stage}>"* ]] && printf 'called')"
  done
}

# @description Run every case, print a summary, and exit non-zero on any failure.
# @noargs
function main() {
  # Git exports GIT_DIR, GIT_INDEX_FILE and friends to hooks, and this suite
  # runs as a pre-commit hook. Inherited, they make every git command on a
  # scratch repository act on the real one instead. Unset all of them first.
  local -a git_env_vars
  local git_env_var
  local scratch
  trap suite::cleanup EXIT
  if ! scratch="$(mktemp --directory)"; then
    log::err 'cannot create a temp directory'
    exit "${EXIT_CANNOT_RUN}"
  fi
  readonly scratch
  tmp_root="${scratch}"
  # Resolved, so it compares equal to the paths git resolves.
  tmp_root="$(realpath -- "${scratch}")"
  git rev-parse --local-env-vars > "${tmp_root}/git-env-vars"
  mapfile -t git_env_vars < "${tmp_root}/git-env-vars"
  for git_env_var in "${git_env_vars[@]}"; do
    unset "${git_env_var}"
  done

  repo="${tmp_root}/repo"
  git init --quiet -- "${repo}"
  mkdir --parents -- "${repo}/.dev" "${repo}/${SUB_TRACKED%/*}"
  cp --recursive -- "${HOOKS_DIR}" "${repo}/"
  cp -- "${ACTIVATE}" "${LOG_LIB}" "${repo}/.dev/"
  write_stub_wrapper
  printf 'first\n' > "${repo}/${TRACKED}"
  printf 'first\n' > "${repo}/${SUB_TRACKED}"
  # Tracked, so the linked worktree has its own copy of all of it.
  git -C "${repo}" add -- .githooks .dev "${TRACKED}" "${SUB_TRACKED}"
  git -C "${repo}" commit --quiet --message='test: fixture'

  activation_cases
  commit_cases

  printf '%d passed, %d failed\n' "${passed}" "${failed}"
  if ((failed != 0)); then
    exit 1
  fi
}

main "$@"
