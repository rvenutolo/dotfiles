#!/usr/bin/env bash

# @description Test suite for .dev/check-devshell.sh. Each case is a scratch
# git repository holding a copy of the checker, a tool list, tracked template
# files, and fake package `bin` directories, so no case needs Nix. The copy
# takes the scratch directory as its store prefix, because every directory a
# case puts on PATH is under it.
# Runs from the check-devshell-test pre-commit hook and by hand.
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
readonly CHECKER="${SCRIPT_DIR}/check-devshell.sh"
# The library the checker sources from beside itself.
readonly LOG_LIB="${SCRIPT_DIR}/log.bash"
readonly CHECKER_REL='.dev/check-devshell.sh'
readonly TOOLS_REL='.dev/required-tools'
# The checker's line the suite rewrites in each copy.
readonly PREFIX_LINE="readonly STORE_PREFIX='/nix/store/'"
readonly EXIT_OK=0
readonly EXIT_VIOLATIONS=1
readonly EXIT_CANNOT_RUN=2
readonly STUB_MODE='755'
# The entry Nix itself puts on PATH.
readonly NIX_PLACEHOLDER='/no-such-path'
readonly HOST_DIR='/host/bin'
# What the checker needs on PATH.
readonly -a REAL_TOOLS=('bash' 'date' 'dirname' 'git' 'grep' 'mktemp' 'realpath' 'rm')
readonly TEMPLATE_PATH='dot_config/app.conf.tmpl'
readonly HOST_PROGRAM='hosttool'
readonly TEMPLATE_CONTENT="{{ if lookPath \"${HOST_PROGRAM}\" }}on{{ end }}"
readonly -a TOOL_LINES=('# .dev/a.sh.' 'alpha' '' '# .dev/b.sh.' 'beta')

repo=''
# The bin directories of the case's packages, colon-separated.
bin_dirs=''
status=0
err=''

# @description Write an executable stub.
# @arg $1 path file to write
function write_executable() {
  local -r path="$1"
  mkdir --parents -- "${path%/*}"
  printf '#!/usr/bin/env bash\n' > "${path}"
  chmod "${STUB_MODE}" -- "${path}"
}

# @description Write a file into repo and stage it.
# @arg $1 path path relative to repo
# @arg $2 content file content, written with a trailing newline
function add_file() {
  local -r path="$1"
  local -r content="$2"
  mkdir --parents -- "$(dirname -- "${repo}/${path}")"
  printf '%s\n' "${content}" > "${repo}/${path}"
  git -C "${repo}" add -- "${path}"
}

