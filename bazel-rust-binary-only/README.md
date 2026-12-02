# bazel-rust-binary-only/: a `rust_binary` and no image rule

**Shape D (Rust)** of the Bazel build-coverage design (https://github.com/ohanalabs-ai/github-platform/issues/82). It uses rules_rust (https://github.com/bazelbuild/rules_rust, Apache-2.0) with **no third-party crates**: there is no `crate_universe` and no `Cargo.lock`. The crate-lock shape is `bazel-rust-crate-lock/`, planned in another PR (not in this one). The binary links glibc dynamically, and zig cc (hermetic_cc_toolchain) is the linker for both Linux targets.

| File | What it does |
|---|---|
| `.bazelversion` | Bazel 9.3.3 |
| `MODULE.bazel` | rules_rust 0.75.0 (Rust **1.97.1**, edition 2021, targets `x86_64-unknown-linux-gnu` and `aarch64-unknown-linux-gnu`), platforms 1.1.0 and hermetic_cc_toolchain 4.3.0, with only the two Linux zig toolchains registered |
| `MODULE.bazel.lock` | The resolved module graph. `.bazelrc` sets `--lockfile_mode=error`. |
| `BUILD.bazel` | `//:server` is a `rust_binary`. It also defines `//:linux_amd64` and `//:linux_arm64`. |
| `src/main.rs` | `GET /healthz` returns `ok` on `:8080`, using `std::net` only |

Two toolchain facts this example hit, both recorded in `MODULE.bazel`:
1. **rustc ≥ 1.98 passes `--fix-cortex-a53-843419` when it links aarch64-linux, and zig cc rejects that flag** ("unsupported linker arg"). See https://github.com/uber/hermetic_cc_toolchain/issues/269, which is still open. So this example pins Rust 1.97.1, not rules_rust 0.75.0's default 1.99.1.
2. **Registering every zig toolchain** (`@zig_sdk//toolchain/...`, as the cc example does) makes rules_rust's *exec* tool `process_wrapper` link with zig's macOS target. zig rejects rustc's `-oso_prefix` there. So only `linux_amd64_gnu.2.28` and `linux_arm64_gnu.2.28` are registered. Exec tools built for the host use Bazel's default C toolchain, and nothing built for the host goes into the image.

## Build

```console
cd bazel-rust-binary-only
bazel build //:server --platforms=//:linux_arm64 && file -L bazel-bin/server
# ELF 64-bit LSB pie executable, ARM aarch64, dynamically linked, interpreter /lib/ld-linux-aarch64.so.1, with debug_info, not stripped
```

## Proof of packaging strategy (i)

The setup is the same as in [`../bazel-go-binary-only/`](../bazel-go-binary-only/README.md).

```bash
# 0. Prerequisites: Docker, crane v0.22.1, a local registry (docker run -d -p 127.0.0.1:5055:5000 registry:3), bash.
# 1. The layer and config writers are the platform's, not this repo's: fetch the reference copies at a pinned
#    commit of ohanalabs-ai/github-platform and check them.
GP_SHA=d951c1391bec6abf0cf685096e44574468443f86
T="${TMPDIR:-/tmp}"
curl -fsSL "https://raw.githubusercontent.com/ohanalabs-ai/github-platform/$GP_SHA/products/devsecops-docker/proof/oci_layer.py" -o "$T/oci_layer.py"
curl -fsSL "https://raw.githubusercontent.com/ohanalabs-ai/github-platform/$GP_SHA/products/devsecops-docker/proof/oci_config.py" -o "$T/oci_config.py"
printf "%s  %s\n" 0380d0375908e9fbc11116fe62a8a2529bcd159a650d7706468d4b581a5728ad "$T/oci_layer.py" 0ade184ec7c550154b9b2c4a80f9572b659473b3aa69a360a6041bbd85d0fc3f "$T/oci_config.py" | shasum -a 256 -c -
BASE=gcr.io/distroless/cc-debian13:nonroot@sha256:29ee70762214fe8190cea04ef1c0a84a8365879e047ce8f911ae5a5ab2355fa2
REPO=127.0.0.1:5055/bazel-rust-binary-only
mkdir -p .proof
# 2. Per platform, the CI path of the design (§5): layer -> crane append to an ARCHIVE -> config -> digest -> push by digest
for a in amd64 arm64; do
  bazel build //:server --platforms=//:linux_$a
  out="$(bazel info execution_root)/$(bazel cquery //:server --platforms=//:linux_$a --output=files)"
  # --platform refuses an ELF for the other CPU: Bazel reuses one output path for every --platforms value
  python3 -I "$T/oci_layer.py" --platform=linux/$a .proof/layer-$a.tar /usr/local/bin/server="$out":0755
  echo "base family linux/$a: $(python3 -I "$T/oci_layer.py" --interp=linux/$a "$out")"   # static or cc, from PT_INTERP
  crane append --platform linux/$a -b "$BASE" -f .proof/layer-$a.tar -t local/proof:$a -o .proof/raw-$a.tar
  python3 -I "$T/oci_config.py" .proof/raw-$a.tar .proof/image-$a.tar '{"Entrypoint":["/usr/local/bin/server"],"ExposedPorts":["8080/tcp"]}'
  d=$(crane digest --tarball .proof/image-$a.tar); echo "$d" > .proof/digest-$a
  crane push .proof/image-$a.tar "$REPO@$d"   # by digest: no per-arch tag
done
# 3. The index. Locally crane writes it to a tag; in CI push.ts PUTs it by digest first (design §5).
crane index append -m "$REPO@$(cat .proof/digest-amd64)" -m "$REPO@$(cat .proof/digest-arm64)" -t "$REPO:proof"
docker run --rm -d -p 127.0.0.1:18260:8080 --platform linux/amd64 "$REPO@$(crane digest $REPO:proof)"
curl --retry 10 --retry-all-errors --retry-delay 1 http://127.0.0.1:18260/healthz   # ok
```

Results on 2026-12-02, rev. 3: the CI path (archive → config → push by digest), the block above run verbatim twice with identical digests:

| What | Value |
|---|---|
| binary linux/amd64 | `99bc4cb777e2cc7db2f11f2cc0d78da2fe96b418185269619adb5bf73a22351f` (4,567,328 bytes, PIE, dynamic, with debug info) |
| binary linux/arm64 | `b5a31003d3baa040ea5abf73ae0cadbf81acbaa232a981903a31c8628c5f62d1` (4,656,928 bytes) |
| layer linux/amd64 | `sha256:06eafc06ac3f9dcef5c5509fc582f5351de2a26fc2f0032d32deabeeeaab3c90` |
| layer linux/arm64 | `sha256:4b875620dd6ec7837d0f2c872a1c87f6b87ea05cea6ba225ba3f4eac5ea2320d` |
| image linux/amd64 | `sha256:f8c94fd235d48f47d92db3a7dff40756e84a5e1848af427207af690170e58d3b` |
| image linux/arm64 | `sha256:b389029767bb4e31de388489bb932a2c911ced4b09689c39caa5dbb065b1e347` |
| index | `sha256:c6210c553d81868a7f7e9d70cd87faba18178a1cf15d14642fe2d8f1c91eaac1` |
| run | `/healthz` returned `ok` on linux/amd64 and linux/arm64, running as user `65532:65532` |

## What the platform needs for this shape

| Need | Value |
|---|---|
| Find the target | `bazel query 'kind("^rust_binary rule$", //...)'`, or `bazel-targets` |
| Get the output | One file, packed right after each per-platform build with the ELF guard |
| Base image | From the ELF: glibc (`PT_INTERP`) means `cc-debian13`; a `*-unknown-linux-musl` static build means `static-debian13` |
| Toolchain | The repo's hermetic C linker for each Linux target. Without one, rules_rust uses the host linker, which on macOS cannot link Linux and on Linux ties the binary to the runner's glibc. |
| Size | Fastbuild keeps debug info (4.6 MB here). `bazel-config: opt`, or `-c opt` in the repo's `.bazelrc`, is the repo's choice. The platform does not strip. |
