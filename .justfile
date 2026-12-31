# List available recipes.
default:
  just --list

# Apply source state to the target (~).
apply:
  chezmoi apply

# Diff source state against the target.
diff:
  chezmoi diff --exclude=scripts

# Show target files with pending changes (always-run scripts excluded).
status:
  chezmoi status --exclude=scripts

# Check for drift between source and target (always-run scripts excluded).
verify:
  chezmoi verify --exclude=scripts

# Sanity-check the chezmoi environment.
doctor:
  chezmoi doctor

# Pull from git remote and apply.
update:
  chezmoi update

# Render a template file to stdout.
render FILE:
  chezmoi execute-template < '{{ FILE }}'

# Lint all repo bash (plain + rendered templates).
lint:
  ./.dev/in-devshell.sh ./.dev/lint-bash.sh

# Auto-format all plain bash files in place.
fmt:
  ./.dev/in-devshell.sh ./.dev/lint-bash.sh --format

# Check that every chezmoidata paths.* entry exists under $HOME.
check-paths:
  ./.dev/in-devshell.sh ./.dev/check-paths.sh
