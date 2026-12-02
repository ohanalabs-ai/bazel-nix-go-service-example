# bazel/ — the image built by Bazel

This is the issue 82 example (https://github.com/ohanalabs-ai/github-platform/issues/82) without Nix:
- rules_go compiles the static binary (`pure = "on"`);
- rules_pkg packs the layers;
- rules_oci assembles the image from scratch.

| File | What it does |
|---|---|
| `.bazelversion` | Bazel 7.7.3, the latest 7.x (the issue's `bazel_7`); bazelisk reads it |
| `MODULE.bazel` | rules_go 0.65.0 (the issue pins 0.50.1, whose binaries SBOM tools cannot read), rules_pkg 1.0.1, rules_oci 2.0.1 (the issue's pins), platforms; Go SDK 1.27.4; CA bundle |
| `MODULE.bazel.lock` | the resolved module graph. CI builds with `--lockfile_mode=error` |
| `BUILD.bazel` | `:server` (go_binary) → layers → `:image_linux` (oci_image) → `//:image` (oci_image_index, linux/amd64 + linux/arm64) |
| `multi_arch.bzl` | the 1:N platform transition that builds `:image_linux` once per platform (rules_oci 2.0.1's own example) |
| `rootfs/etc/{passwd,group}` | the `nonroot` user (65532) the image runs as |

```console
cd bazel
bazel build //:image                 # OCI layout in bazel-bin/image (index of amd64 + arm64)
bazel run //:load_local_arm64        # or //:load_local (amd64): loads my-service:latest into Docker
docker run --rm -p 8080:8080 my-service:latest
curl http://localhost:8080/healthz   # ok
```

CI (`.github/workflows/oci-build-cicd-bazel.yaml`) calls `oci-build-cicd.yaml` with `builder: bazel`, `context: bazel` and `image-name-suffix: bazel`. The workflow owns the registry, the name and the tags. It pushes the `//:image` layout with crane, so there is no `oci_push` target here.

`go run .` also works: there are no third-party Go dependencies.
