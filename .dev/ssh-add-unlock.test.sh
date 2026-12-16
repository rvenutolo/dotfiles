#!/usr/bin/env bash

# @description Test suite for dot_local/bin/executable_ssh-add-unlock. Runs the
# script from the source tree with a PATH holding only stub `ssh-add`,
# `ssh-keygen`, and askpass commands plus the few real tools it needs, so no
# agent, keyring, or real key is touched. The stub ssh-add records the add it
# was asked for instead of adding anything.
# Runs from the ssh-add-unlock-test pre-commit hook and by hand.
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
readonly SUBJECT="${SCRIPT_DIR}/../dot_local/bin/executable_ssh-add-unlock"
readonly EXIT_OK=0
readonly EXIT_FAILED=1
readonly STUB_MODE='755'
# Real tools the script and the stubs' shebang need.
readonly -a REAL_TOOLS=('awk' 'bash' 'date' 'grep')
# The key's fingerprint, another key's, and ssh-keygen's listing of the key.
readonly KEY_FINGERPRINT='SHA256:keyfingerprint'
readonly OTHER_FINGERPRINT='SHA256:otherfingerprint'
readonly KEYGEN_LISTING="256 ${KEY_FINGERPRINT} user@host (ED25519)"
readonly AGENT_UNREACHABLE=2
readonly DISPLAY_VALUE=':0'
# Options for run_subject: which display variable to set, and whether the
# bare-name askpass stub is on PATH.
readonly DISPLAY_X='x11'
readonly DISPLAY_WAYLAND='wayland'
readonly DISPLAY_NONE='none'
readonly WITH_ASKPASS='askpass'
readonly WITHOUT_ASKPASS='no-askpass'

tmp_root=''
declare -i passed=0
declare -i failed=0
status=0
err=''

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

# @description Write a stub command.
# @arg $1 dir directory to write it in
# @arg $2 name command name
# @arg $3 body script body after the shebang
function write_stub() {
  local -r dir="$1"
  local -r name="$2"
  local -r body="$3"
  printf '%s\n%s\n' '#!/usr/bin/env bash' "${body}" > "${dir}/${name}"
  chmod "${STUB_MODE}" -- "${dir}/${name}"
}

# @description Run the script with a display variable, a key path, and the stub
# agent and ssh-keygen answers, and record its exit status and stderr.
# @arg $1 display DISPLAY_X, DISPLAY_WAYLAND, or DISPLAY_NONE
# @arg $2 askpass WITH_ASKPASS or WITHOUT_ASKPASS
# @arg $3 key value of PERSONAL_SSH_PRIVATE_KEY, empty for unset
# @arg $4 keygen_exit exit status of the stub ssh-keygen
# @arg $5 agent_listing what the stub ssh-add -l prints
# @arg $6 agent_exit exit status of the stub ssh-add -l
# @set status, err
function run_subject() {
  local -r display="$1"
  local -r askpass="$2"
  local -r key="$3"
  local -r keygen_exit="$4"
  local -r agent_listing="$5"
  local -r agent_exit="$6"
  local -a env_args=(
    "PATH=${tmp_root}/bin:${tmp_root}/tools"
    "HOME=${tmp_root}"
    "STUB_ADD_LOG=${tmp_root}/add.log"
    "STUB_KEYGEN_EXIT=${keygen_exit}"
    "STUB_AGENT_LISTING=${agent_listing}"
    "STUB_AGENT_EXIT=${agent_exit}"
  )
  case "${display}" in
    "${DISPLAY_X}") env_args+=("DISPLAY=${DISPLAY_VALUE}") ;;
    "${DISPLAY_WAYLAND}") env_args+=("WAYLAND_DISPLAY=wayland-1") ;;
    "${DISPLAY_NONE}") ;;
    *)
      printf 'unknown display option: %s\n' "${display}" >&2
      exit 2
      ;;
  esac
  if [[ -n "${key}" ]]; then
    env_args+=("PERSONAL_SSH_PRIVATE_KEY=${key}")
  fi
  rm --force -- "${tmp_root}/bin/ksshaskpass" "${tmp_root}/add.log"
  if [[ "${askpass}" == "${WITH_ASKPASS}" ]]; then
    write_stub "${tmp_root}/bin" 'ksshaskpass' 'printf PAYLOAD_RAN'
  fi
  status=0
  env --ignore-environment "${env_args[@]}" "${BASH}" "${SUBJECT}" < /dev/null > /dev/null \
    2> "${tmp_root}/stderr" || status=$?
  err="$(< "${tmp_root}/stderr")"
}

# @description Print the stub ssh-add's record of the add it was asked for, or
# nothing when it was not asked.
# @noargs
function add_log() {
  if [[ -f "${tmp_root}/add.log" ]]; then
    printf '%s' "$(< "${tmp_root}/add.log")"
  fi
}

