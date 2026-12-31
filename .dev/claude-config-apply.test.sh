#!/usr/bin/env bash

# @description End-to-end test suite for the script that applies the Claude
# config, .chezmoiscripts/run_after_70-apply-claude-config.sh.tmpl. Renders it
# with a scratch HOME in place of the real one and runs it as chezmoi does,
# with a stub chezmoi, so no real clone, config, or chezmoi state is touched.
# The script's own --self-test covers its functions; this covers the paths it
# is rendered with and its main.
# Runs from the claude-config-apply-test pre-commit hook and by hand.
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
readonly TEMPLATE="${REPO_ROOT}/.chezmoiscripts/run_after_70-apply-claude-config.sh.tmpl"
# The template's home directory reference, which render replaces.
readonly HOME_DIR_REF='{{ .chezmoi.homeDir }}'
readonly EXIT_OK=0
readonly EXIT_FAILED=1
readonly EXIT_USAGE=2
readonly EXIT_CANNOT_RUN=2
readonly STUB_MODE='755'
# Where the script looks under HOME, as .chezmoidata.yaml names the paths.
readonly CLONE_REL='Projects/Personal/claude-config'
readonly CONFIG_REL='.config/chezmoi-claude/chezmoi.toml'
readonly DEST_REL='.config/claude'

case_home=''
status=0
err=''
calls=''

# @description Render the template with a case's scratch HOME into its
# script.sh. Exits EXIT_CANNOT_RUN when the result still names the real home.
# @arg $1 name case directory name
# @set case_home
function new_case() {
  local -r name="$1"
  local template_text rendered_text
  case_home="${tmp_root}/${name}/home"
  mkdir --parents -- "${case_home}"
  template_text="$(< "${TEMPLATE}")"
  readonly template_text
  if ! chezmoi execute-template --source "${REPO_ROOT}" \
    <<< "${template_text//"${HOME_DIR_REF}"/"${case_home}"}" > "${case_home}/../script.sh"; then
    log::err "cannot render ${TEMPLATE}"
    exit "${EXIT_CANNOT_RUN}"
  fi
  # The scratch home is itself under the real one when TMPDIR is, so it is
  # removed before the search.
  rendered_text="$(< "${case_home}/../script.sh")"
  readonly rendered_text
  if [[ "${rendered_text//"${case_home}"/}" == *"'${HOME}/"* ]]; then
    log::err "the rendered script names the real home directory: ${TEMPLATE}"
    exit "${EXIT_CANNOT_RUN}"
  fi
}

# @description Give the current case a clone on main, one commit behind its
# remote.
# @noargs
function make_clone() {
  local -r clone="${case_home}/${CLONE_REL}"
  local -r remote="${case_home}/../remote"
  git init --quiet --initial-branch=main -- "${remote}"
  git -C "${remote}" commit --quiet --allow-empty --message 'one'
  git clone --quiet -- "${remote}" "${clone}"
  git -C "${remote}" commit --quiet --allow-empty --message 'two'
}

# @description Run the current case's script with the stub chezmoi first on
# PATH, recording its status, stderr, and the stub's calls.
# @arg $1 fail_on chezmoi subcommand the stub fails, or empty for none
# @arg $@ args arguments for the script
# @set status, err, calls
function run_script() {
  local -r fail_on="$1"
  shift
  : > "${case_home}/../calls"
  status=0
  # PATH puts the stub ahead of the real chezmoi.
  env "HOME=${case_home}" "PATH=${tmp_root}/bin:${PATH}" "STUB_CALLS=${case_home}/../calls" \
    "STUB_FAIL_ON=${fail_on}" "${BASH}" "${case_home}/../script.sh" "$@" < /dev/null \
    > /dev/null 2> "${case_home}/../stderr" || status=$?
  err="$(< "${case_home}/../stderr")"
  calls="$(< "${case_home}/../calls")"
}

