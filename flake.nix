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

      devShells = eachSystem (pkgs: {
        default = pkgs.mkShellNoCC {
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
        };
      });
    };
}