# @description Replace repo's tool list.
# @arg $@ lines of the list, each newline-terminated; none for an empty file
function write_tools() {
  : > "${repo}/${TOOLS_REL}"
  if (($# > 0)); then
    printf '%s\n' "$@" > "${repo}/${TOOLS_REL}"
  fi
}

# @description Make a repository the checker passes and make it current: two
# packages providing the listed tools, and a template looking up a program
# neither provides.
# @arg $1 name directory name under tmp_root
# @set repo, bin_dirs
function new_case() {
  local -r name="$1"
  repo="${tmp_root}/${name}"
  mkdir --parents -- "${repo}/.dev"
  cp -- "${tmp_root}/checker" "${repo}/${CHECKER_REL}"
  cp -- "${LOG_LIB}" "${repo}/.dev/"
  git init --quiet -- "${repo}"
  write_tools "${TOOL_LINES[@]}"
  add_file "${TEMPLATE_PATH}" "${TEMPLATE_CONTENT}"
  write_executable "${repo}/pkg-a/bin/alpha"
  write_executable "${repo}/pkg-a/bin/unlisted"
  write_executable "${repo}/pkg-b/bin/beta"
  bin_dirs="${repo}/pkg-a/bin:${repo}/pkg-b/bin"
}

# @description Run repo's checker with its packages and the real tools on
# PATH, capturing its stderr and exit status.
# @arg $1 path_suffix text appended to PATH, or ''
# @set status, err
function run_checker() {
  local -r path_suffix="$1"
  status=0
  # Run from elsewhere: the checker finds its repository from its own path.
  (cd -- "${tmp_root}" \
    && env "PATH=${tmp_root}/tools:${bin_dirs}:${NIX_PLACEHOLDER}${path_suffix}" "DEV_SHELL_BIN_DIRS=${bin_dirs}" \
      "${repo}/${CHECKER_REL}") > /dev/null 2> "${tmp_root}/stderr" || status=$?
  err="$(< "${tmp_root}/stderr")"
}

# @description Assert the last run's status and that its stderr is exactly the
# given violation lines, once the final count line is dropped.
# @arg $1 name case name
# @arg $@ expected violation lines, in order
function expect_violations() {
  local -r name="$1"
  shift
  local want
  want="$(printf '%s\n' "$@")"
  readonly want
  local ok='false'
  if ((status == EXIT_VIOLATIONS)) && [[ "${err%$'\n'*}" == "${want}" ]]; then
    ok='true'
  fi
  suite::report "${name}" "${ok}" "status=${status} want=[${want}] err=[${err}]"
}

# @description Assert that the last run exited 2 with one error line holding a
# string.
# @arg $1 name case name
# @arg $2 needle text stderr must contain
function expect_cannot_run() {
  local -r name="$1"
  local -r needle="$2"
  local error_lines
  error_lines="$(suite::count_error_lines "${err}")"
  readonly error_lines
  local ok='false'
  if ((status == EXIT_CANNOT_RUN && error_lines == 1)) && [[ "${err}" == *"${needle}"* ]]; then
    ok='true'
  fi
  suite::report "${name}" "${ok}" "status=${status} error_lines=${error_lines} err=${err}"
}

# @description Cases where the checker compares the shell with the tool list
# and with PATH.
# @noargs
function shell_cases() {
  new_case 'matching'
  run_checker ''
  suite::report 'matching shell passes' \
    "$([[ "${status}" -eq "${EXIT_OK}" && -z "${err}" ]] && printf '%s' 'true')" "status=${status} err=${err}"

  new_case 'missing-tool'
  rm --force -- "${repo:?}/pkg-b/bin/beta"
  write_executable "${repo}/pkg-b/bin/gamma"
  write_tools "${TOOL_LINES[@]}" '# .dev/c.sh.' 'gamma'
  run_checker ''
  expect_violations 'a required tool missing from the packages fails' 'no package provides beta'
  write_executable "${tmp_root}/elsewhere/beta"
  run_checker ":${tmp_root}/elsewhere"
  expect_violations 'a required tool missing from the packages fails when it is elsewhere on PATH' \
    'no package provides beta'

  new_case 'not-executable'
  write_tools "${TOOL_LINES[@]}" '# .dev/c.sh.' 'gamma'
  : > "${repo}/pkg-b/bin/gamma"
  run_checker ''
  expect_violations 'a required tool that is not executable fails' 'no package provides gamma'

  new_case 'unlisted-package'
  write_executable "${repo}/pkg-c/bin/gamma"
  bin_dirs+=":${repo}/pkg-c/bin"
  run_checker ''
  expect_violations 'a package no entry accounts for fails' "no required tool is in ${repo}/pkg-c/bin"

  new_case 'host-dir'
  run_checker ":${HOST_DIR}"
  expect_violations 'a host directory on PATH fails' "not a Nix store directory on PATH: ${HOST_DIR}"
  run_checker ':'
  expect_violations 'an empty PATH entry, which means the working directory, fails' \
    'not a Nix store directory on PATH: (empty)'

  new_case 'python-path'
  PYTHONPATH="${tmp_root}/site-packages" run_checker ''
  expect_violations 'a set PYTHONPATH fails' "PYTHONPATH is set: ${tmp_root}/site-packages"

  new_case 'several'
  write_tools "${TOOL_LINES[@]}" '# .dev/c.sh.' 'gamma'
  write_executable "${repo}/pkg-c/bin/delta"
  bin_dirs+=":${repo}/pkg-c/bin"
  add_file "${TEMPLATE_PATH}" '{{ if lookPath "alpha" }}on{{ end }}'
  run_checker ":${HOST_DIR}"
  expect_violations 'every violation is reported' \
    'no package provides gamma' \
    "no required tool is in ${repo}/pkg-c/bin" \
    "not a Nix store directory on PATH: ${HOST_DIR}" \
    "${TEMPLATE_PATH}: lookPath finds alpha in the dev shell"
}

# @description Cases for programs that templates look up.
# @noargs
function look_path_cases() {
  local path
  new_case 'look-path'
  add_file "${TEMPLATE_PATH}" "{{ if and (lookPath \"${HOST_PROGRAM}\") (not (lookPath \"unlisted\")) }}on{{ end }}"
  run_checker ''
  expect_violations 'a lookPath name in the shell fails' "${TEMPLATE_PATH}: lookPath finds unlisted in the dev shell"

  for path in '.chezmoiignore' '.chezmoiremove' '.chezmoitemplates/partial'; do
    new_case "look-path-${path//\//-}"
    add_file "${path}" '{{ if lookPath "beta" }}x{{ end }}'
    run_checker ''
    expect_violations "a lookPath name in the shell fails in ${path}" "${path}: lookPath finds beta in the dev shell"
  done
}

# @description Cases where there is nothing to compare, so the checker must
# not pass.
# @noargs
function cannot_run_cases() {
  new_case 'no-tools'
  write_tools
  run_checker ''
  expect_cannot_run 'an empty required-tools exits 2' "no tool listed in ${repo}/${TOOLS_REL}"
  write_tools '# only a comment' ''
  run_checker ''
  expect_cannot_run 'a required-tools holding only comments exits 2' "no tool listed in ${repo}/${TOOLS_REL}"
  rm --force -- "${repo:?}/${TOOLS_REL}"
  run_checker ''
  expect_cannot_run 'a missing required-tools exits 2' "cannot read ${repo}/${TOOLS_REL}"

  new_case 'no-look-path'
  add_file "${TEMPLATE_PATH}" 'plain'
  run_checker ''
  expect_cannot_run 'no lookPath call in any template exits 2' 'no lookPath call'

  new_case 'unreadable-template'
  add_file 'gone.tmpl' 'plain'
  rm --force -- "${repo:?}/gone.tmpl"
  run_checker ''
  expect_cannot_run 'a tracked template that cannot be read exits 2' 'cannot search the templates'

  new_case 'not-git'
  rm --recursive --force -- "${repo:?}/.git"
  run_checker ''
  expect_cannot_run 'a git failure exits 2' 'git ls-files failed'

  new_case 'no-tmp'
  TMPDIR="${tmp_root}/absent" run_checker ''
  expect_cannot_run 'an unusable TMPDIR exits 2' 'cannot create a temp directory'

  new_case 'outside'
  status=0
  env --unset=DEV_SHELL_BIN_DIRS "${repo}/${CHECKER_REL}" > /dev/null 2> "${tmp_root}/stderr" || status=$?
  err="$(< "${tmp_root}/stderr")"
  expect_cannot_run 'DEV_SHELL_BIN_DIRS unset exits 2' 'DEV_SHELL_BIN_DIRS'
}

# @description Run every case, print a summary, and exit non-zero on any failure.
# @noargs
function main() {
  local -a git_env_vars
  local git_env_var scratch tool tool_path
  trap suite::cleanup EXIT
  if ! scratch="$(mktemp --directory)"; then
    log::err 'cannot create a temp directory'
    exit "${EXIT_CANNOT_RUN}"
  fi
  readonly scratch
  tmp_root="${scratch}"
  # Resolved, so it compares equal to the paths the checker resolves.
  tmp_root="$(realpath -- "${scratch}")"
  # Git exports GIT_DIR, GIT_INDEX_FILE and friends to hooks, and this suite
  # runs as a pre-commit hook. Inherited, they make every git command on a
  # scratch repository act on the real one instead.
  git rev-parse --local-env-vars > "${tmp_root}/git-env-vars"
  mapfile -t git_env_vars < "${tmp_root}/git-env-vars"
  for git_env_var in "${git_env_vars[@]}"; do
    unset "${git_env_var}"
  done
  # The caller's own value would fail every case.
  unset PYTHONPATH
  mkdir -- "${tmp_root}/tools"
  for tool in "${REAL_TOOLS[@]}"; do
    if ! tool_path="$(command -v "${tool}")"; then
      log::err "${tool} not found"
      exit "${EXIT_CANNOT_RUN}"
    fi
    ln --symbolic -- "${tool_path}" "${tmp_root}/tools/${tool}"
  done
  if ! grep --quiet --line-regexp --fixed-strings -- "${PREFIX_LINE}" "${CHECKER}"; then
    log::err "no line ${PREFIX_LINE} in ${CHECKER}"
    exit "${EXIT_CANNOT_RUN}"
  fi
  sed "s|^${PREFIX_LINE}\$|readonly STORE_PREFIX='${tmp_root}/'|" -- "${CHECKER}" > "${tmp_root}/checker"
  chmod "${STUB_MODE}" -- "${tmp_root}/checker"

  shell_cases
  look_path_cases
  cannot_run_cases

  printf '%d passed, %d failed\n' "${passed}" "${failed}"
  if ((failed != 0)); then
    exit 1
  fi
}

main "$@"
