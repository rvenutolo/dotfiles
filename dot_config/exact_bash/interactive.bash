#!/usr/bin/env bash

# Sourced from bashrc.bash in interactive shells only. Bash UX: shopt,
# history, completions, prompt, aliases. Helper functions are defined at
# the top of this file and unset at the bottom.

# PATH manipulation helpers (sourced once; unset at the bottom of this
# file).
if [[ -r "${XDG_CONFIG_HOME}/path-helpers.sh" ]]; then
  # shellcheck source=/dev/null  # sourced at runtime; path not statically resolvable
  source "${XDG_CONFIG_HOME}/path-helpers.sh"
fi

# system bash config files to source
for file in '/etc/bash.bashrc' '/etc/bashrc'; do
  if [[ -r "${file}" ]]; then
    # shellcheck source=/dev/null  # sourced at runtime; path not statically resolvable
    source "${file}"
  fi
done
unset -v file

# A terminal shipped as an AppImage (e.g. Ghostty via appman) exports its
# own AppImage runtime vars into this shell. AppImage-aware programs started
# from here then believe they are that AppImage: JetBrains Toolbox's
# self-install copies "$APPIMAGE" over its own binary. An interactive shell is
# never itself an AppImage, so drop them.
unset -v APPIMAGE APPDIR ARGV0 OWD

ulimit -S -c 0 # no core dumps
set -o notify
set -o noclobber
set -o ignoreeof
unalias -a

# shopt -p | sort -k3
shopt -u assoc_expand_once
shopt -s autocd
shopt -u cdable_vars
shopt -s cdspell
shopt -s checkhash
shopt -s checkjobs
shopt -s checkwinsize
shopt -s cmdhist
shopt -u compat31
shopt -u compat32
shopt -u compat40
shopt -u compat41
shopt -u compat42
shopt -u compat43
shopt -u compat44
shopt -s complete_fullquote
shopt -s direxpand
shopt -s dirspell
shopt -s dotglob
shopt -u execfail
shopt -s expand_aliases
shopt -u extdebug
shopt -s extglob
shopt -s extquote
shopt -u failglob
shopt -s force_fignore
shopt -s globasciiranges
shopt -s globstar
shopt -u gnu_errfmt
shopt -s histappend
shopt -u histreedit
shopt -u histverify
shopt -u hostcomplete
shopt -u huponexit
shopt -u inherit_errexit
shopt -s interactive_comments
shopt -u lastpipe
shopt -u lithist
shopt -u localvar_inherit
shopt -u localvar_unset
shopt -u login_shell
shopt -u mailwarn
shopt -s nocaseglob
shopt -u nocasematch
shopt -s no_empty_cmd_completion
shopt -u nullglob
shopt -s progcomp
shopt -s progcomp_alias
shopt -s promptvars
shopt -u restricted_shell
shopt -u shift_verbose
shopt -s sourcepath
shopt -u xpg_echo

# history
export HISTCONTROL='ignorespace:ignoredups'
export HISTIGNORE='ls:ll:lla:pwd:bg:fg:history:h:exit:q:pwd:clear:cls:update:brc:dl:home:c'
export HISTSIZE='100000'
export HISTFILESIZE="${HISTSIZE}"
export HISTTIMEFORMAT='%F %T%t'
export HISTFILE="${XDG_STATE_HOME}/bash/history"
if [[ ! -d "$(dirname "${HISTFILE}")" ]]; then
  mkdir --parents "$(dirname "${HISTFILE}")"
fi

# app files to source
for file in \
  '/usr/share/doc/pkgfile/command-not-found.bash' \
  '/usr/share/fzf/key-bindings.bash' \
  "${XDG_CONFIG_HOME}/broot/launcher/bash/br"; do
  if [[ -r "${file}" ]]; then
    # shellcheck source=/dev/null  # sourced at runtime; path not statically resolvable
    source "${file}"
  fi
done
unset -v file

# SDKMAN full init. non-interactive.bash built the candidate PATH/*_HOME
# environment (including ./.sdkmanrc pins) cheaply; interactive shells also
# pay the one-time init (~150 ms) for the `sdk` function, its bash completion
# (sdkman_auto_complete), and the PROMPT_COMMAND auto-env hook
# (sdkman_auto_env) that re-applies .sdkmanrc when cd-ing between projects.
if [[ -r "${SDKMAN_DIR}/bin/sdkman-init.sh" ]]; then
  # shellcheck source=/dev/null  # sourced at runtime; path not statically resolvable
  source "${SDKMAN_DIR}/bin/sdkman-init.sh"
fi

# prefer the nix-profile bash-completion core library when present:
# XDG_DATA_DIRS (set in profile.sh.tmpl) puts "${HOME}/.nix-profile/share"
# ahead of /usr/share, so per-command completions dynamically loaded later
# (eg. chmod) come from the nix package; sourcing the mismatched /usr/share
# core library instead breaks those completions with
# "_comp_initialize: command not found"
bash_completion_main='/usr/share/bash-completion/bash_completion'
if [[ -r "${HOME}/.nix-profile/share/bash-completion/bash_completion" ]]; then
  bash_completion_main="${HOME}/.nix-profile/share/bash-completion/bash_completion"
