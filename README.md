# bazel-nix-go-service-example

A Go `/healthz` service built into an OCI image **without a Dockerfile**. There are three builds of the same app, one per directory, and each is published by the reusable [`oci-build-cicd.yaml`](https://github.com/ohanalabs-ai/github-platform/blob/main/.github/workflows/oci-build-cicd.yaml) of [ohanalabs-ai/github-platform](https://github.com/ohanalabs-ai/github-platform). The design is tracked in https://github.com/ohanalabs-ai/github-platform/issues/82.

| Directory | Builder | Status | Image |
|---|---|---|---|
| [`bazel/`](bazel/) | Bazel: rules_go + rules_pkg + rules_oci | phase 0 | `ghcr.io/planeodev/bazel-nix-go-service-example/bazel` |
| [`nix/`](nix/) | Nix: `buildGoModule` + `dockerTools.buildLayeredImage` | phase 1 | `ghcr.io/planeodev/bazel-nix-go-service-example/nix` |
| [`bazel-nix/`](bazel-nix/) | Bazel with Nix toolchains (`rules_nixpkgs`) | planned (phase 2) | `…/bazel-nix` |

Each image is built from scratch. It contains a static Go binary (`/usr/local/bin/server`, on port 8080), CA certificates, and `/etc/passwd` with the non-root user 65532 it runs as.

```console
docker run --rm -p 8080:8080 ghcr.io/planeodev/bazel-nix-go-service-example/bazel@sha256:<digest>
curl http://localhost:8080/healthz   # ok
```
