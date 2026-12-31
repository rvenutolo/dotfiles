#!/usr/bin/env bash

# Set XDG default handlers for the browser, terminal, file manager, and editor.
#
# Runs on every apply (run_ prefix, not run_onchange_): the source variables
# ($BROWSER, $TERMINAL, $FILE_MANAGER, $VISUAL) are read at runtime from
# profile.sh, so a content-hash trigger on this script would miss changes to
# them. xdg-mime default is idempotent and fast, so the cost is trivial.
#
# Source variables are resolved by sourcing profile.sh in a subshell so the
# rest of this script's environment is not polluted by profile.sh side effects.
#
# A missing variable, an unmapped binary, or an absent .desktop file logs a
# WARN and skips that role; a temp file that cannot be written logs a WARN and
# skips the step that needs it. This script must never fail an apply over a
# cosmetic default.
#
# Runs with no arguments from chezmoi; --self-test runs the built-in suite
# (the xdg-defaults-self-test pre-commit hook).

if ((BASH_VERSINFO[0] < 4 || (BASH_VERSINFO[0] == 4 && BASH_VERSINFO[1] < 4))); then
  printf '%s\n' 'bash 4.4+ required' >&2
  exit 1
fi
set -Eeuo pipefail
shopt -s inherit_errexit
IFS=$'\n\t'
trap 'printf "error: line %s (exit %s): %s\n" "${LINENO}" "$?" "${BASH_COMMAND}" >&2' ERR

readonly PROFILE_SH="${HOME}/.config/profile.sh"
readonly EXIT_USAGE=2
readonly SELF_TEST_FLAG='--self-test'
# How a self-test whose scratch directory cannot be made reports it.
readonly TMP_DIR_ERROR='cannot create a temp directory for the self-test'
# Self-test fixtures: the browser .desktop id the stub home provides, and how
# log writes the INFO, WARN, and ERROR levels.
readonly FIREFOX_DESKTOP='firefox.desktop'
readonly INFO_FIELD='INFO  '
readonly WARN_FIELD='WARN  '
readonly ERROR_FIELD='ERROR '
readonly DIGITS='0123456789'
readonly LOWER='abcdefghijklmnopqrstuvwxyz'
readonly UPPER='ABCDEFGHIJKLMNOPQRSTUVWXYZ'

# MIME types to route to the chosen GUI editor.
# text/html and application/xhtml+xml belong to the browser role below.
readonly MIMES=(
  'application/javascript'
  'application/json'
  'application/toml'
  'application/x-perl'
  'application/x-php'
  'application/x-ruby'
  'application/x-shellscript'
  'application/x-yaml'
  'application/xml'
  'application/yaml'
  'text/css'
  'text/csv'
  'text/javascript'
  'text/json'
  'text/markdown'
  'text/plain'
  'text/tab-separated-values'
  'text/x-c'
  'text/x-c++hdr'
  'text/x-c++src'
  'text/x-chdr'
  'text/x-cmake'
  'text/x-csrc'
  'text/x-diff'
  'text/x-dockerfile'
  'text/x-go'
  'text/x-java'
  'text/x-java-source'
  'text/x-log'
  'text/x-makefile'
  'text/x-patch'
  'text/x-python'
  'text/x-ruby'
  'text/x-rust'
  'text/x-shellscript'
  'text/x-sql'
)

# Handlers owned by the browser role. Excludes x-scheme-handler/mailto, which
# is left to whatever the user has set.
readonly BROWSER_HANDLERS=(
  'application/xhtml+xml'
  'text/html'
  'x-scheme-handler/http'
  'x-scheme-handler/https'
)

# "Open terminal here" — Dolphin's F4, GNOME Files, xdg-terminal-exec.
readonly TERMINAL_HANDLERS=('x-scheme-handler/terminal')

readonly FILE_MANAGER_HANDLERS=('inode/directory')

# Seconds xdg-settings may run before it is treated as hung.
readonly XDG_SETTINGS_TIMEOUT_SECS=30
# timeout(1)'s exit status when it kills the command.
readonly TIMEOUT_EXIT_STATUS=124

# The XDG Base Directory spec's value for an unset XDG_DATA_DIRS.
readonly DEFAULT_DATA_DIRS='/usr/local/share:/usr/share'

# Directories searched for .desktop files, filled by set_app_dirs.
app_dirs=()

# Temp directory for command output, removed by the EXIT trap.
tmp_dir=''

# @description Write one timestamped, levelled line to stderr.
# @arg $1 level Severity label (INFO, WARN, ERROR).
# @arg $2 message Message body.
# @stderr The line.
function log() {
  local -r level="$1"
  local -r message="$2"
  local timestamp
  timestamp="$(date '+%Y-%m-%dT%H:%M:%S%z')"
  readonly timestamp
  printf '[%s] %-5s %s\n' "${timestamp}" "${level}" "${message}" >&2
}

# @description Log at INFO level.
# @arg $1 message Message body.
# @stderr The line.
function log_info() {
  local -r message="$1"
  log 'INFO' "${message}"
}

# @description Log at WARN level.
# @arg $1 message Message body.
# @stderr The line.
function log_warn() {
  local -r message="$1"
  log 'WARN' "${message}"
}

# @description Log at ERROR level.
# @arg $1 message Message body.
# @stderr The line.
function log_err() {
  local -r message="$1"
  log 'ERROR' "${message}"
}

# @description Remove the temp directory, if one was made.
# @noargs
function cleanup() {
  if [[ -n "${tmp_dir}" ]]; then
    rm --recursive --force -- "${tmp_dir}"
  fi
}

# @description Drop AppImage mount entries and empty entries from a
# colon-separated search path. An AppImage prepends its transient
# /tmp/.mount_* dir to XDG_DATA_DIRS for every child process, so an apply run
# from a terminal launched as an AppImage inherits it. That dir is the app's
# private bundle, not host state, and Ghostty's bundled mime.cache sends KDE's
# ktraderclient5 — which xdg-settings and xdg-mime query on Plasma 5 — into an
# unbounded loop. Other mime caches can trigger the same loop;
# set_browser_via_xdg_settings bounds it with a timeout.
# @arg $1 dirs Colon-separated directory list.
# @stdout The filtered list, colon-separated.
function strip_appimage_dirs() {
  local -r dirs="$1"
  local -a parts kept=()
  local dir
  local IFS=':'
  read -r -a parts <<< "${dirs}"
  for dir in "${parts[@]}"; do
    case "${dir}" in
      '' | /tmp/.mount_*) continue ;;
      *) kept+=("${dir}") ;;
    esac
  done
  printf '%s\n' "${kept[*]}"
}

