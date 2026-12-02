# bazel-nix/ — planned (phase 2 of https://github.com/ohanalabs-ai/github-platform/issues/82)

The issue's full example: Bazel builds the image (rules_go + rules_pkg + rules_oci), with the Go toolchain and the CA certificates taken from a pinned Nixpkgs through `rules_nixpkgs`. It will be published by `oci-build-cicd.yaml` with `builder: bazel-nix` (not implemented yet) as `ghcr.io/planeodev/bazel-nix-go-service-example/bazel-nix`.

Known deviation for that phase: `rules_nixpkgs_go` is not in the Bazel Central Registry (its metadata returns 404). The issue's `MODULE.bazel` therefore cannot resolve as written. It needs a `git_override` or an `archive_override` pinned to a tweag/rules_nixpkgs commit or archive, with its sha256.
