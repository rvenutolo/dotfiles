#!/usr/bin/env bash

# @description Test suite for dot_local/bin/executable_chezmoi-claude. Runs the
# wrapper from the source tree against a stub `chezmoi` that prints PAYLOAD_RAN
# followed by its arguments, so the real chezmoi is never invoked and the
# wrapper's refusal to run without its config file is observable: a real
# `chezmoi --config <missing file>` would silently fall back to the default
# dotfiles source and $HOME.
# Runs from the chezmoi-claude-test pre-commit hook and by hand.
# @noargs
# @stdout one `ok` / `FAIL` line per case, then a summary
# @exitcode 0 every case passed
# @exitcode 1 one or more cases failed

if ((BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4))); then
  printf '%s\n' 'bash 4.4+ required' >&2
  exit 1
fi
set -Eeuo pipefail
shopt -s inherit_errexit
IFS=$'\n\t'
trap 'printf "error: line %s (exit %s): %s\n" "${LINENO}" "$?" "${BASH_COMMAND}" >&2' ERR

SCRIPT_PATH="$(realpath -- "${BASH_SOURCE[0]}")"
readonly SCRIPT_PATH
SCRIPT_DIR="$(dirname -- "${SCRIPT_PATH}")"
readonly SCRIPT_DIR
readonly WRAPPER="${SCRIPT_DIR}/../dot_local/bin/executable_chezmoi-claude"
readonly MARKER='PAYLOAD_RAN'
readonly EXIT_OK=0
# run_wrapper's value for leaving XDG_CONFIG_HOME unset.
readonly XDG_UNSET='-'
readonly STUB_ECHO='echo'
readonly STUB_COUNT='count'
readonly STUB_MODE='755'
readonly CONFIG_REL='chezmoi-claude/chezmoi.toml'

tmp_root=''
declare -i passed=0
declare -i failed=0
out=''
err=''
status=0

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
# @arg $2 verdict 0 for pass, anything else for fail
# @arg $3 detail context printed on failure
function report() {
  local -r name="$1"
  local -r verdict="$2"
  local -r detail="$3"
  if [[ "${verdict}" == '0' ]]; then
    passed+=1
    printf 'ok   %s\n' "${name}"
  else
    failed+=1
    printf 'FAIL %s\n' "${name}"
    printf '     %s\n' "${detail}"
  fi
}

# @description Run the wrapper with a scratch environment, capturing stdout,
# stderr and exit status into out, err and status.
# @arg $1 xdg value for XDG_CONFIG_HOME; XDG_UNSET leaves it unset, empty sets
# it empty
# @arg $2 home value for HOME
# @arg $@ arguments for the wrapper
function run_wrapper() {
  local -r xdg="$1"
  local -r home="$2"
  shift 2
  local -a env_args=("HOME=${home}" "PATH=${tmp_root}/bin:${PATH}")
  if [[ "${xdg}" != "${XDG_UNSET}" ]]; then
    env_args+=("XDG_CONFIG_HOME=${xdg}")
  fi
  status=0
  env --unset=XDG_CONFIG_HOME "${env_args[@]}" "${WRAPPER}" "$@" \
    > "${tmp_root}/stdout" 2> "${tmp_root}/stderr" || status=$?
  out="$(< "${tmp_root}/stdout")"
  err="$(< "${tmp_root}/stderr")"
}

# @description Create a config file at the given XDG base.
# @arg $1 xdg XDG_CONFIG_HOME-style base directory
function make_config() {
  local -r xdg="$1"
  mkdir --parents -- "${xdg}/${CONFIG_REL%/*}"
  : > "${xdg}/${CONFIG_REL}"
}

# @description Install the stub chezmoi. STUB_ECHO prints PAYLOAD_RAN and the
# arguments, exiting with STUB_EXIT (default 0); STUB_COUNT prints the argument
# count. Exits 1 on any other mode.
# @arg $1 mode STUB_ECHO or STUB_COUNT
function write_stub() {
  local -r mode="$1"
  case "${mode}" in
    "${STUB_ECHO}")
      cat > "${tmp_root}/bin/chezmoi" << 'STUB'
#!/usr/bin/env bash
printf 'PAYLOAD_RAN'
printf ' %s' "$@"
printf '\n'
exit "${STUB_EXIT:-0}"
STUB
      ;;
    "${STUB_COUNT}")
      cat > "${tmp_root}/bin/chezmoi" << 'STUB'