# @description Read one variable's value by sourcing profile.sh in a subshell.
# @arg $1 name The variable name, e.g. BROWSER.
# @stdout The variable's value (possibly empty).
function read_var() {
  local -r name="$1"
  (
    # profile.sh is written for login shells, not for strict mode: a failing
    # command or an unset variable in it, or in a file it sources, must not
    # abort the apply.
    trap - ERR
    set +e +u
    # shellcheck source=/dev/null
    source "${PROFILE_SH}" > /dev/null 2>&1
    printf '%s\n' "${!name:-}"
  )
}

# @description Map a resolved program value to its candidate .desktop ids.
# Recognizes "flatpak run <APP_ID> [args...]" and a merged table covering
# editors, browsers, terminals, and file managers. Emits one candidate per
# line, most-preferred first; the caller picks the first that exists.
#
# The table is deliberately not data-driven: it maps a different fact than the
# preference chains do, and covers apps that are in no chain (code, codium,
# lapce). Candidate lists exist because AM/appman and the distro ship duplicate
# ids for the same binary (kitty.desktop vs kitty-AM.desktop).
# @arg $1 value The raw program value, e.g. "/usr/bin/kate --block".
# @stdout Zero or more "<id>.desktop" lines.
function desktop_for_bin() {
  local -r value="$1"
  local bin
  if [[ "${value}" == 'flatpak run '* ]]; then
    # "flatpak run <APP_ID> ..." — strip the prefix, take the first word.
    local -r rest="${value#flatpak run }"
    printf '%s.desktop\n' "${rest%% *}"
    return 0
  fi
  bin="${value%% *}" # strip args
  bin="${bin##*/}"   # strip path
  case "${bin}" in
    # editors
    'zed') printf 'dev.zed.Zed.desktop\n' ;;
    'kate') printf 'org.kde.kate.desktop\n' ;;
    'lite-xl') printf 'org.lite_xl.lite_xl.desktop\n' ;;
    'code') printf 'com.visualstudio.code.desktop\n' ;;
    'codium') printf 'com.vscodium.codium.desktop\n' ;;
    'lapce') printf 'dev.lapce.lapce.desktop\n' ;;
    'micro' | 'vim' | 'nano' | 'nvim' | 'hx') printf '%s.desktop\n' "${bin}" ;;
    # browsers
    'firefox') printf 'firefox.desktop\norg.mozilla.firefox.desktop\n' ;;
    'chromium') printf 'org.chromium.Chromium.desktop\nchromium.desktop\n' ;;
    'google-chrome') printf 'com.google.Chrome.desktop\ngoogle-chrome.desktop\n' ;;
    'zen') printf 'app.zen_browser.zen.desktop\n' ;;
    'librewolf') printf 'io.gitlab.librewolf-community.desktop\nlibrewolf.desktop\n' ;;
    'brave') printf 'com.brave.Browser.desktop\nbrave-browser.desktop\nbrave.desktop\n' ;;
    'vivaldi') printf 'com.vivaldi.Vivaldi.desktop\nvivaldi-stable.desktop\n' ;;
    'opera') printf 'com.opera.Opera.desktop\nopera.desktop\n' ;;
    # w3m and lynx are text-mode and have no desktop entry by design.
    # terminals
    'ghostty') printf 'ghostty-AM.desktop\ncom.mitchellh.ghostty.desktop\nghostty.desktop\n' ;;
    'kitty') printf 'kitty-AM.desktop\nkitty.desktop\n' ;;
    'wezterm') printf 'wezterm-AM.desktop\norg.wezfurlong.wezterm.desktop\n' ;;
    'alacritty') printf 'alacritty-AM.desktop\nAlacritty.desktop\n' ;;
    'konsole') printf 'org.kde.konsole.desktop\n' ;;
    'gnome-terminal') printf 'org.gnome.Terminal.desktop\ngnome-terminal.desktop\n' ;;
    'kgx') printf 'org.gnome.Console.desktop\nkgx.desktop\n' ;;
    'xterm') printf 'xterm.desktop\ndebian-xterm.desktop\n' ;;
    # file managers
    'dolphin') printf 'org.kde.dolphin.desktop\n' ;;
    'nautilus') printf 'org.gnome.Nautilus.desktop\n' ;;
    # ranger and other TUIs have no desktop entry by design.
    *) printf '' ;;
  esac
}

# @description Fill app_dirs with the applications directory of every XDG data
# directory. DEFAULT_DATA_DIRS is always included: profile.sh prepends to
# XDG_DATA_DIRS, so where the session leaves it unset the result can lack the
# system directories.
# @arg $1 data_home The user data directory (XDG_DATA_HOME).
# @arg $2 data_dirs Colon-separated data directories (XDG_DATA_DIRS).
# @set app_dirs The directories to search.
function set_app_dirs() {
  local -r data_home="$1"
  local -r data_dirs="$2"
  local -a parts
  local dir
  IFS=':' read -r -a parts <<< "${data_home}:${data_dirs}:${DEFAULT_DATA_DIRS}"
  app_dirs=()
  for dir in "${parts[@]}"; do
    if [[ -n "${dir}" ]]; then
      app_dirs+=("${dir}/applications")
    fi
  done
}

# @description Check whether a .desktop file exists in any directory in app_dirs.
# @arg $1 desktop Desktop file id (basename, e.g. dev.zed.Zed.desktop).
# @exitcode 0 if found, 1 if not.
function desktop_exists() {
  local -r desktop="$1"
  local dir
  for dir in "${app_dirs[@]}"; do
    [[ -f "${dir}/${desktop}" ]] && return 0
  done
  return 1
}

# @description Pick the first candidate .desktop id that exists on this host.
# @arg $1 value The raw program value.
# @stdout The winning "<id>.desktop", or nothing when no candidate exists or
# the candidate list cannot be written.
# @stderr A WARN when the candidate list cannot be written.
function resolve_desktop() {
  local -r value="$1"
  local -r candidates="${tmp_dir}/candidates"
  local candidate
  # desktop_for_bin only prints, so a failure here is the write: an
  # unwritable temp directory or a full disk.
  if ! desktop_for_bin "${value}" > "${candidates}"; then
    log_warn "cannot list .desktop candidates for '${value}': cannot write ${candidates}"
    return 0
  fi
  while IFS= read -r candidate; do
    [[ -n "${candidate}" ]] || continue
    if desktop_exists "${candidate}"; then
      printf '%s\n' "${candidate}"
      return 0
    fi
  done < "${candidates}"
}

