# dotfiles

Dotfiles managed by [chezmoi](https://www.chezmoi.io/).

## Install & Init

```shell
## SET HOSTNAME FIRST
adduser rvenutolo && usermod -aG sudo rvenutolo && ssh -o StrictHostKeyChecking=no rvenutolo@localhost
eval $(ssh-agent)
sh -c "$(curl -fsLS get.chezmoi.io)" -- -b /tmp ## OR sh -c "$(wget -qO- get.chezmoi.io)" -- -b /tmp
SCRIPTS_AUTO_ANSWER=y /tmp/chezmoi init --apply rvenutolo
. ~/.bash_profile
SCRIPTS_AUTO_ANSWER=y ~/Projects/Personal/scripts/run-install-scripts
SCRIPTS_AUTO_ANSWER=y ~/Projects/Personal/scripts/run-set-up-scripts
```

## How It Works

- [`.chezmoidata.yaml`](.chezmoidata.yaml) is the canonical source of truth for
  shared facts: hostnames, paths, the git repo list, the age public key, the
  weather city. Chezmoi loads it automatically; any `*.tmpl` file reads the
  values as `.hostnames.*`, `.paths.*`, `.age.*`, etc.
- The shell gets the same values via `dot_config/profile.sh.tmpl`, which renders
  `export FOO=...` lines into `~/.config/profile.sh` on apply. One source feeds
  both chezmoi templates and the shell.
- `~/.config/profile.sh` is rendered, not authored — never edit the target file;
  the next `chezmoi apply` overwrites it. Edit the template (or
  `.chezmoidata.yaml`) instead.
- Paths in `.chezmoidata.yaml` are home-relative (no leading slash); templates
  join them with the target home dir when an absolute path is needed.
- `{{ env "FOO" }}` is banned for shared facts (a pre-commit hook enforces it):
  `env` reads the current shell, which has nothing exported during a
  fresh-machine `chezmoi init`.
- To add a new shared fact: add it to `.chezmoidata.yaml` and, if the shell
  needs it, to `dot_config/profile.sh.tmpl` — never one without the other.

Full conventions (source-state prefixes, templating, encryption, script rules):
see [CLAUDE.md](CLAUDE.md).

For diagrams of the data flow, bootstrap sequence, and state boundaries, see
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Development

The repo's tools come from the Nix dev shell in [`flake.nix`](flake.nix), at the
versions `flake.lock` pins, so setup needs [Nix](https://nixos.org) with flakes
enabled. Set up each clone once, which also activates the git hooks in
[`.githooks/`](.githooks):

```shell
direnv allow
```

Without direnv:

```shell
nix develop --command true
```

Prefer direnv, with nix-direnv: it protects the shell from Nix garbage
collection, while after a plain `nix develop` a store cleanup makes the next
commit download the shell again, which fails offline.

Run every check:

```shell
.dev/in-devshell.sh pre-commit run --all-files
```

What CI runs, in [`ci.yaml`](.github/workflows/ci.yaml), on every pull request
and every push to `main`:

- `lint` — the same checks in the same shell, a secret scan of the whole
  history, and, on pull requests, a limit on commit message length.
- `render` — renders every managed target as each host.
- `pin-provenance` — on pull requests, fails when a pinned SHA changed but its
  version did not.

[`link-check.yaml`](.github/workflows/link-check.yaml) checks links weekly, and
[`renovate-failure-issue.yml`](.github/workflows/renovate-failure-issue.yml)
opens an issue when CI fails on a Renovate branch. Renovate updates the pins.

## Remove Dirs to Reset Chezmoi State

```shell
rm -rf ~/.config/chezmoi ~/.local/share/chezmoi
```
