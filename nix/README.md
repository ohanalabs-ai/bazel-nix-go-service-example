# nix/ — planned (phase 1 of https://github.com/ohanalabs-ai/github-platform/issues/82)

The same `/healthz` service, built into an OCI image by Nix: a `flake.nix` pinned by `flake.lock`, and `dockerTools` for the image. It will be published by `oci-build-cicd.yaml` with `builder: nix` (not implemented yet) as `ghcr.io/planeodev/bazel-nix-go-service-example/nix`.
