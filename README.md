# bazel-nix-go-service-example

A Go `/healthz` service built into an OCI image **without a Dockerfile**. There are three builds of the same app, one per directory, and each is published by the reusable [`oci-build-cicd.yaml`](https://github.com/ohanalabs-ai/github-platform/blob/main/.github/workflows/oci-build-cicd.yaml) of [ohanalabs-ai/github-platform](https://github.com/ohanalabs-ai/github-platform). The design is tracked in https://github.com/ohanalabs-ai/github-platform/issues/82.

| Directory | Builder | Status | Image |
|---|---|---|---|
| [`bazel/`](bazel/) | Bazel: rules_go + rules_pkg + rules_oci | phase 0 | `ghcr.io/ohanalabs-ai/bazel-nix-go-service-example/bazel` |
| [`nix/`](nix/) | Nix: `buildGoModule` + `dockerTools.buildLayeredImage` | phase 1 | `ghcr.io/ohanalabs-ai/bazel-nix-go-service-example/nix` |
| [`bazel-nix/`](bazel-nix/) | Bazel with Nix toolchains (`rules_nixpkgs`): rules_go + rules_pkg + rules_oci | phase 2 | `ghcr.io/ohanalabs-ai/bazel-nix-go-service-example/bazel-nix` |

Each image is built from scratch. It contains a static Go binary (`/usr/local/bin/server`, on port 8080), CA certificates, and `/etc/passwd` with the non-root user 65532 it runs as.

```console
docker run --rm -p 8080:8080 ghcr.io/ohanalabs-ai/bazel-nix-go-service-example/bazel@sha256:<digest>
curl http://localhost:8080/healthz   # ok
```

## Bazel repo shapes (build-coverage examples)

Real Bazel repos do not all end in a rules_oci image target. Each directory below is one shape the platform must build, proven locally with the pinned Bazel (`.bazelversion`), its lock file (every Bzlmod example's `.bazelrc` sets `--lockfile_mode=error`), and a digest-pinned base. Every image was built twice with identical digests (each per-arch image pushed by digest; locally the index goes to a tag, in CI it is PUT by digest), and answered `/healthz` with `ok` on linux/amd64 and linux/arm64 as uid 65532. The design that maps each shape to `oci-build-cicd.yaml` inputs is `products/devsecops-docker/DESIGN-bazel-build-coverage.md` in ohanalabs-ai/github-platform (issue https://github.com/ohanalabs-ai/github-platform/issues/82). CI is not wired for these directories yet. That waits for the design to be approved.

| Directory | Shape | Bazel | What it proves |
|---|---|---|---|
| [`bazel/`](bazel/) | A: one rules_oci `oci_image_index` | 7.7.3 | Supported today (`bazel-image-target`) |
| [`bazel-multi-image/`](bazel-multi-image/) | A: two `oci_image_index` targets in one module | 9.3.3 | Discovery query and a per-target matrix |
| [`bazel-go-binary-only/`](bazel-go-binary-only/) | D: `go_binary`, no image rule | 9.3.3 | Cross-compiled static binary, layered onto `distroless/static` with crane. Also strategy (ii), the overlay module, for comparison. |
| [`bazel-java-binary-only/`](bazel-java-binary-only/) | D: `java_binary` → `_deploy.jar` | 9.3.3 | One arch-independent jar on `distroless/java21` |
| [`bazel-py-binary-only/`](bazel-py-binary-only/) | D: `py_binary` → launcher + runfiles | 9.3.3 | The runfiles tree with the hermetic CPython, on `distroless/cc`. The layer digest is the same from a second checkout path (the runfiles `MANIFEST` is skipped). |
| [`bazel-cc-binary-only/`](bazel-cc-binary-only/) | D: `cc_binary`, dynamic glibc | 9.3.3 | Hermetic zig cc cross-compile from macOS, on `distroless/cc` |
| [`bazel-rust-binary-only/`](bazel-rust-binary-only/) | D: `rust_binary`, no crates | 9.3.3 | rules_rust with zig as the Linux linker, on `distroless/cc` (Rust 1.97.1; see its README for why) |
| [`bazel-node-binary-only/`](bazel-node-binary-only/) | D: rules_js `js_binary`, no npm deps | 9.3.3 | The JavaScript (hermetic) launcher, no bash, on `distroless/nodejs24` |
| [`bazel-dockerfile/`](bazel-dockerfile/) | E: Bazel output, then a Dockerfile | 9.3.3 | `dist/linux_${TARGETARCH}/` staging and a reproducible `buildx` OCI layout |
| [`bazel-workspace-legacy/`](bazel-workspace-legacy/) | WORKSPACE only (legacy) | 7.7.3 | Pre-Bzlmod build, and the fact that it cannot run on Bazel 9 |

**The packaging step is the platform's, not the repo's.** For shape D (binaries only), CI's `oci-build-cicd.yaml` builds the binary, writes the image layer and appends it to a pinned distroless base, so a real repo adds nothing beyond its `BUILD` files. The local proofs in the `*-binary-only` READMEs use the platform's reference layer writer. They fetch it from ohanalabs-ai/github-platform at a pinned commit and verify it:

```bash
curl -fsSL "https://raw.githubusercontent.com/ohanalabs-ai/github-platform/d951c1391bec6abf0cf685096e44574468443f86/products/devsecops-docker/proof/oci_layer.py" -o "${TMPDIR:-/tmp}/oci_layer.py"
echo "0380d0375908e9fbc11116fe62a8a2529bcd159a650d7706468d4b581a5728ad  ${TMPDIR:-/tmp}/oci_layer.py" | shasum -a 256 -c -
```

That file is the reference implementation, with golden vectors in `proof/vectors.json` next to it. The platform's TypeScript layer writer must reproduce those vectors byte for byte, and the Python file never runs in CI.

## Ecosystem-lock shapes

Two more Bazel shapes name a language lock file that no file-name rule finds. They are end-to-end fixtures for the
`ecosystem-locks.json` hand-off of the `bazel-module-deps` analyzer
(https://github.com/ohanalabs-ai/vionix-codegraph-analyzer/issues/148). Neither is wired into CI yet.

| Directory | Builder | Lock |
|---|---|---|
| [`bazel-pip-custom-lock/`](bazel-pip-custom-lock/) | Bazel: rules_python `py_binary` | `third_party/py.lock` (`pip.parse(requirements_lock = …)`) |
| [`bazel-rust-crate-lock/`](bazel-rust-crate-lock/) | Bazel: rules_rust `rust_binary` | `third_party/Cargo.bazel.lock` (`crate.from_cargo(cargo_lockfile = …)`) |
