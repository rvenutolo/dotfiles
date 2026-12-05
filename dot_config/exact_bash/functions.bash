#!/usr/bin/env bash

# https://unix.stackexchange.com/questions/9123/is-there-a-one-liner-that-allows-me-to-create-a-directory-and-move-into-it-at-th/9124#9124
function mkcd() {
  [[ "$#" -ne 1 ]] && echo "${0##*/}: Expected exactly 1 argument" >&2 && return 2
  case "$1" in
    */.. | */../) cd -- "$1" || return 2 ;; # that doesn't make any sense unless the directory already exists
    /*/../*) (cd "${1%/../*}/.." && mkdir --parents "./${1##*/../}") && cd -- "$1" || return 2 ;;
    /*) mkdir --parents "$1" && cd "$1" || return 2 ;;
    */../*) (cd "./${1%/../*}/.." && mkdir --parents "./${1##*/../}") && cd "./$1" || return 2 ;;
    ../*) (cd .. && mkdir --parents "${1#.}") && cd "$1" || return 2 ;;
    *) mkdir --parents "./$1" && cd "./$1" || return 2 ;;
  esac
}

function mktempcd() {
  cd "$(mktemp --directory)" || return 1
}

function cl() {
  cd "$@" && eval ll
}

function fff() {
  command fff "$@"
  cd "$(cat "${XDG_CACHE_HOME:=${HOME}/.cache}/fff/.fff_d")" || return 2
}

function functions() {
  typeset -F | cut --delimiter=' ' --fields=3 | while read -r func; do
    (
      shopt -s extdebug
      declare -F "${func}"
    ) | awk '{ print $1, $3":"$2 }'
  done \
    | sed "s#${HOME}#~#g" \
    | column --table --table-columns 'FUNCTION,SOURCE' --table-truncate 1
}

function aliases() {
  PS4='+$BASH_SOURCE ' BASH_XTRACEFD=7 bash -xic ':' 7> >(
    grep --perl-regexp '^\++\S+ alias ' \
      | sed 's/^\+*//' \
      | sed --regexp-extended "s#([^\])'#\1#g" \
      | awk -F' alias ' -v OFS='‽' '{ print $2, $1 }' \
      | LC_COLLATE=C sort
  ) \
    | sed "s#${HOME}#~#g" \
    | column --separator '‽' --table --table-columns 'ALIAS,SOURCE' --table-columns-limit 2 --table-truncate 1
}

function history-commands() {
  HISTTIMEFORMAT="" history \
    | awk '{CMD[$2]++;count++;}END { for (a in CMD)print CMD[a] " " CMD[a]/count*100 "% " a;}' \
    | grep -v "./" \
    | column -c3 -s " " -t \
    | sort -nr \
    | nl
}

function ipv4_to_num() {
  IFS=. read -r a b c d <<< "$*"
  printf '%d\n' "$((a * 256 ** 3 + b * 256 ** 2 + c * 256 + d))"
}

function tmpd() {
  cd "$(mktemp --directory)" || exit
}

# @description Export AWS credentials into the current shell from aws-env-creds.
#   A function, not a script, because a child process cannot set the caller's
#   environment. The output is captured before eval so a failing aws-env-creds
#   returns its exit status instead of eval'ing nothing and returning 0.
# @arg $@ Passed through to aws-env-creds.
# @exitcode * aws-env-creds's exit status when it fails.
function aws-export-creds() {
  local creds
  creds="$(aws-env-creds "$@")" || return
  eval "${creds}"
}

# @description Refuse bare `claude` when no profile is selected, so a session
#   never starts unconfigured in ~/.claude; run clod, or `command claude` for
#   the raw binary. With CLAUDE_CONFIG_DIR set, runs the binary unchanged.
# @arg $@ Passed through to claude.
# @exitcode 1 CLAUDE_CONFIG_DIR is unset or empty.
function claude() {
  if [[ -z "${CLAUDE_CONFIG_DIR:-}" ]]; then
    printf '%s\n' "claude: use clod (or 'command claude' for the raw binary)" >&2
    return 1
  fi
  command claude "$@"
}