# @description Set one program as the default handler for a list of MIME types
# or URI schemes. Every failure is non-fatal: log a WARN and return 0 without
# applying anything.
# @arg $1 role Human-readable role name, e.g. "browser".
# @arg $2 varname Source variable name, e.g. BROWSER.
# @arg $@ handlers One or more MIME types / x-scheme-handler/* entries.
# @stdout The applied "<id>.desktop" on success; nothing on any skip.
function apply_defaults() {
  local -r role="$1"
  local -r varname="$2"
  shift 2
  local -ra handlers=("$@")
  local value desktop
  value="$(read_var "${varname}")"
  if [[ -z "${value}" ]]; then
    log_warn "${role}: \$${varname} is unset after sourcing profile.sh; skipping"
    return 0
  fi
  desktop="$(resolve_desktop "${value}")"
  if [[ -z "${desktop}" ]]; then
    log_warn "${role}: no usable .desktop for '${value}'; skipping"
    return 0
  fi
  if ! xdg-mime default "${desktop}" "${handlers[@]}"; then
    log_warn "${role}: xdg-mime rejected ${desktop}; skipping"
    return 0
  fi
  log_info "${role}: set ${desktop} for ${#handlers[@]} handler(s)"
  printf '%s\n' "${desktop}"
}

# @description Set the default web browser through xdg-settings, which some
# applications consult instead of mimeapps.list. On Plasma 5 xdg-settings
# rebuilds KDE's service cache, which can loop forever on a bad mime.cache, so
# it runs under a timeout. The mime defaults are already applied by then, so
# every failure is a warning.
# @arg $1 desktop The browser's .desktop id, e.g. firefox.desktop.
# @exitcode 0 always.
function set_browser_via_xdg_settings() {
  local -r desktop="$1"
  if ! command -v 'xdg-settings' > /dev/null 2>&1; then
    return 0
  fi
  local -r hang_note='(KDE service-cache rebuild hung on a mime.cache in XDG_DATA_DIRS); mime defaults still applied'
  local status=0
  timeout "${XDG_SETTINGS_TIMEOUT_SECS}" xdg-settings set default-web-browser "${desktop}" 2> /dev/null \
    || status=$?
  case "${status}" in
    0) log_info "browser: set ${desktop} via xdg-settings" ;;
    "${TIMEOUT_EXIT_STATUS}")
      log_warn "browser: xdg-settings timed out after ${XDG_SETTINGS_TIMEOUT_SECS}s ${hang_note}"
      ;;
    *) log_warn "browser: xdg-settings rejected ${desktop}; mime defaults still applied" ;;
  esac
  return 0
}

# @description Report .desktop ids referenced by mimeapps.list that do not
# exist on this host. Report-only by design: the script runs on every apply,
# so pruning would fight any handler set in a GUI between applies, and cannot
# tell rot from an app mid-reinstall. Never modifies the file. Reads
# ${XDG_CONFIG_HOME:-${HOME}/.config}/mimeapps.list, where xdg-mime writes it.
# @noargs
# @exitcode 0 always.
function scan_stale_handlers() {
  local -r file="${XDG_CONFIG_HOME:-${HOME}/.config}/mimeapps.list"
  if [[ ! -r "${file}" ]]; then
    return 0
  fi
  local -r ids="${tmp_dir}/handler-ids"
  local id
  local -i grep_status=0
  local -i stale=0
  if ! : > "${ids}"; then
    log_warn "cannot scan ${file} for stale handlers: cannot write ${ids}"
    return 0
  fi
  grep --only-matching --extended-regexp "[${UPPER}${LOWER}${DIGITS}._+-]+\.desktop" -- "${file}" \
    > "${ids}" || grep_status=$?
  # grep exits 1 when the file names no .desktop id, which is not an error.
  if ((grep_status > 1)); then
    log_warn "cannot scan ${file} for stale handlers"
    return 0
  fi
  if ! sort --unique --output="${ids}" -- "${ids}"; then
    log_warn "cannot scan ${file} for stale handlers: cannot sort ${ids}"
    return 0
  fi
  while IFS= read -r id; do
    [[ -n "${id}" ]] || continue
    if ! desktop_exists "${id}"; then
      log_warn "stale handler in ${file}: ${id} (no .desktop found)"
      stale=$((stale + 1))
    fi
  done < "${ids}"
  if ((stale > 0)); then
    log_warn "${stale} stale handler(s); prune by hand — this script never edits ${file}"
  fi
  return 0
}

# @description Assert that a command exits 0 and its stdout equals an
# expected string.
# @arg $1 desc Human-readable case description.
# @arg $2 expected Expected stdout (may be multi-line).
# @arg $@ rest Command and arguments to run.
function assert_stdout() {
  local -r desc="$1"
  local -r expected="$2"
  shift 2
  local actual
  local -i status=0
  actual="$("$@" 2> /dev/null)" || status=$?
  if ((status == 0)) && [[ "${actual}" == "${expected}" ]]; then
    printf 'ok   %s\n' "${desc}"
    return 0
  fi
  printf 'FAIL %s\n  expected: %q\n  actual:   %q\n  exit:     %s\n' "${desc}" "${expected}" "${actual}" "${status}"
  return 1
}

# @description Build a stub home for running this script end to end: a
# profile.sh that sets every source variable, a firefox .desktop, and
# xdg-mime / xdg-settings stubs that append each call to ${dir}/calls.
# @arg $1 dir Empty directory to build in.
function make_stub_home() {
  local -r dir="$1"
  mkdir --parents -- "${dir}/home/.config" "${dir}/home/.local/share/applications" "${dir}/bin"
  printf '%s\n' 'BROWSER=firefox' 'TERMINAL=kitty' 'FILE_MANAGER=dolphin' 'VISUAL=kate' \
    > "${dir}/home/.config/profile.sh"
  : > "${dir}/home/.local/share/applications/${FIREFOX_DESKTOP}"
  local stub
  for stub in 'xdg-mime' 'xdg-settings'; do
    cat > "${dir}/bin/${stub}" << 'STUB'
#!/bin/sh
printf '%s %s\n' "${0##*/}" "$*" >> "${STUB_CALLS}"
STUB
    chmod +x -- "${dir}/bin/${stub}"
  done
}

