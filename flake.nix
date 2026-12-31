{
  description = "Tooling for the dotfiles repo";

  inputs = {
    # Renovate refreshes flake.lock only when the URL is spelled exactly
    # github:NixOS/nixpkgs/...; any other spelling freezes it with no error.
    nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    systems.url = "github:nix-systems/default-linux";
  };

  outputs =
    { nixpkgs, systems, ... }:
    let
      eachSystem = f: nixpkgs.lib.genAttrs (import systems) (system: f nixpkgs.legacyPackages.${system});
    in
    {
      packages = eachSystem (pkgs: {
        inherit (pkgs) chezmoi;
      });

      devShells = eachSystem (
        pkgs:
        let
          # Each package is accounted for in .dev/required-tools.
          packages = with pkgs; [
            actionlint
            age
            bash
            check-jsonschema
            chezmoi
            coreutils
            curl
            diffutils
            findutils
            gawk
            git
            gitleaks
            gnugrep
            gnused
            nixfmt
            openssh
            pre-commit
            python3Packages.pre-commit-hooks
            renovate
            shellcheck
            shfmt
            typos
            util-linux
            yq-go
          ];
        in
        {
          default = pkgs.mkShellNoCC {
            inherit packages;
            # Read by .dev/check-devshell.sh.
            DEV_SHELL_BIN_DIRS = pkgs.lib.makeBinPath packages;
            shellHook = ''
              # The Python packages export the Nix python's module directories. A
              # host python started from the shell would import from them and fail.
              unset PYTHONPATH
              # git runs the tracked hooks only once core.hooksPath names them.
              if hooks_repo_root="$(git rev-parse --show-toplevel 2> /dev/null)" \
                && [[ -x "''${hooks_repo_root}/.dev/activate-githooks.sh" ]]; then
                "''${hooks_repo_root}/.dev/activate-githooks.sh" \
                  || printf 'warning: could not activate the tracked git hooks\n' >&2
              fi
            '';
          };
        }
      );
    };
}