# @description Report a case that passes when the last run exited with a
# status, the stub saw exactly the wanted calls, and stderr contains a string.
# @arg $1 name case name
# @arg $2 want_status expected exit status
# @arg $3 want_calls expected stub calls, joined by newlines
# @arg $4 want_err string stderr must be one line of; empty for no output
# @stdout one ok or FAIL line
function expect() {
  local -r name="$1"
  local -r want_status="$2"
  local -r want_calls="$3"
  local -r want_err="$4"
  local ok='true'
  if ((status != want_status)) || [[ "${calls}" != "${want_calls}" || "${err}" != *"${want_err}"* ]]; then
    ok='false'
  elif [[ "${err}" == *$'\n'* || (-z "${want_err}" && -n "${err}") ]]; then
    ok='false'
  fi
  suite::report "${name}" "${ok}" "status=${status} calls=[${calls//$'\n'/; }] err=${err}"
}

# @description Run every case, print a summary, and exit non-zero on any failure.
# @noargs
function main() {
  local init_call apply_call clone
  if ! command -v 'chezmoi' > /dev/null 2>&1; then
    log::err 'chezmoi not found'
    exit "${EXIT_CANNOT_RUN}"
  fi
  if ! grep --quiet --fixed-strings -- "${HOME_DIR_REF}" "${TEMPLATE}"; then
    log::err "home directory reference not found in ${TEMPLATE}: ${HOME_DIR_REF}"
    exit "${EXIT_CANNOT_RUN}"
  fi
  trap suite::cleanup EXIT
  if ! tmp_root="$(mktemp --directory)"; then
    log::err 'cannot create a temp directory'
    exit "${EXIT_CANNOT_RUN}"
  fi
  # A git hook exports these; inherited, they would aim the fixtures' git
  # commands at the real repository.
  unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_COMMON_DIR GIT_PREFIX
  # No dependence on the user's git config (signing, identity, hooks).
  export GIT_CONFIG_GLOBAL='/dev/null' GIT_CONFIG_NOSYSTEM=1
  export GIT_AUTHOR_NAME='test' GIT_AUTHOR_EMAIL='test@example.invalid'
  export GIT_COMMITTER_NAME='test' GIT_COMMITTER_EMAIL='test@example.invalid'
  mkdir -- "${tmp_root}/bin"
  cat > "${tmp_root}/bin/chezmoi" << 'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${STUB_CALLS}"
[[ "$1" != "${STUB_FAIL_ON}" ]]
STUB
  chmod "${STUB_MODE}" -- "${tmp_root}/bin/chezmoi"

  new_case 'clone'
  make_clone
  clone="${case_home}/${CLONE_REL}"
  init_call="init --config ${case_home}/${CONFIG_REL} --config-path ${case_home}/${CONFIG_REL}"
  init_call+=" --source ${clone} --destination ${case_home}/${DEST_REL}"
  apply_call="apply --config ${case_home}/${CONFIG_REL} --source ${clone} --destination ${case_home}/${DEST_REL}"
  run_script ''
  expect 'no arguments: init then apply, with every path under HOME' "${EXIT_OK}" "${init_call}"$'\n'"${apply_call}" ''
  suite::report 'no arguments: the clone is fast-forwarded' \
    "$([[ "$(git -C "${clone}" log --max-count=1 --format=%s)" == 'two' ]] && printf '%s' 'true')" "err=${err}"
  run_script 'init'
  expect 'init fails: exits 1 with one ERROR line, apply not run' "${EXIT_FAILED}" "${init_call}" \
    'ERROR claude-config: chezmoi init failed'
  run_script 'apply'
  expect 'apply fails: exits 1 with one ERROR line' "${EXIT_FAILED}" "${init_call}"$'\n'"${apply_call}" \
    'ERROR claude-config: chezmoi apply failed'
  run_script '' --selftest
  expect 'unknown argument: exits 2 with one usage line, chezmoi not run' "${EXIT_USAGE}" '' 'ERROR usage: '

  new_case 'no-clone'
  run_script ''
  expect 'clone missing: exits 0 with one WARN line naming it, chezmoi not run' "${EXIT_OK}" '' \
    "WARN  claude-config: ${case_home}/${CLONE_REL} is missing"

  printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
  if ((failed != 0)); then
    exit 1
  fi
}

main "$@"