# @description Run this script in a child process against a stub home built by
# make_stub_home, with the stubs first on PATH so nothing real is changed.
# @arg $1 dir Directory holding the stub home.
# @arg $2 script Path of this script.
# @arg $@ args Arguments for the script.
# @stdout The script's stdout.
# @stderr The script's stderr.
# @exitcode The script's exit status.
function run_script() {
  local -r dir="$1"
  local -r script="$2"
  shift 2
  # PATH puts the xdg-mime and xdg-settings stubs ahead of the real ones.
  env --unset=XDG_DATA_DIRS --unset=XDG_DATA_HOME HOME="${dir}/home" XDG_CONFIG_HOME="${dir}/home/.config" \
    STUB_CALLS="${dir}/calls" PATH="${dir}/bin:${PATH}" bash -- "${script}" "$@"
}

# @description Run scan_stale_handlers in a subshell with HOME and
# XDG_CONFIG_HOME pointed into a fixture directory.
# @arg $1 dir Directory holding home/ and config/.
# @stderr scan_stale_handlers' report.
function scan_stale_handlers_in() {
  local -r dir="$1"
  (
    HOME="${dir}/home"
    XDG_CONFIG_HOME="${dir}/config"
    scan_stale_handlers
  )
}

# @description Print the directories set_app_dirs builds, one per line.
# @arg $1 data_home The user data directory.
# @arg $2 data_dirs Colon-separated data directories.
# @stdout One directory per line.
function print_app_dirs() {
  local -r data_home="$1"
  local -r data_dirs="$2"
  local -a app_dirs=()
  set_app_dirs "${data_home}" "${data_dirs}"
  printf '%s\n' "${app_dirs[@]}"
}

# @description Report whether desktop_exists finds an id in the given data
# directories.
# @arg $1 data_home The user data directory.
# @arg $2 data_dirs Colon-separated data directories.
# @arg $3 desktop Desktop file id.
# @stdout "found" or "missing".
function desktop_exists_in() {
  local -r data_home="$1"
  local -r data_dirs="$2"
  local -r desktop="$3"
  local -a app_dirs=()
  set_app_dirs "${data_home}" "${data_dirs}"
  if desktop_exists "${desktop}"; then
    printf 'found\n'
  else
    printf 'missing\n'
  fi
}

# @description Run a command with tmp_dir pointed elsewhere.
# @arg $1 dir Directory to use as tmp_dir.
# @arg $@ command Command and arguments to run.
function with_tmp_dir() {
  local -r dir="$1"
  shift
  # bash scopes dynamically, so the command sees this local, not the global.
  local -r tmp_dir="${dir}"
  "$@"
}

# @description Run this script against a stub home built by make_stub_home and
# report a case that passes when the run exits 0 and set the stub browser.
# @arg $1 desc Case description.
# @arg $2 dir Directory holding the stub home.
# @arg $3 script Path of this script.
# @stdout One ok or FAIL line.
# @exitcode 0 if the case passed, 1 otherwise.
function expect_browser_applied() {
  local -r desc="$1"
  local -r dir="$2"
  local -r script="$3"
  local rc=0
  run_script "${dir}" "${script}" > /dev/null 2>&1 || rc=$?
  # The stub joins its arguments with spaces.
  local IFS=' '
  if ((rc == 0)) && grep --quiet --fixed-strings --line-regexp \
    -- "xdg-mime default ${FIREFOX_DESKTOP} ${BROWSER_HANDLERS[*]}" "${dir}/calls"; then
    printf 'ok   %s\n' "${desc}"
    return 0
  fi
  printf 'FAIL %s\n  exit: %s\n' "${desc}" "${rc}"
  return 1
}

