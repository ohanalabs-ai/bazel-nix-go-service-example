# bazel-cc-binary-only/: a `cc_binary` and no image rule

**Shape D (C/C++)** of the Bazel build-coverage design (https://github.com/ohanalabs-ai/github-platform/issues/82). The repo builds a C++ binary that links glibc **dynamically**. It has no image rule. The C/C++ toolchain is hermetic: zig cc from hermetic_cc_toolchain (https://github.com/uber/hermetic_cc_toolchain, MIT). The host's gcc or clang never compiles or links it, and one macOS host cross-compiles both Linux architectures.

| File | What it does |
|---|---|
| `.bazelversion` | Bazel 9.3.3 |
| `MODULE.bazel` | rules_cc 0.2.29, platforms 1.1.0 and hermetic_cc_toolchain 4.3.0, with every zig toolchain registered (its README's setup) |
| `MODULE.bazel.lock` | The resolved module graph. `.bazelrc` sets `--lockfile_mode=error`. |
| `.bazelrc` | The sandbox mounts that the zig cache under `$HOME` needs (`/Users` on macOS, `/home` on Linux) |
| `BUILD.bazel` | `//:server` is a `cc_binary`. It also defines `//:linux_amd64` and `//:linux_arm64`. |
| `server.cc` | `GET /healthz` returns `ok` on `:8080`, using POSIX sockets and the C++ standard library only |

## Build and find the artifact

```console
cd bazel-cc-binary-only
bazel build //:server --platforms=//:linux_arm64
file -L bazel-bin/server
# ELF 64-bit LSB executable, ARM aarch64, dynamically linked, interpreter /lib/ld-linux-aarch64.so.1, for GNU/Linux 2.0.0, stripped
```

What the binary needs at run time, read from its ELF dynamic section:
- `PT_INTERP` is `/lib/ld-linux-aarch64.so.1`.
- `DT_NEEDED` is `libpthread.so.0`, `libc.so.6`, `libdl.so.2` and `ld-linux-aarch64.so.1`.

So it needs glibc, and that means `distroless/cc` (or `base`), not `static`. zig links its libc++ statically, so `libstdc++6` from the base is not used. The first build takes about 6 minutes, because the toolchain fetches the zig SDK. Later builds are cached.

## Proof of packaging strategy (i)

The setup is the same as in [`../bazel-go-binary-only/`](../bazel-go-binary-only/README.md): the fetched `oci_layer.py`, a local registry and bash. The image is pushed by digest.

```bash
# 0. Prerequisites: Docker, crane v0.22.1, a local registry (docker run -d -p 127.0.0.1:5055:5000 registry:3), bash.
# 1. The layer writer is the platform's, not this repo's: fetch the reference copy at a pinned commit and check it.
GP_SHA=120d34569fa1759b90c02563e1afcdd23e740cca
LAYER="${TMPDIR:-/tmp}/oci_layer.py"
curl -fsSL "https://raw.githubusercontent.com/ohanalabs-ai/github-platform/$GP_SHA/products/devsecops-docker/proof/oci_layer.py" -o "$LAYER"
echo "0c3e88f2bbea2d93690d7aaf8969523a4dac64e86e6cf0e44c94e37667caf102  $LAYER" | shasum -a 256 -c -
BASE=gcr.io/distroless/cc-debian13:nonroot@sha256:29ee70762214fe8190cea04ef1c0a84a8365879e047ce8f911ae5a5ab2355fa2
REPO=127.0.0.1:5055/bazel-cc-binary-only
mkdir -p .proof
for a in amd64 arm64; do
  bazel build //:server --platforms=//:linux_$a
  out="$(bazel info execution_root)/$(bazel cquery //:server --platforms=//:linux_$a --output=files)"
  # --platform: refuse an ELF for the other CPU (Bazel reuses one output path for every --platforms value)
  python3 -I "$LAYER" --platform=linux/$a .proof/layer-$a.tar /usr/local/bin/server="$out":0755
  # crane append needs a tag: it goes to a scratch repository, and the image is then pushed BY DIGEST to $REPO
  d=$(crane append --platform linux/$a -b "$BASE" -f .proof/layer-$a.tar -t "$REPO-scratch:$a" | sed 's/.*@//')
  ref=$(crane mutate "$REPO-scratch@$d" --entrypoint /usr/local/bin/server --user 65532:65532 --exposed-ports 8080/tcp --repo "$REPO")
  echo "${ref#*@}" > .proof/digest-$a
done
crane index append -m "$REPO@$(cat .proof/digest-amd64)" -m "$REPO@$(cat .proof/digest-arm64)" -t "$REPO:proof"
docker run --rm -d -p 127.0.0.1:18220:8080 --platform linux/amd64 "$REPO@$(crane digest $REPO:proof)"
curl --retry 10 --retry-all-errors --retry-delay 1 http://127.0.0.1:18220/healthz   # ok
```

Results on 2026-12-02 (two runs gave identical digests):

| What | Value |
|---|---|
| binary linux/amd64 | `e7f70b93bca6c601dcb5386b341cea24ec4bf74ab7641ed92ca1fe5fba9ea111` (247,432 bytes, ELF x86-64, dynamic) |
| binary linux/arm64 | `6997e70efa9ed702a7cad5319815f0ff07760288f3e88adaf0228060cd08083e` (243,504 bytes, ELF aarch64, dynamic) |
| layer linux/amd64 | `sha256:64d7fee152c93ea0c40f01123f75bc9500c0c9395406b065fd21d1795dc346a8` |
| layer linux/arm64 | `sha256:4084d185ea2d92d33f0e38fd91289900e6907df1f8eb939d782c552db808b36a` |
| image linux/amd64 | `sha256:7c8c3a3594d719f95f141508ed2d76f4740a5dc68f8e7bef877435d94d980e93` |
| image linux/arm64 | `sha256:a894b70f955f5095f39b9293f3ea4c132a7232db6ac7da7fa23f2bd86f18a8e5` |
| index | `sha256:beb032fb9ca4d7a0cd491420cdb68638d391986cd7be777771c170e8b592f9ad` |
| run | `/healthz` returned `ok` on linux/amd64 and linux/arm64, running as user `65532:65532` |

## What the platform needs for this shape

| Need | Value |
|---|---|
| Find the target | `bazel query 'kind("^cc_binary rule$", //...)'`, excluding `linkshared = True` (that is a `.so`, not a program), or `bazel-targets` |
| Get the output | One file, `cquery --output=files`, packed right after each per-platform build with the ELF guard (`--platform=linux/<arch>`) |
| Base image | Chosen from the ELF, not from the rule kind: a `PT_INTERP` means glibc, so `cc-debian13`; no `PT_INTERP` (fully static) means `static-debian13` |
| Toolchain | A **hermetic cross toolchain is required**: zig here, or toolchains_llvm with a sysroot. A host gcc would make the binary depend on the runner's glibc, and on a macOS host it would produce Mach-O, which the ELF guard refuses. |
| Own `.so` files | A `cc_binary` with `cc_import` or `linkstatic = False` libraries needs its runfiles and an `LD_LIBRARY_PATH` (or rpath). Not covered by this example. |
