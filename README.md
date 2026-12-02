# bazel-nix-go-service-example

A Go `/healthz` service built into an OCI image **without a Dockerfile**. There are three builds of the same app, one per directory, and each is published by the reusable [`oci-build-cicd.yaml`](https://github.com/ohanalabs-ai/github-platform/blob/main/.github/workflows/oci-build-cicd.yaml) of [ohanalabs-ai/github-platform](https://github.com/ohanalabs-ai/github-platform). The design is tracked in https://github.com/ohanalabs-ai/github-platform/issues/82.

| Directory | Builder | Status | Image |
|---|---|---|---|
| [`bazel/`](bazel/) | Bazel: rules_go + rules_pkg + rules_oci | phase 0 | `ghcr.io/planeodev/bazel-nix-go-service-example/bazel` |
| [`nix/`](nix/) | Nix (`dockerTools`) | planned (phase 1) | `…/nix` |
| [`bazel-nix/`](bazel-nix/) | Bazel with Nix toolchains (`rules_nixpkgs`) | planned (phase 2) | `…/bazel-nix` |

Each image is built from scratch. It contains a static Go binary (`/usr/local/bin/server`, on port 8080), CA certificates, and `/etc/passwd` with the non-root user 65532 it runs as.

```console
docker run --rm -p 8080:8080 ghcr.io/planeodev/bazel-nix-go-service-example/bazel@sha256:<digest>
curl http://localhost:8080/healthz   # ok
```

## Ecosystem-lock shapes

Two more Bazel shapes name a language lock file that no file-name rule finds. They are end-to-end fixtures for the
`ecosystem-locks.json` hand-off of the `bazel-module-deps` analyzer
(https://github.com/ohanalabs-ai/vionix-codegraph-analyzer/issues/148). Neither is wired into CI yet.

| Directory | Builder | Lock |
|---|---|---|
| [`bazel-pip-custom-lock/`](bazel-pip-custom-lock/) | Bazel: rules_python `py_binary` | `third_party/py.lock` (`pip.parse(requirements_lock = …)`) |
| [`bazel-rust-crate-lock/`](bazel-rust-crate-lock/) | Bazel: rules_rust `rust_binary` | `third_party/Cargo.bazel.lock` (`crate.from_cargo(cargo_lockfile = …)`) |