# @description Run the built-in test suite and exit. No system state is
# touched: fixtures live in the temp directory.
# @noargs
# @exitcode 0 if every case passes, 1 otherwise.
function self_test() {
  local failures=0

  assert_stdout 'flatpak run form' \
    'dev.zed.Zed.desktop' \
    desktop_for_bin 'flatpak run dev.zed.Zed --wait' || failures=$((failures + 1))
  assert_stdout 'flatpak run without args' \
    'app.zen_browser.zen.desktop' \
    desktop_for_bin 'flatpak run app.zen_browser.zen' || failures=$((failures + 1))
  assert_stdout 'native bin, flatpak-second candidates' \
    "${FIREFOX_DESKTOP}
org.mozilla.firefox.desktop" \
    desktop_for_bin 'firefox' || failures=$((failures + 1))
  assert_stdout 'path-qualified bin' \
    "${FIREFOX_DESKTOP}
org.mozilla.firefox.desktop" \
    desktop_for_bin '/usr/bin/firefox' || failures=$((failures + 1))
  assert_stdout 'single candidate arm' \
    'app.zen_browser.zen.desktop' \
    desktop_for_bin 'zen' || failures=$((failures + 1))
  assert_stdout 'bin with arguments' \
    'org.kde.kate.desktop' \
    desktop_for_bin 'kate --block' || failures=$((failures + 1))
  assert_stdout 'path-qualified bin with arguments' \
    'org.kde.kate.desktop' \
    desktop_for_bin '/usr/bin/kate --block' || failures=$((failures + 1))
  assert_stdout 'multi-candidate: ghostty' \
    'ghostty-AM.desktop
com.mitchellh.ghostty.desktop
ghostty.desktop' \
    desktop_for_bin 'ghostty' || failures=$((failures + 1))
  assert_stdout 'multi-candidate: kitty' \
    'kitty-AM.desktop
kitty.desktop' \
    desktop_for_bin 'kitty' || failures=$((failures + 1))
  assert_stdout 'multi-candidate: alacritty preserves case' \
    'alacritty-AM.desktop
Alacritty.desktop' \
    desktop_for_bin 'alacritty' || failures=$((failures + 1))
  assert_stdout 'generic <bin>.desktop arm' \
    'micro.desktop' \
    desktop_for_bin 'micro' || failures=$((failures + 1))
  assert_stdout 'unknown bin yields nothing' \
    '' \
    desktop_for_bin 'definitely-not-an-app' || failures=$((failures + 1))
  assert_stdout 'TUI file manager yields nothing' \
    '' \
    desktop_for_bin 'ranger' || failures=$((failures + 1))
  assert_stdout 'browser: google-chrome' \
    'com.google.Chrome.desktop
google-chrome.desktop' \
    desktop_for_bin 'google-chrome' || failures=$((failures + 1))
  assert_stdout 'browser: brave three candidates' \
    'com.brave.Browser.desktop
brave-browser.desktop
brave.desktop' \
    desktop_for_bin 'brave' || failures=$((failures + 1))
  assert_stdout 'browser: opera' \
    'com.opera.Opera.desktop
opera.desktop' \
    desktop_for_bin 'opera' || failures=$((failures + 1))
  assert_stdout 'browser: vivaldi' \
    'com.vivaldi.Vivaldi.desktop
vivaldi-stable.desktop' \
    desktop_for_bin 'vivaldi' || failures=$((failures + 1))
  assert_stdout 'browser: librewolf' \
    'io.gitlab.librewolf-community.desktop
librewolf.desktop' \
    desktop_for_bin 'librewolf' || failures=$((failures + 1))
  assert_stdout 'browser: chromium' \
    'org.chromium.Chromium.desktop
chromium.desktop' \
    desktop_for_bin 'chromium' || failures=$((failures + 1))
  assert_stdout 'text browser w3m yields nothing' \
    '' \
    desktop_for_bin 'w3m' || failures=$((failures + 1))
  assert_stdout 'text browser lynx yields nothing' \
    '' \
    desktop_for_bin 'lynx' || failures=$((failures + 1))
  assert_stdout 'terminal: wezterm' \
    'wezterm-AM.desktop
org.wezfurlong.wezterm.desktop' \
    desktop_for_bin 'wezterm' || failures=$((failures + 1))
  assert_stdout 'terminal: konsole' \
    'org.kde.konsole.desktop' \
    desktop_for_bin 'konsole' || failures=$((failures + 1))
  assert_stdout 'terminal: gnome-terminal' \
    'org.gnome.Terminal.desktop
gnome-terminal.desktop' \
    desktop_for_bin 'gnome-terminal' || failures=$((failures + 1))
  assert_stdout 'terminal: kgx (GNOME Console)' \
    'org.gnome.Console.desktop
kgx.desktop' \
    desktop_for_bin 'kgx' || failures=$((failures + 1))
  assert_stdout 'terminal: xterm last resort' \
    'xterm.desktop
debian-xterm.desktop' \
    desktop_for_bin 'xterm' || failures=$((failures + 1))
  assert_stdout 'file manager: dolphin' \
    'org.kde.dolphin.desktop' \
    desktop_for_bin 'dolphin' || failures=$((failures + 1))
  assert_stdout 'file manager: nautilus' \
    'org.gnome.Nautilus.desktop' \
    desktop_for_bin 'nautilus' || failures=$((failures + 1))

  # set_app_dirs and desktop_exists, against fixture data directories.
  local -r data_root="${tmp_dir}/data-dirs"
  mkdir --parents -- "${data_root}/user/applications" "${data_root}/system/applications"
  : > "${data_root}/user/applications/user.desktop"
  : > "${data_root}/system/applications/system.desktop"
  assert_stdout 'app dirs: data home, then XDG_DATA_DIRS, then the spec defaults' \
    '/h/applications
/a/applications
/b/applications
/usr/local/share/applications
/usr/share/applications' \
    print_app_dirs '/h' '/a::/b:' || failures=$((failures + 1))
  assert_stdout 'app dirs: an empty XDG_DATA_DIRS leaves the data home and the spec defaults' \
    '/h/applications
/usr/local/share/applications
/usr/share/applications' \
    print_app_dirs '/h' '' || failures=$((failures + 1))
  local found_id found_expect
  for found_id in 'user.desktop' 'system.desktop' 'absent.desktop'; do
    found_expect='found'
    if [[ "${found_id}" == 'absent.desktop' ]]; then
      found_expect='missing'
    fi
    assert_stdout "desktop_exists: ${found_id} is ${found_expect}" \
      "${found_expect}" \
      desktop_exists_in "${data_root}/user" "${data_root}/system" "${found_id}" || failures=$((failures + 1))
  done

  # resolve_desktop picks the first candidate that exists.
  # shellcheck disable=SC2329 # invoked indirectly via resolve_desktop, not by name
  function desktop_exists() { [[ "$1" == 'kitty.desktop' ]]; }
  assert_stdout 'resolve_desktop skips absent candidate' \
    'kitty.desktop' \
    resolve_desktop 'kitty' || failures=$((failures + 1))
  # shellcheck disable=SC2329 # invoked indirectly via resolve_desktop, not by name
  function desktop_exists() { return 1; }
  assert_stdout 'resolve_desktop yields nothing when none exist' \
    '' \
    resolve_desktop 'kitty' || failures=$((failures + 1))
  # This removes the REAL desktop_exists, not just the stub — bash has no
  # "restore previous definition". Harmless here because every later case
  # re-stubs it, but a case appended after this point that calls
  # resolve_desktop/scan_stale_handlers without re-stubbing first will hit
  # "desktop_exists: command not found" rather than the real function.
  unset -f desktop_exists

  assert_stdout 'strip_appimage_dirs drops AppImage mount entries' \
    '/usr/local/share:/usr/share' \
    strip_appimage_dirs '/tmp/.mount_ghostXYZ/share:/usr/local/share:/tmp/.mount_other/share:/usr/share' \
    || failures=$((failures + 1))
  assert_stdout 'strip_appimage_dirs keeps a list with no mount entries' \
    '/usr/local/share:/usr/share' \
    strip_appimage_dirs '/usr/local/share:/usr/share' || failures=$((failures + 1))
  assert_stdout 'strip_appimage_dirs drops empty entries' \
    '/usr/share' \
    strip_appimage_dirs ':/usr/share::' || failures=$((failures + 1))
  assert_stdout 'strip_appimage_dirs of an empty list is empty' \
    '' \
    strip_appimage_dirs '' || failures=$((failures + 1))

  # apply_defaults short-circuits. xdg-mime is stubbed so nothing is applied.
  # The stub MUST stay silent: assert_stdout captures stdout, and apply_defaults
  # returns the applied desktop id on stdout, so any stub output corrupts it.
  # shellcheck disable=SC2329 # invoked indirectly via apply_defaults, not by name
  function xdg-mime() { return 0; }
  # shellcheck disable=SC2329 # invoked indirectly via apply_defaults, not by name
  function read_var() { printf '%s\n' "${STUB_VAR_VALUE:-}"; }
  # shellcheck disable=SC2329 # invoked indirectly via apply_defaults, not by name
  function desktop_exists() { [[ "$1" == "${FIREFOX_DESKTOP}" ]]; }

  STUB_VAR_VALUE=''
  assert_stdout 'apply_defaults skips an unset variable' \
    '' \
    apply_defaults 'browser' 'BROWSER' 'text/html' || failures=$((failures + 1))

  STUB_VAR_VALUE='definitely-not-an-app'
  assert_stdout 'apply_defaults skips an unmapped bin' \
    '' \
    apply_defaults 'browser' 'BROWSER' 'text/html' || failures=$((failures + 1))

  STUB_VAR_VALUE='chromium'
  assert_stdout 'apply_defaults skips a mapped bin with no desktop file' \
    '' \
    apply_defaults 'browser' 'BROWSER' 'text/html' || failures=$((failures + 1))

  STUB_VAR_VALUE='/usr/bin/firefox'
  assert_stdout 'apply_defaults emits the applied desktop id' \
    "${FIREFOX_DESKTOP}" \
    apply_defaults 'browser' 'BROWSER' 'text/html' || failures=$((failures + 1))

  unset -f xdg-mime read_var desktop_exists
  unset STUB_VAR_VALUE

  # scan_stale_handlers is report-only: it must never modify the file.
  local -r scan_dir="${tmp_dir}/scan"
  mkdir --parents -- "${scan_dir}/config" "${scan_dir}/home"
  local -r mimeapps="${scan_dir}/config/mimeapps.list"
  cat > "${mimeapps}" << 'FIXTURE'
[Default Applications]
text/html=alive.desktop
inode/directory=dead.desktop;
x-scheme-handler/http=alive.desktop;alsodead.desktop;
not a valid line at all
FIXTURE
  local fixture_before
  fixture_before="$(cat -- "${mimeapps}")"
  readonly fixture_before
  # shellcheck disable=SC2329 # invoked indirectly via scan_stale_handlers, not by name
  function desktop_exists() { [[ "$1" == 'alive.desktop' ]]; }
  local stale_output
  local scan_rc=0
  stale_output="$(scan_stale_handlers_in "${scan_dir}" 2>&1 > /dev/null)" || scan_rc=$?
  if ((scan_rc == 0)) && [[ "${stale_output}" == *'dead.desktop'* && "${stale_output}" == *'alsodead.desktop'*
    && "${stale_output}" != *'alive.desktop'* ]]; then
    printf 'ok   scan_stale_handlers reports only dead handlers\n'
  else
    printf 'FAIL scan_stale_handlers reports only dead handlers\n  exit: %s\n  got: %q\n' "${scan_rc}" "${stale_output}"
    failures=$((failures + 1))
  fi
  local fixture_after
  fixture_after="$(cat -- "${mimeapps}")"
  readonly fixture_after
  if [[ "${fixture_after}" == "${fixture_before}" ]]; then
    printf 'ok   scan_stale_handlers does not modify the file\n'
  else
    printf 'FAIL scan_stale_handlers modified the file\n'
    failures=$((failures + 1))
  fi
  : > "${mimeapps}"
  if scan_stale_handlers_in "${scan_dir}" 2> /dev/null; then
    printf 'ok   scan_stale_handlers tolerates an empty file\n'
  else
    printf 'FAIL scan_stale_handlers failed on an empty file\n'
    failures=$((failures + 1))
  fi
  scan_rc=0
  stale_output="$(
    # shellcheck disable=SC2329 # invoked by scan_stale_handlers, not by name
    function grep() { return 2; }
    scan_stale_handlers_in "${scan_dir}" 2>&1 > /dev/null
  )" || scan_rc=$?
  if ((scan_rc == 0)) && [[ "${stale_output}" == *"${WARN_FIELD}cannot scan ${mimeapps}"* ]]; then
    printf 'ok   scan_stale_handlers warns when grep cannot read the file\n'
  else
    printf 'FAIL scan_stale_handlers warns when grep cannot read the file\n  exit: %s\n  got: %q\n' \
      "${scan_rc}" "${stale_output}"
    failures=$((failures + 1))
  fi
  rm --force -- "${mimeapps}"
  if scan_stale_handlers_in "${scan_dir}" 2> /dev/null; then
    printf 'ok   scan_stale_handlers tolerates a missing file\n'
  else
    printf 'FAIL scan_stale_handlers failed on a missing file\n'
    failures=$((failures + 1))
  fi
  local -r xdg_dir="${tmp_dir}/xdg"
  mkdir --parents -- "${xdg_dir}/config" "${xdg_dir}/home/.config"
  printf '%s\n' '[Default Applications]' 'text/html=dead.desktop;' > "${xdg_dir}/config/mimeapps.list"
  stale_output="$(
    HOME="${xdg_dir}/home"
    XDG_CONFIG_HOME="${xdg_dir}/config"
    scan_stale_handlers 2>&1 > /dev/null
  )"
  if [[ "${stale_output}" == *'dead.desktop'* ]]; then
    printf 'ok   mimeapps.list read from XDG_CONFIG_HOME\n'
  else
    printf 'FAIL mimeapps.list read from XDG_CONFIG_HOME\n  got: %q\n' "${stale_output}"
    failures=$((failures + 1))
  fi

  # A temp directory that cannot be written skips the step that needs it.
  local -r missing_dir="${tmp_dir}/does-not-exist"
  scan_rc=0
  stale_output="$(with_tmp_dir "${missing_dir}" scan_stale_handlers_in "${xdg_dir}" 2>&1 > /dev/null)" \
    || scan_rc=$?
  if ((scan_rc == 0)) && [[ "${stale_output}" == *"${WARN_FIELD}cannot scan ${xdg_dir}/config/mimeapps.list"* ]]; then
    printf 'ok   scan_stale_handlers warns when its temp file cannot be written\n'
  else
    printf 'FAIL scan_stale_handlers warns when its temp file cannot be written\n  exit: %s\n  got: %q\n' \
      "${scan_rc}" "${stale_output}"
    failures=$((failures + 1))
  fi
  scan_rc=0
  stale_output="$(
    # shellcheck disable=SC2329 # invoked by scan_stale_handlers, not by name
    function sort() { return 1; }
    scan_stale_handlers_in "${xdg_dir}" 2>&1 > /dev/null
  )" || scan_rc=$?
  if ((scan_rc == 0)) && [[ "${stale_output}" == *"${WARN_FIELD}cannot scan ${xdg_dir}/config/mimeapps.list"* ]]; then
    printf 'ok   scan_stale_handlers warns when sort fails\n'
  else
    printf 'FAIL scan_stale_handlers warns when sort fails\n  exit: %s\n  got: %q\n' "${scan_rc}" "${stale_output}"
    failures=$((failures + 1))
  fi
  unset -f desktop_exists
  local resolve_rc=0 resolve_output
  resolve_output="$(with_tmp_dir "${missing_dir}" resolve_desktop 'kitty' 2>&1)" || resolve_rc=$?
  if ((resolve_rc == 0)) \
    && [[ "${resolve_output}" == *"${WARN_FIELD}cannot list .desktop candidates for 'kitty'"* ]]; then
    printf 'ok   resolve_desktop warns when its temp file cannot be written\n'
  else
    printf 'FAIL resolve_desktop warns when its temp file cannot be written\n  exit: %s\n  got: %q\n' \
      "${resolve_rc}" "${resolve_output}"
    failures=$((failures + 1))
  fi

  # set_browser_via_xdg_settings runs xdg-settings under timeout(1), which
  # cannot run a shell function, so each case puts a stub executable on PATH,
  # in a subshell so the change ends with the case.
  local -r stub_dir="${tmp_dir}/stubs"
  mkdir -- "${stub_dir}"
  local -r stub_path="${stub_dir}:${PATH}"
  local -a xs_cases=(
    "logs INFO on success|exit 0|${INFO_FIELD}browser: set ${FIREFOX_DESKTOP} via xdg-settings"
    "warns when xdg-settings rejects|exit 1|${WARN_FIELD}browser: xdg-settings rejected ${FIREFOX_DESKTOP}"
  )
  local xs_case xs_desc xs_body xs_expect xs_output xs_rc
  for xs_case in "${xs_cases[@]}"; do
    IFS='|' read -r xs_desc xs_body xs_expect <<< "${xs_case}"
    printf '#!/bin/sh\n%s\n' "${xs_body}" > "${stub_dir}/xdg-settings"
    chmod +x -- "${stub_dir}/xdg-settings"
    xs_rc=0
    xs_output="$(
      # PATH puts the xdg-settings stub ahead of the real one.
      PATH="${stub_path}"
      set_browser_via_xdg_settings "${FIREFOX_DESKTOP}" 2>&1
    )" || xs_rc=$?
    if ((xs_rc == 0)) && [[ "${xs_output}" == *"${xs_expect}"* ]]; then
      printf 'ok   set_browser_via_xdg_settings %s\n' "${xs_desc}"
    else
      printf 'FAIL set_browser_via_xdg_settings %s\n  exit: %s\n  got: %q\n' "${xs_desc}" "${xs_rc}" "${xs_output}"
      failures=$((failures + 1))
    fi
  done
  # A hung xdg-settings is killed by timeout(1), which then exits
  # TIMEOUT_EXIT_STATUS; the timeout stub exits with it at once.
  xs_rc=0
  xs_output="$(
    # PATH puts the xdg-settings stub ahead of the real one.
    PATH="${stub_path}"
    # shellcheck disable=SC2329 # invoked by set_browser_via_xdg_settings, not by name
    function timeout() { return "${TIMEOUT_EXIT_STATUS}"; }
    set_browser_via_xdg_settings "${FIREFOX_DESKTOP}" 2>&1
  )" || xs_rc=$?
  xs_expect="${WARN_FIELD}browser: xdg-settings timed out after ${XDG_SETTINGS_TIMEOUT_SECS}s"
  if ((xs_rc == 0)) && [[ "${xs_output}" == *"${xs_expect}"* ]]; then
    printf 'ok   timeout exit 124 logs WARN and continues\n'
  else
    printf 'FAIL timeout exit 124 logs WARN and continues\n  exit: %s\n  got: %q\n' "${xs_rc}" "${xs_output}"
    failures=$((failures + 1))
  fi
  rm --force -- "${stub_dir:?}/xdg-settings"
  xs_rc=0
  xs_output="$(
    # PATH holds only the now-empty stub directory, so xdg-settings is absent.
    PATH="${stub_dir}"
    set_browser_via_xdg_settings "${FIREFOX_DESKTOP}" 2>&1
  )" || xs_rc=$?
  if ((xs_rc == 0)) && [[ -z "${xs_output}" ]]; then
    printf 'ok   set_browser_via_xdg_settings skips when xdg-settings is absent\n'
  else
    printf 'FAIL set_browser_via_xdg_settings skips when xdg-settings is absent\n  exit: %s\n  got: %q\n' \
      "${xs_rc}" "${xs_output}"
    failures=$((failures + 1))
  fi

  # End to end through the real entry point, against a stub home.
  local script
  script="$(realpath -- "${BASH_SOURCE[0]}")"
  readonly script
  local -r e2e_dir="${tmp_dir}/e2e"
  make_stub_home "${e2e_dir}/control"
  expect_browser_applied 'no argument applies the defaults' "${e2e_dir}/control" "${script}" \
    || failures=$((failures + 1))
  make_stub_home "${e2e_dir}/bad-arg"
  local e2e_rc=0
  run_script "${e2e_dir}/bad-arg" "${script}" --selftest > /dev/null 2> "${e2e_dir}/bad-arg/stderr" || e2e_rc=$?
  local e2e_lines
  e2e_lines="$(wc --lines < "${e2e_dir}/bad-arg/stderr")"
  readonly e2e_lines
  if ((e2e_rc == EXIT_USAGE)) && [[ "${e2e_lines}" == '1' && ! -e "${e2e_dir}/bad-arg/calls" ]] \
    && grep --quiet --fixed-strings 'usage: ' -- "${e2e_dir}/bad-arg/stderr"; then
    printf 'ok   unknown argument exits 2 without applying\n'
  else
    printf 'FAIL unknown argument exits 2 without applying\n  exit: %s\n' "${e2e_rc}"
    failures=$((failures + 1))
  fi
  make_stub_home "${e2e_dir}/unbound"
  cat >> "${e2e_dir}/unbound/home/.config/profile.sh" << 'PROFILE'