# @description Run every case, print a summary, and exit non-zero on any failure.
# @noargs
function main() {
  trap cleanup EXIT
  tmp_root="$(mktemp --directory)"
  mkdir --parents -- "${tmp_root}/bin" "${tmp_root}/tools"
  local tool tool_path
  for tool in "${REAL_TOOLS[@]}"; do
    tool_path="$(command -v "${tool}")"
    ln --symbolic -- "${tool_path}" "${tmp_root}/tools/${tool}"
  done
  # shellcheck disable=SC2016 # the stub bodies expand at stub run time
  write_stub "${tmp_root}/bin" 'ssh-keygen' \
    "printf '%s\\n' '${KEYGEN_LISTING}'"$'\n''exit "${STUB_KEYGEN_EXIT}"'
  # shellcheck disable=SC2016 # the stub bodies expand at stub run time
  write_stub "${tmp_root}/bin" 'ssh-add' '
if [[ "$1" == "-l" ]]; then
  printf "%s\n" "${STUB_AGENT_LISTING}"
  exit "${STUB_AGENT_EXIT}"
fi
printf "add %s askpass=%s require=%s\n" "$*" "${SSH_ASKPASS}" "${SSH_ASKPASS_REQUIRE}" > "${STUB_ADD_LOG}"'
  local -r key="${tmp_root}/id_test"
  printf 'private key\n' > "${key}"
  local -r expected_add="add -q ${key} askpass=${tmp_root}/bin/ksshaskpass require=prefer"
  local -r other_listing="256 ${OTHER_FINGERPRINT} other (ED25519)"

  run_subject "${DISPLAY_NONE}" "${WITH_ASKPASS}" "${key}" 0 "${other_listing}" 0
  report 'no display: exits 0 silently without adding' \
    "$([[ "${status}" -eq "${EXIT_OK}" && -z "${err}" && -z "$(add_log)" ]] && printf '%s' 'true')" \
    "status=${status} err=${err} add=$(add_log)"

  run_subject "${DISPLAY_X}" "${WITH_ASKPASS}" '' 0 "${other_listing}" 0
  report 'key variable unset: exits 1 with one ERROR line' \
    "$([[ "${status}" -eq "${EXIT_FAILED}" && "${err}" == *'ERROR PERSONAL_SSH_PRIVATE_KEY is unset'*
      && "${err}" != *$'\n'* && -z "$(add_log)" ]] && printf '%s' 'true')" "status=${status} err=${err}"

  run_subject "${DISPLAY_X}" "${WITH_ASKPASS}" "${tmp_root}/missing" 0 "${other_listing}" 0
  report 'key file missing: exits 1 with one ERROR line' \
    "$([[ "${status}" -eq "${EXIT_FAILED}" && "${err}" == *"ERROR private key not found: ${tmp_root}/missing"*
      && "${err}" != *$'\n'* && -z "$(add_log)" ]] && printf '%s' 'true')" "status=${status} err=${err}"

  run_subject "${DISPLAY_X}" "${WITH_ASKPASS}" "${key}" 0 "${other_listing}"$'\n'"${KEYGEN_LISTING}" 0
  report 'key already loaded: exits 0 without adding' \
    "$([[ "${status}" -eq "${EXIT_OK}" && "${err}" == *"INFO  already loaded: ${key} (${KEY_FINGERPRINT})"*
      && -z "$(add_log)" ]] && printf '%s' 'true')" "status=${status} err=${err} add=$(add_log)"

  run_subject "${DISPLAY_X}" "${WITH_ASKPASS}" "${key}" 0 "${other_listing}" 0
  report 'key not loaded: adds the key through the askpass' \
    "$([[ "${status}" -eq "${EXIT_OK}" && "$(add_log)" == "${expected_add}" ]] && printf '%s' 'true')" \
    "status=${status} err=${err} add=$(add_log)"

  run_subject "${DISPLAY_WAYLAND}" "${WITH_ASKPASS}" "${key}" 0 "${other_listing}" 0
  report 'wayland display only: adds the key' \
    "$([[ "${status}" -eq "${EXIT_OK}" && "$(add_log)" == "${expected_add}" ]] && printf '%s' 'true')" \
    "status=${status} err=${err} add=$(add_log)"

  run_subject "${DISPLAY_X}" "${WITH_ASKPASS}" "${key}" 0 '' "${AGENT_UNREACHABLE}"
  report 'agent unreachable: adds the key' \
    "$([[ "${status}" -eq "${EXIT_OK}" && "$(add_log)" == "${expected_add}" ]] && printf '%s' 'true')" \
    "status=${status} err=${err} add=$(add_log)"

  run_subject "${DISPLAY_X}" "${WITH_ASKPASS}" "${key}" 1 "${KEYGEN_LISTING}" 0
  report 'fingerprint unreadable: adds the key' \
    "$([[ "${status}" -eq "${EXIT_OK}" && "$(add_log)" == "${expected_add}" ]] && printf '%s' 'true')" \
    "status=${status} err=${err} add=$(add_log)"

  # With no bare-name askpass on PATH, the outcome depends on which absolute
  # candidates this host has, so the expectation is read from the script's list.
  grep --extended-regexp -- "^  '/" "${SUBJECT}" > "${tmp_root}/absolute-candidates"
  local first_absolute=''
  local candidate
  while IFS="'" read -r _ candidate _; do
    if [[ -x "${candidate}" ]]; then
      first_absolute="${candidate}"
      break
    fi
  done < "${tmp_root}/absolute-candidates"
  run_subject "${DISPLAY_X}" "${WITHOUT_ASKPASS}" "${key}" 0 "${other_listing}" 0
  if [[ -n "${first_absolute}" ]]; then
    report 'no askpass on PATH: uses the first absolute candidate present' \
      "$([[ "${status}" -eq "${EXIT_OK}" && "$(add_log)" == *"askpass=${first_absolute} "* ]] && printf '%s' 'true')" \
      "status=${status} err=${err} add=$(add_log)"
  else
    report 'no askpass anywhere: exits 1 with one ERROR line' \
      "$([[ "${status}" -eq "${EXIT_FAILED}" && "${err}" == *'ERROR no askpass binary found'*
        && "${err}" != *$'\n'* && -z "$(add_log)" ]] && printf '%s' 'true')" "status=${status} err=${err}"
  fi

  printf '\n%d passed, %d failed\n' "${passed}" "${failed}"
  if ((failed > 0)); then
    exit 1
  fi
}

main "$@"
