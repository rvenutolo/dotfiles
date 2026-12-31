#!/usr/bin/env bash

# @description Lint shell files with shellcheck and shfmt. A file is a shell
# file when its first line is a bash or POSIX sh shebang; a chezmoi template
# (`*.tmpl`) is rendered first and judged by its rendered first line. chezmoi
# `symlink_` sources hold a link target, not a script, and are skipped. Under
# CI=true a template that calls the `decrypt` template function is skipped with
# a warning, because CI has no age identity to render it.
# With --format it rewrites the shell files in place with shfmt instead, and
# leaves templates alone, because shfmt cannot parse them unrendered.
# Runs with no arguments, linting the whole repository, from the lint-bash
# pre-commit hook and by hand (`just lint`, and `just fmt` for --format); file
# arguments restrict it to those.
# @arg $@ --format, and optional file paths; with no path, every git-tracked
# file is considered
# @stdout with --format, the name of each file shfmt changed
# @stderr linter output, one `lint failed: <file>` or `format failed: <file>`
# per failing file, and the warnings and errors above
# @exitcode 0 every shell file passed, or none was among the given files
# @exitcode 1 one or more files failed shellcheck or shfmt
# @exitcode 2 could not run: an unknown option, git failed, a file could not be
# read or rendered, or no shell file is tracked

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
readonly EXIT_LINT_FAILED=1
readonly EXIT_CANNOT_RUN=2
readonly SHEBANGS=('#!/usr/bin/env bash' '#!/bin/bash' '#!/usr/bin/env sh' '#!/bin/sh')
# chezmoi's decrypt template function, piped into or called at the start of an
# action; a script's own `age --decrypt` does not match.
readonly DECRYPT_CALL='(\||\{\{-?|\()\s*decrypt\b'
readonly SHFMT_ARGS=(--indent 2 --case-indent --binary-next-line --space-redirects)
readonly USAGE='usage: lint-bash.sh [--format] [file...]'

tmp_dir=''
first_line=''
declare -i failures=0
declare -i handled=0

# @description Remove the temp directory, if one was made.
# @noargs
function cleanup() {
  if [[ -n "${tmp_dir}" ]]; then
    rm --recursive --force -- "${tmp_dir}"
  fi
}

# @description Succeed when the line is one of SHEBANGS.
# @arg $1 line first line of a file
function is_shell_shebang() {
  local -r line="$1"
  local shebang
  for shebang in "${SHEBANGS[@]}"; do
    if [[ "${line}" == "${shebang}" ]]; then
      return 0
    fi
  done
  return 1
}

# @description Read the first line of a file into first_line, dropping NUL
# bytes so a binary file reads without a warning. Exits 2 when the file cannot
# be read.
# @arg $1 file path to read
function read_first_line() {
  local -r file="$1"
  first_line="$(head --lines=1 -- "${file}" | tr --delete '\000')" || {
    log::err "cannot read ${file}"
    exit "${EXIT_CANNOT_RUN}"
  }
}

# @description Run shellcheck and shfmt on one file and count a failure.
# @arg $1 name path reported to the user
# @arg $2 content path holding the content to lint: the file itself, or its
# rendered copy for a template
function lint_content() {
  local -r name="$1"
  local -r content="$2"
  local -i failed=0
  if [[ "${content}" == "${name}" ]]; then
    shellcheck -- "${name}" || failed=1
    shfmt --list "${SHFMT_ARGS[@]}" --diff -- "${name}" || failed=1
  else
    # Rendered copies go through stdin, so shfmt reports the source name.
    shellcheck - < "${content}" || failed=1
    shfmt "${SHFMT_ARGS[@]}" --filename "${name}" --diff < "${content}" || failed=1
  fi
  handled+=1
  if ((failed != 0)); then
    log::err "lint failed: ${name}"
    failures+=1
  fi
}

# @description Rewrite one shell file in place with shfmt and count a failure.
# @arg $1 file path to format
function format_file() {
  local -r file="$1"
  handled+=1
  if ! shfmt --list "${SHFMT_ARGS[@]}" --write -- "${file}"; then
    log::err "format failed: ${file}"
    failures+=1
  fi
}

# @description Lint or format one file if it is a shell file. A template is
# rendered and linted, and never formatted.
# @arg $1 file path to consider
function consider() {
  local -r file="$1"
  local -r rendered="${tmp_dir}/rendered"
  local -r render_err="${tmp_dir}/render-err"
  local -i status=0
  if [[ "${file##*/}" == symlink_* ]]; then
    return
  fi
  case "${file}" in
    *.tmpl)
      if [[ "${format}" == 'true' ]]; then
        return
      fi
      # Render only templates that mention a shebang: rendering the rest would
      # decrypt secrets and call the GitHub API for nothing.
      grep --quiet --fixed-strings "${SHEBANGS[@]/#/--regexp=}" -- "${file}" || status=$?
      case "${status}" in
        0) ;;
        1) return ;;
        *)
          log::err "cannot read ${file}"
          exit "${EXIT_CANNOT_RUN}"
          ;;
      esac
      if [[ "${CI:-}" == 'true' ]] && grep --quiet --perl-regexp "${DECRYPT_CALL}" -- "${file}"; then
        log::warn "skipped ${file}: CI has no age identity to render it"
        return
      fi
      # chezmoi's stderr is shown only on failure: a successful decrypting
      # render prints age's advisory warning, which is noise here.
      chezmoi execute-template --source "${REPO_ROOT}" < "${file}" > "${rendered}" 2> "${render_err}" || {
        cat -- "${render_err}" >&2
        log::err "cannot render ${file}"
        exit "${EXIT_CANNOT_RUN}"
      }
      read_first_line "${rendered}"
      if is_shell_shebang "${first_line}"; then
        lint_content "${file}" "${rendered}"
      fi
      ;;
    *)
      read_first_line "${file}"
      if ! is_shell_shebang "${first_line}"; then
        return
      fi
      if [[ "${format}" == 'true' ]]; then
        format_file "${file}"
      else
        lint_content "${file}" "${file}"
      fi
      ;;
  esac
}

# @description Lint or format the given files, or every git-tracked file when
# none are given, and exit with the outcome.
# @arg $@ optional file paths
function main() {
  local -a files
  local file
  trap cleanup EXIT
  tmp_dir="$(mktemp --directory)"
  if (($# > 0)); then
    files=("$@")
  else
    cd -- "${REPO_ROOT}"
    git ls-files -z > "${tmp_dir}/files" || {
      log::err 'git ls-files failed'
      exit "${EXIT_CANNOT_RUN}"
    }
    mapfile -d '' -t files < "${tmp_dir}/files"
  fi
  for file in "${files[@]}"; do
    consider "${file}"
  done
  if (($# == 0 && handled == 0)); then
    log::err 'no tracked shell file found'
    exit "${EXIT_CANNOT_RUN}"
  fi
  if ((failures != 0)); then
    exit "${EXIT_LINT_FAILED}"
  fi
}

format='false'
declare -a paths=()
for arg in "$@"; do
  case "${arg}" in
    --format) format='true' ;;
    -*)
      log::err "${USAGE}"
      exit "${EXIT_CANNOT_RUN}"
      ;;
    *) paths+=("${arg}") ;;
  esac
done
readonly format
set -- "${paths[@]}"

main "$@"