: "${UNSET_IN_PROFILE}"
PROFILE
  expect_browser_applied 'unbound variable in profile.sh does not abort' "${e2e_dir}/unbound" "${script}" \
    || failures=$((failures + 1))
  make_stub_home "${e2e_dir}/failing"
  printf '%s\n' 'false' >> "${e2e_dir}/failing/home/.config/profile.sh"
  expect_browser_applied 'failing command in profile.sh does not abort' "${e2e_dir}/failing" "${script}" \
    || failures=$((failures + 1))
  make_stub_home "${e2e_dir}/data-dirs"
  # The id exists only in a directory that profile.sh adds to XDG_DATA_DIRS.
  local -r data_dirs_id='self-test.only.Browser'
  mkdir --parents -- "${e2e_dir}/data-dirs/extra/applications"
  : > "${e2e_dir}/data-dirs/extra/applications/${data_dirs_id}.desktop"
  printf '%s\n' "BROWSER='flatpak run ${data_dirs_id}'" "XDG_DATA_DIRS='${e2e_dir}/data-dirs/extra'" \
    >> "${e2e_dir}/data-dirs/home/.config/profile.sh"
  e2e_rc=0
  run_script "${e2e_dir}/data-dirs" "${script}" > /dev/null 2>&1 || e2e_rc=$?
  if ((e2e_rc == 0)) && grep --quiet --fixed-strings \
    -- "xdg-mime default ${data_dirs_id}.desktop " "${e2e_dir}/data-dirs/calls"; then
    printf 'ok   an app found only through XDG_DATA_DIRS is applied\n'
  else
    printf 'FAIL an app found only through XDG_DATA_DIRS is applied\n  exit: %s\n' "${e2e_rc}"
    failures=$((failures + 1))
  fi
  make_stub_home "${e2e_dir}/no-tmp"
  e2e_rc=0
  TMPDIR="${missing_dir}" run_script "${e2e_dir}/no-tmp" "${script}" > /dev/null 2> "${e2e_dir}/no-tmp/stderr" \
    || e2e_rc=$?
  if ((e2e_rc == 0)) && [[ ! -e "${e2e_dir}/no-tmp/calls" ]] \
    && grep --quiet --fixed-strings "${WARN_FIELD}cannot create a temp directory" -- "${e2e_dir}/no-tmp/stderr"; then
    printf 'ok   unwritable TMPDIR warns and skips without failing\n'
  else
    printf 'FAIL unwritable TMPDIR warns and skips without failing\n  exit: %s\n' "${e2e_rc}"
    failures=$((failures + 1))
  fi
  e2e_rc=0
  TMPDIR="${missing_dir}" run_script "${e2e_dir}/no-tmp" "${script}" "${SELF_TEST_FLAG}" > /dev/null \
    2> "${e2e_dir}/no-tmp/self-test.stderr" || e2e_rc=$?
  if ((e2e_rc == 1)) \
    && [[ "$(grep --count --fixed-strings -- "${ERROR_FIELD}" "${e2e_dir}/no-tmp/self-test.stderr")" == '1' ]] \
    && grep --quiet --fixed-strings -- "${ERROR_FIELD}${TMP_DIR_ERROR}" "${e2e_dir}/no-tmp/self-test.stderr" \
    && ! grep --quiet --fixed-strings -- 'error: line' "${e2e_dir}/no-tmp/self-test.stderr"; then
    printf 'ok   self-test fails with an unwritable TMPDIR with one ERROR line\n'
  else
    printf 'FAIL self-test fails with an unwritable TMPDIR with one ERROR line\n  exit: %s\n' "${e2e_rc}"
    failures=$((failures + 1))
  fi

  if ((failures > 0)); then
    printf '\n%d case(s) failed\n' "${failures}"
    exit 1
  fi
  printf '\nall cases passed\n'
  exit 0
}