fi

# completions to source
for file in \
  "${bash_completion_main}" \
  '/usr/share/bash/bash-completion/completions/'* \
  '/usr/share/fzf/completion.bash' \
  '/usr/share/git/completion/git-completion.bash' \
  '/usr/share/skim/completion.bash' \
  '/usr/share/the_silver_searcher/completions/ag.bashcomp.sh' \
  '/etc/bash_completion' \
  "${SDKMAN_DIR}/candidates/mvnd/current/bin/mvnd-bash-completion.bash" \
  "${SDKMAN_DIR}/candidates/springboot/current/shell-completion/bash/spring"; do
  if [[ -r "${file}" ]]; then
    # shellcheck source=/dev/null  # sourced at runtime; path not statically resolvable
    source "${file}"
  fi
done
unset -v file bash_completion_main

# my files to source
for file in \
  "${XDG_CONFIG_HOME}/bash/functions.bash" \
  "${XDG_CONFIG_HOME}/bash/aliases.bash" \
  "${XDG_CONFIG_HOME}/bash/local.bash"; do
  if [[ -r "${file}" ]]; then
    # shellcheck source=/dev/null  # sourced at runtime; path not statically resolvable
    source "${file}"
  fi
done
unset -v file

path_prepend "${SCRIPTS_DIR}/interactive"

# misc init stuff
[[ -r "${XDG_CONFIG_HOME}/dircolors" ]] && eval "$(dircolors "${XDG_CONFIG_HOME}/dircolors")"
command -v 'aws_completer' > /dev/null 2>&1 && complete -C 'aws_completer' aws
command -v 'appman' > /dev/null 2>&1 && complete -W "$(cat "${XDG_DATA_HOME}/appman/appman/list" 2> /dev/null)" appman
# carapace registers bundled completers for ~1000 commands (including chezmoi,
# just, kubectl). `complete` is last-write-wins: the lines after it deliberately
# override specific commands with the tool's own generated completion, which
# tracks the installed binary exactly. just stays on carapace — its completer
# parses the local justfile (recipe-aware), better than just's static one.
# shellcheck disable=SC1090  # completions generated at runtime; no file to follow
command -v 'carapace' > /dev/null 2>&1 && source <(carapace _carapace)
# batpipe's documented setup is `eval "$(batpipe)"`, which prints these same
# settings. Set them directly instead: batpipe detects the shell by passing its
# parent's command line to awk as a printf format, so any `%` in that command
# line makes awk print errors at shell start (upstream bat-extras, unfixed in
# v2024.08.24). Its output also pins LESSOPEN to a /nix/store path, which breaks
# open shells once garbage collection removes that build, and appends -R to LESS
# again in every nested shell.
if command -v 'batpipe' > /dev/null 2>&1; then
  export LESSOPEN='|batpipe %s'
  unset -v LESSCLOSE
  if [[ " ${LESS:-} " != *' -R '* ]]; then
    export LESS="${LESS:+${LESS} }-R"
  fi
  export BATPIPE='color'
fi
# shellcheck disable=SC1090  # completions generated at runtime; no file to follow
command -v 'kubectl' > /dev/null 2>&1 && source <(kubectl completion bash)
# shellcheck disable=SC1090  # completions generated at runtime; no file to follow
command -v 'chezmoi' > /dev/null 2>&1 && source <(chezmoi completion bash)
command -v 'zoxide' > /dev/null 2>&1 && export _ZO_DOCTOR='0' && eval "$(zoxide init bash)"

# add completions for aliases
# sourced here, rather than earlier, to make sure all aliases and bash completions have been sourced
if [[ -r "${XDG_CONFIG_HOME}/bash/complete_alias.bash" ]]; then
  # shellcheck source=/dev/null  # sourced at runtime; path not statically resolvable
  source "${XDG_CONFIG_HOME}/bash/complete_alias.bash"
  complete -F _complete_alias "${!BASH_ALIASES[@]}"
fi

# mise's hook must be installed before direnv's so direnv's `use mise` can see
# it. Non-interactive shells get the shims dir instead (non-interactive.bash);
# activate's PATH entries sort ahead of the shims, so the two do not fight.
command -v 'mise' > /dev/null 2>&1 && eval "$(mise activate bash)"
command -v 'direnv' > /dev/null 2>&1 && eval "$(direnv hook bash)"

# after fzf's key bindings, so atuin takes over Ctrl-R, and before starship,
# which must stay last
command -v 'atuin' > /dev/null 2>&1 && eval "$(atuin init bash)"

# put this last as starship_preexec() will run before every command after this
command -v 'starship' > /dev/null 2>&1 && eval "$(starship init bash)"

# clean up helper functions
path_helpers_unset
