{
  description = "Hermetic Go microservice build with Nix (the nix/ build of ohanalabs-ai/github-platform#82)";

  inputs = {
    # Pinned by flake.lock (exact nixpkgs commit + narHash). nixos-26.11: Go 1.27 (the issue's nixos-24.11 /
    # go_1_23 are end of life).
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
  };

  outputs = { self, nixpkgs }:
    let
      # The image is built natively per architecture (CI: one runner per platform), never cross-compiled.
      systems = [ "x86_64-linux" "aarch64-linux" ];
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
    in
    {
      packages = forAllSystems (pkgs: rec {
        # The static Go binary (CGO off: no libc in the image).
        server = pkgs.buildGoModule {
          pname = "server";
          version = "0.1.0";
          src = pkgs.lib.fileset.toSource {
            root = ./.;
            fileset = pkgs.lib.fileset.unions [ ./go.mod ./main.go ];
          };
          vendorHash = null; # no third-party Go modules
          env.CGO_ENABLED = "0";
          ldflags = [ "-s" "-w" ];
          # the module's last path element is `nix`; the image ships it as `server`, like bazel/
          postInstall = ''
            mv $out/bin/nix $out/bin/server
          '';
        };

        # Same filesystem paths as the bazel/ image: /usr/local/bin/server, the CA bundle at
        # /etc/ssl/certs/ca-certificates.crt, /etc/passwd + /etc/group naming the non-root user 65532.
        rootfs = pkgs.runCommand "rootfs" { } ''
          mkdir -p $out/usr/local/bin $out/etc/ssl/certs
          ln -s ${server}/bin/server $out/usr/local/bin/server
          ln -s ${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt $out/etc/ssl/certs/ca-certificates.crt
          cp ${./rootfs/etc/passwd} $out/etc/passwd
          cp ${./rootfs/etc/group} $out/etc/group
        '';

        # The OCI image (Docker image archive, uncompressed so crane can push it). No base image: only the
        # closure of rootfs (server + cacert) is in it.
        image = pkgs.dockerTools.buildLayeredImage {
          name = "bazel-nix-go-service-example/nix";
          tag = "latest";
          contents = [ rootfs ];
          compressor = "none";
          config = {
            Entrypoint = [ "/usr/local/bin/server" ];
            User = "65532:65532";
            ExposedPorts = { "8080/tcp" = { }; };
            Labels = {
              "org.opencontainers.image.source" = "https://github.com/ohanalabs-ai/bazel-nix-go-service-example";
              "org.opencontainers.image.title" = "bazel-nix-go-service-example/nix";
              "org.opencontainers.image.description" = "Go /healthz service, built by Nix (buildGoModule + dockerTools)";
            };
          };
        };

        default = image;
      });

      # The issue's devShell: the same Go (and Bazel 7) for local work, on both Linux systems.
      devShells = forAllSystems (pkgs: {
        default = pkgs.mkShell {
          packages = [ pkgs.bazel_7 pkgs.go ];
        };
      });
    };
}