# @description Exit with a usage line unless the arguments are none or exactly
# --self-test, so a mistyped flag cannot fall through to the live run.
# @arg $@ args Command-line arguments of the script.
# @stderr One usage line when an argument is not accepted.
# @exitcode 0 for no arguments or exactly --self-test, exits 2 otherwise.
function validate_args() {
  if (($# == 0)); then
    return 0
  fi
  if (($# == 1)) && [[ "$1" == "${SELF_TEST_FLAG}" ]]; then
    return 0
  fi
  log_err "usage: run_after_50-set-xdg-defaults.sh [${SELF_TEST_FLAG}]"
  exit "${EXIT_USAGE}"
}

# @description Set the XDG default handlers, or run the self-test.
# @arg $1 mode Optional --self-test.
# @exitcode 0 on success or any skip, 1 when the self-test fails or cannot run.
function main() {
  trap cleanup EXIT
  if ! tmp_dir="$(mktemp --directory)"; then
    if [[ "${1:-}" == "${SELF_TEST_FLAG}" ]]; then
      log_err "${TMP_DIR_ERROR}"
      exit 1
    fi
    log_warn 'cannot create a temp directory; skipping XDG defaults setup'
    exit 0
  fi
  if [[ "${1:-}" == "${SELF_TEST_FLAG}" ]]; then
    self_test
  fi
  if [[ ! -r "${PROFILE_SH}" ]]; then
    log_warn "${PROFILE_SH} not readable; skipping XDG defaults setup"
    exit 0
  fi
  if ! command -v 'xdg-mime' > /dev/null 2>&1; then
    log_warn 'xdg-mime not installed; skipping XDG defaults setup'
    exit 0
  fi

  if [[ -n "${XDG_DATA_DIRS:-}" ]]; then
    XDG_DATA_DIRS="$(strip_appimage_dirs "${XDG_DATA_DIRS}")"
    export XDG_DATA_DIRS
  fi
  local data_dirs
  data_dirs="$(read_var 'XDG_DATA_DIRS')"
  readonly data_dirs
  set_app_dirs "${XDG_DATA_HOME:-${HOME}/.local/share}" "${data_dirs}"

  local browser_desktop
  browser_desktop="$(apply_defaults 'browser' 'BROWSER' "${BROWSER_HANDLERS[@]}")"
  readonly browser_desktop
  if [[ -n "${browser_desktop}" ]]; then
    set_browser_via_xdg_settings "${browser_desktop}"
  fi

  apply_defaults 'terminal' 'TERMINAL' "${TERMINAL_HANDLERS[@]}" > /dev/null
  apply_defaults 'file manager' 'FILE_MANAGER' "${FILE_MANAGER_HANDLERS[@]}" > /dev/null
  apply_defaults 'editor' 'VISUAL' "${MIMES[@]}" > /dev/null

  scan_stale_handlers
}

validate_args "$@"
main "$@"
