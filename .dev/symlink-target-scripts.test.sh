#!/usr/bin/env bash

# @description Test suite for the scripts that create symlink targets:
# dot_config/exact_micro/run_onchange_create-buffer-symlink-target.tmpl and
# run_onchange_create-aws-symlink-target.tmpl. Renders each script, and the
# symlink whose target it creates, with the home directory replaced by a scratch
# HOME, then runs the script there, so nothing under the real home is created.
# Runs from the symlink-target-scripts-test pre-commit hook and by hand.
# @noargs
# @stdout one `ok` / `FAIL` line per case, then a summary
# @exitcode 0 every case passed
# @exitcode 1 one or more cases failed
# @exitcode 2 could not run: chezmoi is missing, a template lacks the home
# directory reference or does not render, or the temp directory could not be
# made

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
readonly MICRO_TEMPLATE="${REPO_ROOT}/dot_config/exact_micro/run_onchange_create-buffer-symlink-target.tmpl"
readonly MICRO_LINK="${REPO_ROOT}/dot_config/exact_micro/symlink_buffers.tmpl"
readonly AWS_TEMPLATE="${REPO_ROOT}/run_onchange_create-aws-symlink-target.tmpl"
readonly AWS_LINK="${REPO_ROOT}/symlink_dot_aws.tmpl"
readonly -a TEMPLATES=("${MICRO_TEMPLATE}" "${MICRO_LINK}" "${AWS_TEMPLATE}" "${AWS_LINK}")
# The templates' home directory reference, which render replaces.
readonly HOME_DIR_REF='{{ .chezmoi.homeDir }}'
readonly EXIT_OK=0
readonly EXIT_CANNOT_RUN=2
readonly AWS_DIR_MODE='700'
readonly LOOSE_MODE='755'
readonly STUB_MODE='755'

tmp_root=''
declare -i passed=0
declare -i failed=0
declare -i case_count=0
status=0
err=''
case_home=''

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

# @description Make a fresh scratch HOME for a case.
# @noargs
# @set case_home
function new_home() {
  case_count+=1
  case_home="${tmp_root}/home-${case_count}"
  mkdir --parents -- "${case_home}"
}

# @description Render a template with its home directory replaced by the
# case's scratch HOME.
# @arg $1 template template path
# @arg $2 out path to write the rendered script to
function render() {
  local -r template="$1"
  local -r out="$2"
  local template_text
  template_text="$(< "${template}")"
  readonly template_text
  printf '%s\n' "${template_text//"${HOME_DIR_REF}"/"${case_home}"}" > "${out}.tmpl"
  if ! chezmoi execute-template --source "${REPO_ROOT}" < "${out}.tmpl" > "${out}"; then
    log_err "cannot render ${template}"
    exit "${EXIT_CANNOT_RUN}"
  fi
}

# @description Print where a symlink template's link points under the case's
# scratch HOME.
# @arg $1 link symlink template path
function link_target() {
  local -r link="$1"
  render "${link}" "${case_home}/link"
  printf '%s' "$(< "${case_home}/link")"
}

# @description Run a script under the case's scratch HOME with an environment,
# and record its exit status and stderr.
# @arg $1 script script path
# @arg $@ env extra NAME=value environment entries (a PATH entry replaces the
#   default)
# @set status, err
function run_script() {
  local -r script="$1"
  shift
  status=0
  env --ignore-environment "PATH=${PATH}" "HOME=${case_home}" "$@" "${BASH}" "${script}" < /dev/null \
    > /dev/null 2> "${tmp_root}/stderr" || status=$?
  err="$(< "${tmp_root}/stderr")"
}

# @description Print a path's permission bits, or nothing when it is not a
# directory.
# @arg $1 path path to inspect
function dir_mode() {
  local -r path="$1"
  if [[ -d "${path}" && ! -L "${path}" ]]; then
    stat --format='%a' -- "${path}"
  fi
}

