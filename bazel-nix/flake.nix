{
  description = "Hermetic Go microservice build with Nix + Bazel";

  inputs = {
    # Pinned by flake.lock; Bazel reads the SAME lock (MODULE.bazel: nix_repo.flake), so the Nix shell and the
    # Bazel toolchains use one nixpkgs commit. nixos-26.11: Go 1.27 (the issue's nixos-24.11 / go_1_23 are end of life).
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
  };

  outputs = { self, nixpkgs }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      # Optional devShell so local developers get the exact same Bazel & Go CLI
      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          packages = [ pkgs.bazel_7 pkgs.go ];
        };
      });
    };
}