#!/usr/bin/env bash
printf '%s\n' "$#"
STUB
      ;;
    *)
      log_err "write_stub: unknown mode: ${mode}"
      exit 1
      ;;
  esac
  chmod "${STUB_MODE}" -- "${tmp_root}/bin/chezmoi"
}

# @description Run every case, print a summary, and exit non-zero on any failure.
# @noargs
function main() {
  trap cleanup EXIT
  tmp_root="$(mktemp --directory)"
  mkdir --parents -- "${tmp_root}/bin"
  write_stub "${STUB_ECHO}"
  # The argument count the pass-through case expects: --config, the file,
  # edit, 'a b', and --flag.
  local -r want_argc=5
  local -r stub_status=7

  local xdg="${tmp_root}/absent/xdg"
  local config

  # 1. absent config: refuse, name the file, never reach chezmoi
  run_wrapper "${xdg}" "${tmp_root}/home" diff
  config="${xdg}/${CONFIG_REL}"
  if ((status != EXIT_OK)) && [[ "${err}" == *"${config}"* ]] && [[ "${out}${err}" != *"${MARKER}"* ]]; then
    report 'absent config refuses and names the file' 0 ''
  else
    report 'absent config refuses and names the file' 1 "status=${status} out=${out} err=${err}"
  fi

  # 2. present config: exact argv
  xdg="${tmp_root}/present/xdg"
  make_config "${xdg}"
  config="${xdg}/${CONFIG_REL}"
  run_wrapper "${xdg}" "${tmp_root}/home" diff
  if ((status == EXIT_OK)) && [[ "${out}" == "${MARKER} --config ${config} diff" ]]; then
    report 'present config runs chezmoi --config <file> diff' 0 ''
  else
    report 'present config runs chezmoi --config <file> diff' 1 "status=${status} out=${out}"
  fi

  # 3. arguments pass through unchanged
  run_wrapper "${xdg}" "${tmp_root}/home" edit 'a b' --flag
  if [[ "${out}" == "${MARKER} --config ${config} edit a b --flag" ]]; then
    # The stub joins with spaces; check the argument count separately so
    # "a b" is proven to be one argument.
    write_stub "${STUB_COUNT}"
    run_wrapper "${xdg}" "${tmp_root}/home" edit 'a b' --flag
    write_stub "${STUB_ECHO}"
    if [[ "${out}" == "${want_argc}" ]]; then
      report 'arguments with spaces pass through unchanged' 0 ''
    else
      report 'arguments with spaces pass through unchanged' 1 "argc=${out}, want ${want_argc}"
    fi
  else
    report 'arguments with spaces pass through unchanged' 1 "out=${out}"
  fi

  # 3b. no arguments: only --config <file>
  run_wrapper "${xdg}" "${tmp_root}/home"
  if ((status == EXIT_OK)) && [[ "${out}" == "${MARKER} --config ${config}" ]]; then
    report 'zero arguments pass only --config <file>' 0 ''
  else
    report 'zero arguments pass only --config <file>' 1 "status=${status} out=${out}"
  fi

  # 4. non-zero status propagates
  STUB_EXIT="${stub_status}" run_wrapper "${xdg}" "${tmp_root}/home" verify
  if ((status == stub_status)); then
    report 'chezmoi exit status propagates' 0 ''
  else
    report 'chezmoi exit status propagates' 1 "status=${status}, want ${stub_status}"
  fi

  # 5. XDG_CONFIG_HOME unset: falls back to $HOME/.config
  local -r home="${tmp_root}/fallback-home"
  make_config "${home}/.config"
  run_wrapper "${XDG_UNSET}" "${home}" diff
  if ((status == EXIT_OK)) && [[ "${out}" == "${MARKER} --config ${home}/.config/${CONFIG_REL} diff" ]]; then
    report 'unset XDG_CONFIG_HOME falls back to HOME/.config' 0 ''
  else
    report 'unset XDG_CONFIG_HOME falls back to HOME/.config' 1 "status=${status} out=${out} err=${err}"
  fi

  # 6. XDG_CONFIG_HOME set but empty: also falls back to $HOME/.config
  run_wrapper '' "${home}" diff
  if ((status == EXIT_OK)) && [[ "${out}" == "${MARKER} --config ${home}/.config/${CONFIG_REL} diff" ]]; then
    report 'empty XDG_CONFIG_HOME falls back to HOME/.config' 0 ''
  else
    report 'empty XDG_CONFIG_HOME falls back to HOME/.config' 1 "status=${status} out=${out} err=${err}"
  fi

  printf '%d passed, %d failed\n' "${passed}" "${failed}"
  if ((failed != 0)); then
    exit 1
  fi
}

main "$@"
