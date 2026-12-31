# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Repository Purpose

Personal dotfiles managed by [chezmoi](https://www.chezmoi.io/). The working tree at `${XDG_DATA_HOME}/chezmoi` (i.e. `~/.local/share/chezmoi`) is chezmoi's *source state*; running `chezmoi apply` materializes it into `${HOME}` (and a few system paths) on the target machine.

Diagrams of the data flow, bootstrap sequence, and state boundaries:
`docs/ARCHITECTURE.md`.

## Access Path

User normally accesses this repo via `${DOTFILES_DIR}`, which is a symlink to `${XDG_DATA_HOME}/chezmoi`. Both paths resolve to the same source tree — use either. Prefer `${DOTFILES_DIR}` in user-facing references; resolve to the real path only when a tool requires a canonical location.

## Chezmoi Source-State Conventions

Filenames in this repo are not literal paths — they encode target-state metadata. Understand the prefixes before editing or adding files:

- `dot_foo` → `~/.foo` (leading dot in target)
- `private_foo` → mode `0600` (or `0700` for dirs)
- `exact_foo/` → directory contents managed exactly: on apply, chezmoi removes
  every entry directly inside that directory that it does not manage — **files and
  subdirectories alike**, and an unmanaged subdirectory is removed with its entire
  tree. What does *not* recurse is the `exact_` property itself: a managed
  subdirectory is not exact unless it carries its own `exact_` prefix, so strays
  inside it survive. Consequence: never mark a directory `exact_` when the app
  writes its own state beside the managed config (`~/.config/helix/runtime` is
  1.7 GB of compiled grammars). To get both — strays cleaned at the top
  level, a state directory left alone — add that state directory to the source tree
  as a managed-but-not-exact directory: `exact_foo/bar/.keep`. Managing `bar` stops
  `exact_foo` from removing it, and `bar` carries no `exact_` prefix of its own, so
  its contents are untouched. Source entries starting with `.` are never applied,
  so the `.keep` writes nothing to the target — it exists only so git can carry an
  otherwise-empty directory. `exact_helix/runtime/.keep` is the live instance
- `exact_` dirs currently in use for app-state directories: `exact_helix/runtime`,
  `exact_direnv/lib`, `exact_docker/private_buildx`, `exact_lapce-stable/db`,
  `exact_lite-xl/{fonts,ws}` — each a `.keep` dir per the rule above. Loose
  app-written *files* cannot use `.keep`; they are listed in `.chezmoiignore`
  instead (docker token seeds, lite-xl `session.lua` / `user_settings.lua`), which
  also protects them from `exact_` removal. Two traps: a `.keep` dir must not
  collide with a `.chezmoiexternal.toml.tmpl` target — externals already count as
  managed, and doubling up makes chezmoi refuse the path with "inconsistent state"
  (this is why `exact_lite-xl` has no `colors/.keep`; `colors`, `libraries/widget`
  and `plugins` are externals) — and a `.keep` dir defaults to mode 0755, so a
  target the app created 0700 needs `private_` to avoid being loosened.
- `symlink_foo` → target is a symlink; file contents are the link target
- `encrypted_foo` → decrypted on apply via age (key at `~/.keys/age.key`)
- `*.tmpl` → Go-template rendered with chezmoi data (host facts, `is_personal`, `is_work`, etc.)
- `run_once_before_NN-*.sh` / `run_once_after_NN-*.sh` → chezmoi script hooks, ordered by `NN`. Re-run only when script content hash changes — not on every apply. Sibling forms: `run_onchange_*` (re-run when content changes, no once-guard), `run_*` (every apply)
- `remove_dot_foo` → ensures `~/.foo` does NOT exist on target

Prefixes compose: `private_dot_ssh`, `encrypted_private_profile-local-personal.sh.age`, `symlink_dot_profile-local.tmpl`, etc. When renaming or moving a managed file, the prefix(es) must be preserved or the target-state semantics change.

## Host-Specific Templating

`.chezmoi.toml.tmpl` derives boolean facts from `chezmoi.hostname`:

- `redstar` / `bluestar` → `is_personal = true`
- `silverstar` → `is_work = true`
- anything else → `is_server = true`

`is_desktop` / `is_laptop` / `is_wtf` / `is_io` are also exposed. Templates in this repo gate config blocks on these flags — do not hardcode hostnames in new content; reuse the booleans from `.chezmoi.toml.tmpl` data.

`is_arch` / `is_debian` / `is_fedora` are derived from
`.chezmoi.osRelease.id` + `.idLike`, so derivatives count (Ubuntu →
`is_debian`, EndeavourOS → `is_arch`). Like all `[data]` flags they are
baked at `chezmoi init` time — hosts must re-init to pick up changes.

`is_ci` is also derived (from the runtime `CI` env var, true when `chezmoi init` runs under GitHub Actions) and is used in `.chezmoiignore` to skip decrypt-dependent targets that CI has no age identity to render.

### Multiple hosts and desktops

These dotfiles and their set-up automation run on every Linux distribution and
desktop in use (KDE, GNOME, Hyprland, Niri). A change must work on each:

- When a script or config does something one distro or desktop does
  differently, port its intent to each target instead of dropping it where it
  does not apply as written.
- Install an app's config on every host, whether or not the app is installed
  there. Gate a file in `.chezmoiignore` on `lookPath` only when it does
  something by itself while the app is missing, such as a `.desktop` launcher
  that would show a broken menu entry; the `hx` and `nano` launcher entries are
  the instances. `.chezmoiignore` matches target paths (`.local/...`), not
  source paths (`dot_local/...`).

## Standard Env Vars

Canonical source of truth: `.chezmoidata.yaml` (hostnames, paths, git repo list, editor/pager/browser/terminal chains, age public key, weather city). Chezmoi loads this automatically; values are available in any `.tmpl` as `.hostnames.*`, `.paths.*`, `.editors.*`, `.pagers`, `.browsers`, `.terminals`, `.age.*`, `.weather.*`.

Shell consumers get the same values via `dot_config/profile.sh.tmpl`, which renders `export FOO=...` lines from `.chezmoidata.yaml` and lands at `${XDG_CONFIG_HOME}/profile.sh` on target. Both shell and chezmoi templates therefore share one source — no need to source profile.sh before `chezmoi init` on a fresh machine.

Paths in `.chezmoidata.yaml` are home-relative (no leading slash). Join with `.chezmoi.homeDir` when an absolute path is needed.

The `EDITOR` / `VISUAL` / `PAGER` / `BROWSER` / `TERMINAL` **preference
chains** live in `.chezmoidata.yaml` (`editors.text`, `editors.visual`,
`pagers`, `browsers`, `terminals`), ordered most-preferred first. `profile.sh.tmpl` renders them into the same runtime
probe chain as before (`command -v` / `__flatpak_installed` / `__real_cmd`), so
resolution still happens in the shell and a missing binary still degrades
gracefully — the *data* moved, the *behavior* did not. Templates that need only
the preferred binary read the head of a list: `{{ (index .editors.text 0).bin }}`
(`[edit]` in `.chezmoi.toml.tmpl`) and `{{ (index .pagers 0).bin }}`
(kitty `scrollback_pager`). The last entry of `editors.text` and `pagers` is the
unconditional fallback — assumed present, rendered without a probe.

Other conditional exports in `profile.sh.tmpl` — `MANPAGER`, `FILE_MANAGER`,
`TAILNET_IP`, `TAILNET_CIDR`, `TERM`, `SSH_ASKPASS`, etc. — remain shell-only.
They are derived from runtime state (`XDG_CURRENT_DESKTOP`, `tailscale status`,
another export) rather than from an ordered preference list, so there is nothing
for another template to reuse.

### Where to export

Export environment variables from the `~/.config/profile*.sh` files:
`dot_config/profile.sh.tmpl`, the host-local
`dot_config/encrypted_private_profile-local-*` files, and
`dot_config/encrypted_private_profile-private.sh.age`. Every login shell sources
them, so the variables reach processes that interactive bash does not start.
The `~/.config/bash/` files export only bash's own settings (`HIST*`), `PATH`
edits, and `SDKMAN_CANDIDATES_DIR`, which belongs to the SDKMAN fast-path init
in `non-interactive.bash`.

### Editors

- **micro is the primary terminal editor**: first in
  `editors.text` in `.chezmoidata.yaml`, which drives both the `EDITOR` chain
  rendered into `dot_config/profile.sh.tmpl` and `[edit]` in
  `.chezmoi.toml.tmpl`. Reorder the list to change the preference; do not edit
  the rendered chain.
- nano / hx / nvim / vim / vi are fallbacks for minimal or foreign machines.
  Their configs (`exact_nano/`, `exact_nvim/`, `exact_helix/`) are deliberately
  minimal — do not invest in feature parity with micro. hx ships only a
  `languages.toml`, and only for languages whose default language server is not the
  one installed; it has no `config.toml` by choice. `exact_helix/` also carries
  `runtime/.keep`, which is what stops `exact_` from deleting helix's
  compiled-grammar tree — see the `exact_foo/` bullet above.
- `VISUAL` is a separate GUI chain (`editors.visual`: zed → lite-xl → kate,
  flatpak-aware — each entry probes `flatpak_id` before `bin`) that falls back
  to `$EDITOR`; `.chezmoiscripts/run_after_50-set-xdg-defaults.sh` reads it at
  runtime to set xdg-mime defaults. That script's `bin` → `.desktop` table is
  merged across all four roles (editor, browser, terminal, file manager) and is
  deliberately NOT data-driven: it maps a different fact, and covers apps
  (code, codium, lapce) that are in no chain. Each `bin` maps to a *prioritized
  list* of candidate ids — first one that exists on the host wins — because
  AM/appman and the distro ship duplicate ids for the same binary
  (`kitty.desktop` vs `kitty-AM.desktop`). It looks for them in
  `$XDG_DATA_HOME`, every `$XDG_DATA_DIRS` entry that `profile.sh` yields, and
  always `/usr/local/share` and `/usr/share`.

### Browsers and terminals

`browsers` and `terminals` are programChains like the editor ones, driving
`$BROWSER` / `$TERMINAL` in `profile.sh.tmpl` and the xdg-mime defaults set by
`.chezmoiscripts/run_after_50-set-xdg-defaults.sh`.

- **Every browser entry carries both a `flatpak_id` and a `bin`.**
  `profile.sh.tmpl` probes the flatpak first and falls back to the native
  binary, so flatpak is preferred *per app* while the app ordering still wins
  overall. Reorder the list to change preference; do not edit the rendered
  chain.
- **Most terminals are bin-only.** Only `wezterm` and `konsole` ship a flathub
  package; `ghostty`, `kitty`, `alacritty`, `gnome-terminal`, and `kgx` have
  none (verified 2026-08-25). Those entries are bin-only by necessity, not
  oversight — do not "fix" them by inventing a `flatpak_id`.
- **Neither chain has an unconditional final fallback** in the sense
  `editors.text` does. No browser is universally present, so `browsers` ends in
  `w3m` / `lynx`, which keep `$BROWSER` useful on `is_server` hosts but have no
  `.desktop` — the xdg-mime browser role simply skips with a WARN. `terminals`
  ends in `xterm`, which is near-universal on any X host.
- Browsers are probed with `__real_cmd`, never `command -v`: on a host with the
  personal scripts repo on `PATH`, most browser bins resolve to wrapper scripts
  that `__real_cmd` strips. `__real_cmd` also strips `/tmp/.mount_*/bin`,
  because an AppImage prepends its own mount dir to `PATH` for child processes
  and would otherwise make an app probe resolve to its own transient path.
  The AppImage does the same to `XDG_DATA_DIRS`, so
  `run_after_50-set-xdg-defaults.sh` strips `/tmp/.mount_*` entries from it
  before calling any xdg tool: on Plasma 5, Ghostty's bundled `mime.cache`
  sends `ktraderclient5` (queried by `xdg-settings` / `xdg-mime`) into an
  unbounded loop that hangs `chezmoi apply`. A Nix-profile `mime.cache` built
  by shared-mime-info 2.5.x does the same, so on Plasma 5 hosts
  `home.nix.tmpl` builds it with 2.4. The script also runs `xdg-settings`
  under a 30 s timeout and logs a WARN when it hangs.
- Adding an entry to either chain also needs a matching arm in
  `desktop_for_bin()` and a self-test case. A missing arm is not fatal — apply
  logs "no usable .desktop" and leaves mime defaults alone — but it is silent,
  so the test is what catches it.

`x-scheme-handler/mailto` is deliberately owned by no role; it is left at
whatever the user has set.

### Usage policy

When a config file or script references a path or hostname covered by these vars, prefer (in order):

1. **Literal env var inside the file** (`${XDG_CONFIG_HOME}/foo/bar`) — only if the consuming tool/parser expands env vars in that field. Verify with the tool's docs before using.
2. **Chezmoi template** — rename file to `.tmpl` and use `{{ .chezmoi.homeDir }}/{{ .paths.xdg_config_home }}/foo/bar` (or `.hostnames.*`, `.age.*`, etc.). Chezmoi resolves at apply time; the rendered file contains a literal absolute path.
3. **Hardcoded path** — only when neither option above is viable.

Never use `{{ env "FOO" }}` for these vars — `env` reads the user's *current* shell, which may not have profile.sh sourced (e.g. fresh-machine `chezmoi init`). Use chezmoidata instead.

If a new shared fact is needed, add it to `.chezmoidata.yaml` and (if shell needs it) `profile.sh.tmpl` — do not introduce one without the other.

## Template Data

Beyond the custom `is_*` booleans, `.tmpl` files have access to chezmoi's built-in template data and funcs:

- `.chezmoi.hostname` — short hostname
- `.chezmoi.os` — `linux`, `darwin`, etc.
- `.chezmoi.arch` — `amd64`, `arm64`, etc.
- `.chezmoi.homeDir` — target user's `${HOME}`
- `.chezmoi.sourceDir` — absolute path to this repo's source state
- `.chezmoi.username` — target user
- `env "FOO"` — read env var at render time
- `output "cmd" "arg"...` — capture command stdout

Full reference: https://www.chezmoi.io/reference/templates/variables/

## Key Files

- `.chezmoi.toml.tmpl` — config rendered into `~/.config/chezmoi/chezmoi.toml` on init; defines host facts and age encryption identity/recipient
- `.chezmoiexternal.toml.tmpl` — external resources (files / git-repos / archives) chezmoi fetches and places under target paths; `refreshPeriod` controls TTL. Cache lives at `~/.cache/chezmoi/`; `chezmoi apply --refresh-externals` forces refetch
  Third-party entries are **pinned to commit SHAs** (supply-chain policy — the
  same one that governs `.github/workflows/` and `.pre-commit-config.yaml`):
  each carries a `# renovate:` comment that Renovate's regex manager uses to
  propose SHA bumps. Tracking a moving branch is allowed only with a justifying comment.
  Pinned URLs are immutable, so pinned entries use `refreshPeriod = '0'`; a SHA
  bump changes the URL, which busts the cache and refetches on the next apply.

  Those comments say `datasource=github-digest`, **not `git-refs`** — keep it
  that way when adding an entry. `github-digest` derives a release timestamp
  from the commit date; `git-refs` reports none. Note its `depName` is the bare
  `owner/repo`, not a repo URL.
- `.github/workflows/ci.yaml` — the lint + render CI workflow. The same
  supply-chain policy applies: every `uses:` is pinned to a 40-hex commit SHA
  with the version in a trailing comment (`@<sha> # v7.0.1`), because a tag is
  mutable and can be repointed by its owner. Renovate's `github-actions`
  manager reads that comment to propose SHA bumps; the `no-unpinned-actions`
  pre-commit hook stops a floating tag from creeping back.

  **Renovate policy comes from the shared preset.** `.github/renovate.json5`
  extends `github>rvenutolo/renovate-config` at a release tag; what that does
  (weekend window, one weekly batch for non-major updates, 7-day release age,
  automerge of everything once CI is green, immediate security fixes) is
  documented in that repo's `docs/preset.md`, and is not restated here.
  This repo adds only what it needs:

  - `enabledManagers`: `github-actions`, `pre-commit` and `custom.regex`.
    Everything else in the tree is chezmoi source state, not a manifest.
  - The regex manager for the externals' `# renovate:` comments.
  - A 0-day release age for the externals only (below).

  The preset also updates the annotated tool pins in `ci.yaml` (`chezmoi`,
  `pre-commit`): a `# renovate:` comment directly above a
  `<NAME>_VERSION:` line, with an optional `<NAME>_SHA256:` line directly
  under it. With the sha256 line, Renovate bumps both together.

  One update class needs a gate rather than a policy: a `digest` bump on an
  already-pinned action means the upstream tag was repointed to different code
  at the same version — the mutable-tag substitution SHA pinning exists to
  catch. A sha256 change on a tool pin under the same version is the same
  thing for a release binary.

  **`minimumReleaseAge` does not hold that class.** Renovate ages a `digest`
  update against the release timestamp of the *matched version*, and that
  version shipped months ago, so a repointed tag clears the 7-day window
  immediately. Renovate's docs say so outright: "Datasources whose timestamps
  reflect when the matched version was first released (such as `github-tags`
  for digest-pinned GitHub Actions) cannot detect re-published content." Do not
  reason about this from the release age's existence — it is the one update
  shape the release age is blind to. The gate that does hold it is
  `.dev/check-pin-digest-provenance.sh`, described under Scripts below.

  **Externals are exempt from the release age** (`minimumReleaseAge: null`,
  matched on the `custom.regex` manager *and* the externals file). They track
  a moving branch, so the datasource offers exactly one candidate: the branch
  head. Each upstream commit restarts the clock and there is no older version
  to fall back to, so an active upstream never ages a week. Do not re-add a
  release age for externals without solving that. The file condition matters:
  the preset's tool-pin manager also reports as `custom.regex`, and the CI tool
  pins keep the 7-day wait.

  The lint job does **not** use `pre-commit/action`. It runs `pre-commit`
  directly behind an `actions/cache` step whose `restore-keys` supplies a
  prefix fallback. That action keys its cache on python version + a hash of
  `.pre-commit-config.yaml` and offers no fallback, so any edit to that file is
  a total miss that rebuilds every hook environment (~2m). Renovate `rev:`
  bumps touch precisely that file, making it the most common PR here. Keep the
  `restore-keys` line and keep `pre-commit gc` — without the prune, a cache
  that is never invalidated grows an environment for every rev ever pinned.

  The cache step is split into `actions/cache/restore` and
  `actions/cache/save`, and the save step runs only when `github.ref` is
  `refs/heads/main`. A cache is scoped to the ref that saved it, so one saved
  by a pull request serves only that PR while still counting against the
  repository's 10 GB limit. Gate saves on the ref, never on the event: an
  event gate still saves from a `workflow_dispatch` on a feature branch.

  `chezmoi` is installed from a pinned upstream release binary, verified
  against a `sha256` recorded in the workflow; nothing is piped from an install
  script into a shell, and nothing is built with `go install`. Renovate updates
  the version and its sha256 together. Keep the sha256 line directly under its
  version line: separated, Renovate stops seeing it and the provenance gate
  fails the PR. `CHEZMOI_VERSION` must stay at or above `.chezmoiversion`.

  `shellcheck` and `shfmt` are pinned once, as `shellcheck-py==` and
  `shfmt-py==` in the `lint-bash` hook's `additional_dependencies` in
  `.pre-commit-config.yaml`. pre-commit installs both into the hook's python
  environment, so local commits and CI lint with the same versions, and
  Renovate's `pre-commit` manager bumps them. The CI lint job still asserts a
  system `shellcheck` for actionlint (below).
- `.chezmoiignore` — paths in source state that should NOT be applied (`README.md`, `TODO`, `age.key.ENCRYPTED`), and `.config/claude`, which a second chezmoi instance owns (see "Claude Config")
- `.chezmoiremove` — a templated list of target paths chezmoi deletes on apply, without a prompt. It must never list anything under `.config/claude` (see "Claude Config")
- `.chezmoiscripts/` — host-bootstrap scripts (package install, key fetch). `run_onchange_before_00-install-packages.sh.tmpl` is the entry point that installs `age curl git jq openssh-client` via `apt-get` / `dnf` / `pacman`, upgrading the system unattended first
- `exact_dot_etc/` — config files applied to `~/.etc/` that may be wired into `/etc`. Chezmoi does NOT do the /etc wiring: files are selectively symlinked or copied into `/etc` by set-up scripts in the personal scripts repo (`${PERSONAL_PROJECTS_DIR}/scripts`, e.g. `scripts/set_up/pacman/copy-pacman-conf-file`). `find-etc-symlinks` reports which files are currently linked where

  `docker-daemon.json` and `systemd-resolved-docker-stub.conf` are a pair. On work
  hosts the daemon's only `dns` entry is the docker0 address (`.docker.bridge_address`),
  and the drop-in makes systemd-resolved listen there, so containers resolve exactly
  as the host does (split DNS over the VPN included). Other hosts get no `dns` key
  and no drop-in. `scripts/set_up/docker/copy-docker-daemon-file` installs both and
  checks the listener answers before it installs `daemon.json`: a `dns` entry
  without the listener leaves containers with no DNS at all.

## Claude Config

All Claude Code configuration lives in the private `claude-config` repo, not
here. A second, independent chezmoi instance applies it to `~/.config/claude` on
every host that has the private clone. Its config and state are under
`~/.config/chezmoi-claude` (config file `~/.config/chezmoi-claude/chezmoi.toml`),
its externals cache is separate, and its source is the clone at
`${PERSONAL_PROJECTS_DIR}/claude-config`. Nothing auto-clones it; clone it by
hand on each host that runs Claude. The repo's own documentation describes its
contents. Nothing here is gated by host class: a host without the clone gets a
`WARN` from the script below and is otherwise unaffected.

What this repo contains for it:

- **`.chezmoiignore`** lists both `.config/claude` and `.config/claude/**` on
  every host. Both lines are required: ignoring the directory alone does not
  stop a `.chezmoiremove` entry from deleting something below it, while the `**`
  line does. Never add a `.chezmoiremove` entry under `.config/claude`: a
  removal never prompts, and that tree holds live config and session state.
- **`.chezmoiscripts/run_after_70-apply-claude-config.sh.tmpl`** runs on every
  apply (`run_`, not `run_onchange_`), because the private clone changes without
  this repo changing. It is a template only to read paths from chezmoidata, so
  it renders the same on any host and CI can lint and self-test it.
  1. It rejects any argument other than none or `--self-test` with a usage line
     and exit 2, so a mistyped flag cannot reach the live apply. `--self-test`
     runs its hermetic suite.
  2. If the clone directory is missing it logs a `WARN` with the `gh repo clone`
     command and exits 0; the existing `~/.config/claude` is left as it is.
  3. If the clone is on `main` with a clean tree it runs `git pull --ff-only`,
     with prompts disabled, SSH in batch mode and a hard timeout. A directory
     that is not a git repository, a dirty tree, another branch, a detached
     HEAD, a diverged history or a failed pull each log a `WARN` and carry on
     with the clone as it is. It never merges, rebases, stashes or resets.
  4. It runs `chezmoi init` for the second instance on every apply, so a changed
     config template is picked up without a manual init, then `chezmoi apply`.
     Both pass explicit `--source` and `--destination`: `chezmoi --config <file>`
     with a missing file does not fail, it falls back to this repo's source and
     `${HOME}`, so a broken config must never be able to aim the apply there.
  5. A failed `init` or `apply` exits non-zero and fails the outer apply. Apply
     is never run after a failed init.
- **`dot_local/bin/executable_chezmoi-claude`** execs `chezmoi` with the second
  instance's config file, for `chezmoi-claude diff`, `status`, `verify` and
  `edit`. It refuses with an error when that config file is absent, for the same
  fallback reason. Its suite is `.dev/chezmoi-claude.test.sh`.
- **`dot_config/exact_topgrade/topgrade.toml.tmpl`** runs `chezmoi-claude status`
  as a separate "Claude config drift" step. While the second instance is not
  initialised the step skips with a note, whereas the
  `chezmoi-claude` wrapper itself refuses.

Things that follow from there being two instances:

- `chezmoi diff`, `verify` and `apply --dry-run` on this instance do not run
  scripts, so they say nothing about `~/.config/claude`. Use `chezmoi-claude diff`
  or `chezmoi-claude verify`.
- Flags given to the outer `chezmoi apply` (`--force`, `--no-tty`) do not reach
  the inner instance. It prompts on a target that changed since it last wrote it,
  on the inherited terminal; with stdin closed that prompt fails and so does the
  script.
- Applying a checkout of this repo that still contains a `.config/claude` source
  tree makes this instance manage `~/.config/claude` again, alongside the second
  instance. Both then write the same paths.
- A new shared fact for the second instance is not added to `.chezmoidata.yaml`:
  the clone path is derived from `paths.personal_projects_dir`, because
  `.dev/check-paths.sh` requires every `paths.*` entry to exist on every host and
  the clone exists only on some.

## Editing Workflow

Never edit target files (e.g. `~/.bashrc`) directly with a text editor — next `chezmoi apply` overwrites the hand-edit. Two correct paths:

- `chezmoi edit <target>` — opens the source file (resolves prefixes/template for you), reapplies on save.
- Edit the source path under `${DOTFILES_DIR}` directly, then `chezmoi apply`.

If a target was already hand-edited and the change should be kept: `chezmoi re-add <target>` pulls live target content back into source state. Use `chezmoi diff` first to see what would be captured.

## Common Commands

Apply changes to `${HOME}`:

```shell
chezmoi apply
```

Diff source state against target:

```shell
chezmoi diff
```

Re-edit a managed file (opens the source, not the target):

```shell
chezmoi edit ~/.bashrc
```

Add a new managed file from the live target:

```shell
chezmoi add ~/.config/foo/bar.conf
```

Pull from git remote and apply in one step:

```shell
chezmoi update
```

Check for drift between source and target (exit code reflects status). The
deliberate always-run scripts (`run_before_02-validate-env.sh.tmpl`, a
preflight that re-checks the baked distro flags;
`run_after_50-set-xdg-defaults.sh`, which re-reads the runtime
`$BROWSER` / `$TERMINAL` / `$FILE_MANAGER` / `$VISUAL` on every apply;
`run_after_60-repair-pre-commit-hooks.sh`, which repairs this repo's git
hooks; `run_after_70-apply-claude-config.sh.tmpl`, which applies the
Claude config instance; and `run_after_80-import-atuin-history.sh`, which
imports bash history into atuin once per host behind a marker file) always
report as pending, so
bare `chezmoi verify` exits 1 even with zero real drift. Use
`--exclude=scripts` for a real drift signal (the justfile recipes already do):

```shell
chezmoi verify --exclude=scripts
```

Sanity-check environment (binaries, config, encryption, externals):

```shell
chezmoi doctor
```

Test a template render without applying:

```shell
chezmoi execute-template < some-file.tmpl
```

Reset chezmoi state (per README):

```shell
rm -rf ~/.config/chezmoi ~/.local/share/chezmoi
```

## Work Identifiers

- Never write work identifiers (the employer's name, internal hostnames, internal domains, resolver IPs) into this repo
  in plaintext; use generic "work" naming. A value the config needs goes in an age-encrypted file decrypted at render
  time (see Encryption), and work-only configuration (AWS profiles, work hosts) is gated on `is_work`.
- This governs what gets written: do not search existing files for identifiers, and do not ask the owner for a list of
  them.

## Encryption

age is the encryption backend. The recipient (public key) is pinned in `.chezmoidata.yaml` (`age.public_key`) and read by `.chezmoi.toml.tmpl` at init; the identity (private key) lives at `~/.keys/age.key` on each host. Encrypted files use the `encrypted_` prefix and the `.age` suffix, except the `dot_config/exact_git/encrypted_*.private.tmpl` files (see `docs/age-rotation.md`). Do not commit plaintext copies of `encrypted_*` files.

`.work-github-host.age` at the repo root is a template input, not a target:
`dot_config/encrypted_private_profile-local-work.sh.tmpl.age` and
`dot_config/exact_git/encrypted_private_config-work-hosts.private.tmpl` include
and decrypt it. That reference sits inside ciphertext, so no search finds it and
the CI render (which excludes encrypted targets) cannot catch its absence.
Before removing a root `.age` input, decrypt the encrypted templates and check
them for `include` calls.

`private_dot_ssh/` holds SSH key material; entries are managed with `private_` (mode `0600`/`0700`) and, where applicable, `encrypted_` via age. Never add plaintext private keys here — encrypt first.

The get-keys bootstrap script verifies fetched ciphertexts against SHA-256
hashes pinned in `.chezmoidata.yaml` (`checksums:`); rotating keys requires
updating those hashes.

Rotation procedures (passphrase, age identity, SSH keypair) are documented
in `docs/age-rotation.md`.

## Scripts

Bootstrap scripts under `.chezmoiscripts/` and any new shell helpers must follow the bash style rules at `${PERSONAL_PROJECTS_DIR}/claude-rules/rules/generic.bash-style.md`: `#!/usr/bin/env bash`, `set -Eeuo pipefail` with `IFS=$'\n\t'`, long CLI options, `[[ ]]` over `[ ]`, quoted `${var}` expansions, `function name()` syntax, `readonly UPPER_SNAKE_CASE` constants, shdoc `# @description` / `# @arg` comments, etc. Read that file before writing or editing shell code — the list here is a summary, not the rule set.

The rules apply to any file whose contents are bash, regardless of extension — including chezmoi `run_*` / `modify_*` scripts, which carry no `.sh` suffix and so fall outside the rules file's own `**/*.sh` path globs.

Every script in this repo follows the current rules. There is no grandfathering: when the rule set changes, existing scripts are updated to match rather than left as-is.

Scripts must pass both:

```shell
shellcheck <files>
shfmt --list --indent 2 --case-indent --binary-next-line --space-redirects --diff <files>
```

`.tmpl` scripts must be rendered before linting — `{{ }}` is not valid bash:

```shell
chezmoi execute-template < <script>.tmpl | shellcheck -
```

`.dev/lint-bash.sh` does both for every git-tracked file whose first line is a
bash or POSIX sh shebang, rendering templates first (`just lint` is the
shortcut). It skips chezmoi `symlink_` sources, and under `CI=true` it skips,
with a warning, templates that call the `decrypt` template function. It exits 2
when git fails, a file cannot be read or rendered, or no shell file is found.

### Nix dev shell

- `.dev/in-devshell.sh <command> [args...]` runs a command inside the dev shell
  that `flake.nix` defines, with `flake.lock` as the version pin. The
  environment is wiped except for a short list of variables, so a tool the flake
  does not declare is missing instead of coming from the host. It exits with the
  command's status, or 2 when no command is given or `nix` is missing.
- `.dev/check-devshell.sh`, run through that wrapper, fails unless the packages
  in `flake.nix` and the tools in `.dev/required-tools` account for each other,
  `PATH` holds only Nix store directories, and no program a template looks up
  with `lookPath` is in the shell. It exits 1 on a violation and 2 when it cannot
  run.

### Shared libraries in `.dev/`

- `.dev/log.bash` holds the logging functions (`log::info`, `log::warn`,
  `log::err`) for every script there. A checker that cannot load it exits 2,
  its "could not run" status.
- `.dev/suite.bash` holds what the `*.test.sh` suites share: `tmp_root`, the
  `passed` / `failed` counts, `suite::report`, `suite::cleanup`, and
  `suite::count_error_lines`.
- A script sources them from its own directory, so a suite that copies a
  checker into a scratch repository copies `log.bash` beside it.
- Scripts that run on a host (`.chezmoiscripts/`, `exact_dot_etc/`,
  `dot_local/bin/`) carry their own logging functions, because they run without
  this directory.
- `.shellcheckrc` turns on `external-sources`, so shellcheck follows each
  `source` line into its library.

### Sourced bash files are partially exempt

`dot_config/exact_bash/*.bash` are sourced into the shell (`~/.bashrc` → `.config/bash/bashrc.bash`), not executed. Per the rules file's scope section they are exempt from the execution-shaped rules — `set -Eeuo pipefail`, `IFS=$'\n\t'`, the `ERR` trap, `main "$@"`, the file-layout rule, and the executable bit. Applying those would break the interactive shell: `set -e` closes the terminal on any non-zero command, and `IFS` alters word splitting session-wide.

All other rules — quoting, `${var}` braces, `function` keyword, `[[ ]]`, long options, shdoc comments, `shellcheck`, `shfmt` — still apply to them.

### Pre-commit hooks

Install once per clone with `pre-commit-install` (from the personal scripts
repo; `just hooks` is the shortcut). Plain `pre-commit install` from Nix bakes
`/nix/store` paths into the hook, which stops every commit once a garbage
collection removes that `pre-commit` build. `pre-commit-install` rewrites the
hook to find `bash` and `pre-commit` on `PATH`, and repairs a hook that is already
stale. Two things redo that repair, so a plain `pre-commit install` or a host
that has never run the script cannot leave the hook broken:
`.chezmoiscripts/run_after_60-repair-pre-commit-hooks.sh` on every
`chezmoi apply` (self-contained, because the scripts repo is not on every
host), and `home-manager-maintenance`, which repairs every repo under the
projects dirs right before it collects garbage. Both the
`home-manager-cleanup` user timer and `home-manager-update` go through
`home-manager-maintenance`, so both garbage-collection paths these hosts use
repair first (topgrade's own Nix cleanup is NixOS-only). CI runs the identical config, so a
commit that passes locally passes the lint job.

The hooks in `.pre-commit-config.yaml`, grouped by what they are for rather
than by the repo they come from:

- **Shell** — `lint-bash` runs `.dev/lint-bash.sh` over the whole repository
  whenever a text file changes (see Scripts above); it takes no file names, so
  finding no shell file fails the hook. `check-shebang-scripts-are-executable`
  requires the executable bit on every file with a shebang, except the sourced
  files under `dot_config/exact_bash/`, `dot_config/*.sh`, and `.dev/*.bash`, and
  all `*.tmpl`.
  `no-executable-templates` rejects the executable bit on any `*.tmpl`.
- **Secrets and hygiene** — `gitleaks`, `end-of-file-fixer`,
  `trailing-whitespace`, `check-added-large-files`, `check-yaml`.
- **Spelling** — `typos`, whose two settings must not be removed (below).
- **Chezmoi data** — `check-jsonschema` validates `.chezmoidata.yaml` against
  `.chezmoidata.schema.json`; `check-paths-git-repos` requires every
  `git_repos` entry to have a matching `paths.<name>_dir`;
  `no-env-template-func` forbids `env "FOO"` in templates, and
  `no-env-in-encrypted-templates` does the same for encrypted templates,
  which it decrypts first. CI has no age identity, so there it prints a skip
  line; the check runs on local commits. `no-source-names-in-ignore` rejects
  source-state names (`dot_`, `private_`, and the other prefixes) in
  `.chezmoiignore` and `.chezmoiremove`, which match target paths.
- **Supply chain** — `no-unpinned-actions`, `no-unpinned-precommit-revs` and
  `check-renovate-digests` keep actions, `rev:`s and externals on commit SHAs
  with a `# renovate:` comment.
- **Commit messages** — `check-commit-message-length` rejects a message over 200
  lines, which is a drafting accident rather than prose. It is the only
  `commit-msg` hook: `default_stages: [pre-commit]` keeps the others from
  running on the message file. A clone needs `pre-commit-install` rerun to gain
  a hook type it was not installed with. On a pull request the CI lint job runs
  `.dev/check-commit-message-length.sh --range` over the PR's commits, which
  covers clones without the hook; that is why its checkout uses
  `fetch-depth: 0`.
- **CI plumbing** — `actionlint` and `renovate-config-validator` (see below;
  nothing else validates either file).
- **Local test suites** — `pin-digest-provenance-test` runs
  `.dev/check-pin-digest-provenance.test.sh`, `check-paths-test` runs
  `.dev/check-paths.test.sh`, `lint-bash-test` runs `.dev/lint-bash.test.sh`,
  `check-renovate-digests-test` runs `.dev/check-renovate-digests.test.sh`,
  `shared-libraries-test` runs `.dev/shared-libraries.test.sh`, the suite for
  the libraries in `.dev/`, `check-commit-message-length-test` runs
  `.dev/check-commit-message-length.test.sh`,
  and `xdg-defaults-self-test`,
  `pre-commit-hooks-self-test`, `claude-config-apply-self-test`, and
  `atuin-import-self-test` run the `--self-test` tables built into
  `.chezmoiscripts/run_after_50-set-xdg-defaults.sh`,
  `.chezmoiscripts/run_after_60-repair-pre-commit-hooks.sh`,
  `.chezmoiscripts/run_after_70-apply-claude-config.sh.tmpl` (rendered through
  `chezmoi execute-template` first, because it is a template), and
  `.chezmoiscripts/run_after_80-import-atuin-history.sh`.
  `claude-config-apply-test` runs `.dev/claude-config-apply.test.sh`, which
  renders the Claude config script with a scratch `HOME` and runs it end to end
  with a stub `chezmoi`.
  `chezmoi-claude-test` runs `.dev/chezmoi-claude.test.sh`, the suite for the
  `chezmoi-claude` wrapper, `encrypted-templates-env-test` runs
  `.dev/check-encrypted-templates-env.test.sh`, and `get-keys-test` runs
  `.dev/get-keys.test.sh`, which renders the get-keys bootstrap script and runs
  it with stub `curl` and `age` under a scratch `HOME` (`script` supplies the
  terminal the passphrase prompt needs). `install-packages-test` runs
  `.dev/install-packages.test.sh`, which renders the package bootstrap script
  once per distro family and runs it against a stub `sudo`. `validate-env-test`
  runs `.dev/validate-env.test.sh`, which renders the distro-flag check with
  overridden flags against a fixture os-release. `nix-setcap-self-test` runs
  the `--self-test` table built into `exact_dot_etc/executable_nix-setcap.tmpl`,
  rendered first like the Claude config script. `find-etc-symlinks-test` runs
  `.dev/find-etc-symlinks.test.sh`, which runs a copy of `find-etc-symlinks`
  from another directory against a stub `find-symlinks`.
  `profile-data-dirs-test` runs `.dev/profile-data-dirs.test.sh`, which renders
  `profile.sh` and checks the `XDG_DATA_DIRS` it exports. `ssh-add-unlock-test`
  runs `.dev/ssh-add-unlock.test.sh`, which runs `ssh-add-unlock` with stub
  `ssh-add`, `ssh-keygen`, and askpass commands. `vpn-dns-fix-test` runs
  `.dev/network-manager-vpn-dns-fix.test.sh`, which renders the
  NetworkManager VPN DNS script with placeholder domains in place of its
  encrypted list, so it runs in CI and never decrypts, and runs it against a
  stub `resolvectl`. `symlink-target-scripts-test` runs
  `.dev/symlink-target-scripts.test.sh`, which runs the micro buffers and AWS
  cache directory scripts under a scratch `HOME`. `in-devshell-test` runs
  `.dev/in-devshell.test.sh`, the suite for the Nix dev shell wrapper, with a
  stub `nix`. `check-devshell-test` runs `.dev/check-devshell.test.sh`, the
  suite for the dev shell check, against scratch package directories. These are
  the repo's own tests, not third-party linters; a change to any of these scripts
  that breaks its suite fails the commit.

Keep this list in step with the file: a hook nobody knows about is one nobody
maintains.

The `typos` hook carries two settings that must not be removed:

- **`args: []`** overrides the upstream default of `[--write-changes]`, which
  rewrites files in place. That default was trialled against this repo and
  renamed `extra-substituters` to `extra-substitutes` in two Nix configs,
  rewrote a real domain in a `WebFetch` permission, renamed the Siduction
  distro in neofetch's table, and inserted a character into age ciphertext.
- **`exclude: '(^|/)encrypted_[^/]*$|\.age$'`** — skips all age ciphertext,
  matched by chezmoi's `encrypted_` prefix as well as the `.age` suffix,
  because the `exact_git/encrypted_*.private.tmpl` files carry no `.age`. The
  `files.extend-exclude` globs in `.typos.toml` apply only while typos *walks*
  a tree, and pre-commit passes filenames explicitly, which bypasses the walk.
  The globs stay as the backstop for direct CLI runs; the hook-level exclude is
  what actually takes effect.

Use hook id `typos` (a prebuilt binary), never `typos-src` (compiles from
source). Word exceptions live in `.typos.toml`, named with a leading dot so
chezmoi ignores it — `_typos.toml` is read by the same tool but would be
applied to the target as `~/_typos.toml`.

**Trialling a hook with `pre-commit try-repo` is not read-only.** It runs the
hook with its upstream `args:`, so a fixer hook fixes. Trial on a clean tree
you are ready to `git restore`, or invoke the underlying tool directly.

### Scheduled link checking

`.github/workflows/link-check.yaml` runs lychee weekly (Mondays 06:00 UTC) and
on `workflow_dispatch`, over the markdown files, `.pre-commit-config.yaml`, and
`.chezmoiexternal.toml.tmpl`. **Keep it off the PR path.** It needs the network
and fails for reasons unrelated to the commit under test, which would make an
otherwise hermetic CI run flaky; link rot also arrives without a commit, so a
schedule is the fitting trigger. It authenticates with the job's `GITHUB_TOKEN`
because most of the URLs are on github.com, which rate-limits anonymous
requests hard enough to redden the run by itself.

### Pin digest provenance

`.dev/check-pin-digest-provenance.sh` is the gate on Renovate's automerge path.
It diffs every GitHub Actions pin (`uses: owner/repo@<sha> # <version>`) in the
workflows directly under `.github/workflows/` and in every `action.yml` or
`action.yaml` at any depth under `.github/actions/`, every pre-commit `rev:`
(`<sha>  # frozen: <version>`), and every annotated tool pin's `_SHA256` in the
workflows (the preset reads tool pins nowhere else) against the PR's base ref
and fails any SHA that moved while its version label did not — a repointed
released tag or a re-uploaded release asset, which no legitimate release
produces. On the PR side it also exits 2 for a tool pin shaped so Renovate would
skip it: anything outside the preset's exact grammar (single spaces in the
comment, only `versioning=` after `depName`, lowercase hex, no CRLF), a
`_SHA256` line not directly under its `_VERSION` line, or a comment after a
`_VERSION` value with a `_SHA256` under it, which Renovate reads as a
version-only pin. A comment after a `_SHA256` value is fine. The base side is
not shape-checked, so a PR that reshapes a pin can land. It exists because
`minimumReleaseAge` is blind to exactly that shape (see the Renovate note
above); with every update type automerging, this is the only automated check
standing between a repointed tag and `main`.

Facts worth keeping straight before editing it:

- **It runs in CI only**, as the `pin-provenance` job, gated on
  `github.event_name == 'pull_request'`. The check is a diff against a base
  ref, so on a local commit or a push to main the base *is* the commit and it
  would pass trivially — coverage that looks real and is not. The job needs its
  own `git fetch` step; `actions/checkout` leaves no `refs/remotes/origin/*`.
- The pre-commit hook `pin-digest-provenance-test` runs the **test suite**
  (`.dev/check-pin-digest-provenance.test.sh`), not the gate.
- **Keying is on `(pin identity, version)`, deliberately not on the file.** A
  workflow renamed in the same PR that repoints a pin must still be caught
  rather than read as an add plus a remove. There is a case for this.
- **It is offline by design** — no GitHub API, no token. The cost is one false
  positive: a pin naming an annotated tag *object* versus one naming the commit
  that tag points at are the same release one dereference apart but compare as
  a repoint. Renovate always writes the dereferenced commit, so only a hand-edit
  can produce it. Loud false positive, not a silent gap.
- **Exit 2 is not exit 1.** A pin shape it cannot parse, an unresolvable base
  ref, an unreadable base or head file, a directory it cannot list, a symlink on
  the PR side at or below `.github/workflows` or `.github/actions` (or `.github`
  itself), a side with no scanned file at all, or a head side with no pin exits
  2 (could not run), never 0. A gate that cannot read its input must never
  report OK. The base side may hold a symlink, so a PR that removes one can
  land.
- **Both sides list files broadly and `is_scanned_file` alone picks them.** A
  path only one side scans makes its pins one-sided, and a repoint there passes.
  Paths stay NUL-separated throughout: `git ls-tree` without `-z` quotes a
  non-ASCII name, which then matches nothing.
- **It finds the repo from its own path**, not the working directory, so it
  scans the whole repo wherever it is run from.
- Floating-major labels (`# v7`) retarget legitimately, and telling that from a
  repoint needs an upstream reachability probe this offline gate does not do, so
  a moved SHA under one is reported rather than guessed at. Nothing here uses
  that shape; `CLAUDE.md` requires exact `# vX.Y.Z` labels.

Several test cases exist because a mutation of the checker slipped past an
earlier version of the suite — notably the git-ref base path (`git ls-tree` /
`git show`), which the directory-fixture cases do not reach even though it is
the path CI actually uses. Keep those cases when refactoring.

Two hooks lint the CI plumbing itself:

- **actionlint** — validates `.github/workflows/*.yaml` (schema, expressions,
  matrix/`needs` wiring) and shellchecks the embedded `run:` scripts, which
  the `lint-bash` hook cannot reach because it lints whole shell files.
  The embedded-script pass runs **only when `shellcheck` is on `PATH`** —
  actionlint skips it silently and still exits 0 otherwise, so the CI lint job
  asserts `shellcheck --version` before running pre-commit. Keep that step.
- **renovate-config-validator** — validates `.github/renovate.json5`. Nothing
  else does: a typo in a manager name or a broken `matchStrings` regex fails
  no build, it just makes Renovate stop proposing those updates while the
  pinned externals quietly go stale.

`rev:` bumps automerge along with everything else (see the Renovate note
under `.github/workflows/ci.yaml` above) once the 7-day release age has passed
and CI is green, in the preset's weekly batch.

Every `rev:` in `.pre-commit-config.yaml` is a **40-hex commit SHA** with the
version in a trailing `# frozen:` comment, under the same supply-chain policy
as GitHub Actions and externals — and for a stronger reason: hooks execute on
the developer's machine at commit time with access to `~/.keys` and `~/.ssh`,
where an action only ever runs in a disposable runner. The
`no-unpinned-precommit-revs` hook stops a tag from creeping back.

**Do not maintain those revs with `pre-commit autoupdate --freeze`.** It picks
each repo's latest tag via `git describe` against the default branch, so a
release tagged off-mainline is invisible to it — as of 2026-08 that silently
*downgrades* gitleaks from v8.30.1 (a lightweight tag on a commit not
reachable from `main`) to v8.30.0, four months older. Renovate owns these
bumps; to set one by hand, resolve the tag with
`git ls-remote <repo> refs/tags/<tag> 'refs/tags/<tag>^{}'` and take the
dereferenced (`^{}`) SHA when the tag is annotated.

## When Adding Files

1. Pick the correct prefix chain for the target path/mode/semantics.
2. If the content varies by host, make it a `.tmpl` and gate on `is_personal` / `is_work` / `is_server` / etc.
3. If it's a secret, use `encrypted_` (and `private_` if mode matters).
4. If it should not be applied (docs, scratch), add it to `.chezmoiignore`.
5. Run `chezmoi diff` before `chezmoi apply` to confirm the rendered target matches intent.