# @description Run every case, print a summary, and exit non-zero on any failure.
# @noargs
function main() {
  if ! command -v 'chezmoi' > /dev/null 2>&1; then
    log_err 'chezmoi not found'
    exit "${EXIT_CANNOT_RUN}"
  fi
  local template
  for template in "${TEMPLATES[@]}"; do
    if ! grep --quiet --fixed-strings -- "${HOME_DIR_REF}" "${template}"; then
      log_err "home directory reference not found in ${template}: ${HOME_DIR_REF}"
      exit "${EXIT_CANNOT_RUN}"
    fi
  done
  trap cleanup EXIT
  if ! tmp_root="$(mktemp --directory)"; then
    log_err 'cannot create a temp directory'
    exit "${EXIT_CANNOT_RUN}"
  fi
  # A umask that leaves new directories group- and world-readable, so the
  # mode cases do not depend on the caller's umask.
  umask 022
  mkdir --parents -- "${tmp_root}/no-chmod"
  printf '%s\n' '#!/usr/bin/env bash' ':' > "${tmp_root}/no-chmod/chmod"
  chmod "${STUB_MODE}" -- "${tmp_root}/no-chmod/chmod"
  local target

  new_home
  target="$(link_target "${MICRO_LINK}")"
  render "${MICRO_TEMPLATE}" "${case_home}/micro.sh"
  run_script "${case_home}/micro.sh"
  report 'micro: creates the directory the buffers link points at' \
    "$([[ "${status}" -eq "${EXIT_OK}" && -z "${err}" && -d "${target}" ]] && printf '%s' 'true')" \
    "status=${status} target=${target} err=${err}"
  run_script "${case_home}/micro.sh"
  report 'micro: a second run succeeds' "$([[ "${status}" -eq "${EXIT_OK}" ]] && printf '%s' 'true')" \
    "status=${status} err=${err}"

  new_home
  target="$(link_target "${MICRO_LINK}")"
  render "${MICRO_TEMPLATE}" "${case_home}/micro.sh"
  run_script "${case_home}/micro.sh" "XDG_STATE_HOME=${case_home}/elsewhere"
  report 'micro: creates the directory the link points at, whatever XDG_STATE_HOME says' \
    "$([[ "${status}" -eq "${EXIT_OK}" && -d "${target}" && ! -e "${case_home}/elsewhere" ]] && printf '%s' 'true')" \
    "status=${status} target=${target} err=${err}"

  new_home
  target="$(link_target "${AWS_LINK}")"
  render "${AWS_TEMPLATE}" "${case_home}/aws.sh"
  run_script "${case_home}/aws.sh"
  report "aws: creates the directory the link points at with mode ${AWS_DIR_MODE}" \
    "$([[ "${status}" -eq "${EXIT_OK}" && -z "${err}" && "$(dir_mode "${target}")" == "${AWS_DIR_MODE}" ]] \
      && printf '%s' 'true')" "status=${status} target=${target} mode=$(dir_mode "${target}") err=${err}"

  new_home
  target="$(link_target "${AWS_LINK}")"
  render "${AWS_TEMPLATE}" "${case_home}/aws.sh"
  run_script "${case_home}/aws.sh" "PATH=${tmp_root}/no-chmod:${PATH}"
  report "aws: a new directory is mode ${AWS_DIR_MODE} from creation, without chmod" \
    "$([[ "${status}" -eq "${EXIT_OK}" && "$(dir_mode "${target}")" == "${AWS_DIR_MODE}" ]] && printf '%s' 'true')" \
    "status=${status} target=${target} mode=$(dir_mode "${target}") err=${err}"

  new_home
  target="$(link_target "${AWS_LINK}")"
  mkdir --parents -- "$(dirname -- "${target}")"
  mkdir --mode="${LOOSE_MODE}" -- "${target}"
  render "${AWS_TEMPLATE}" "${case_home}/aws.sh"
  run_script "${case_home}/aws.sh"
  report "aws: tightens an existing directory to mode ${AWS_DIR_MODE}" \
    "$([[ "${status}" -eq "${EXIT_OK}" && "$(dir_mode "${target}")" == "${AWS_DIR_MODE}" ]] && printf '%s' 'true')" \
    "status=${status} target=${target} mode=$(dir_mode "${target}") err=${err}"

  printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
  if ((failed > 0)); then
    exit 1
  fi
}

main "$@"
