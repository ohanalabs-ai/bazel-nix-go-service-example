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
- `DT_NEEDED` is `libpthread.so.0`, `libc.so.6` and `libdl.so.2`, plus the interpreter `ld-linux-aarch64.so.1` itself.

So it needs glibc, and that means `distroless/cc` (or `base`), not `static`. zig links its libc++ statically, so `libstdc++6` from the base is not used. The first build takes about 6 minutes, because the toolchain fetches the zig SDK. Later builds are cached.

## Proof of packaging strategy (i)

The setup is the same as in [`../bazel-go-binary-only/`](../bazel-go-binary-only/README.md): the fetched `oci_layer.py` and `oci_config.py`, a local registry and bash. Each per-arch image is pushed by digest.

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
REPO=127.0.0.1:5055/bazel-cc-binary-only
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
docker run --rm -d -p 127.0.0.1:18220:8080 --platform linux/amd64 "$REPO@$(crane digest $REPO:proof)"
curl --retry 10 --retry-all-errors --retry-delay 1 http://127.0.0.1:18220/healthz   # ok
```

Results on 2026-12-02, rev. 3: the CI path (archive → config → push by digest), the block above run verbatim twice with identical digests:

| What | Value |
|---|---|
| binary linux/amd64 | `e7f70b93bca6c601dcb5386b341cea24ec4bf74ab7641ed92ca1fe5fba9ea111` (247,432 bytes, ELF x86-64, dynamic) |
| binary linux/arm64 | `6997e70efa9ed702a7cad5319815f0ff07760288f3e88adaf0228060cd08083e` (243,504 bytes, ELF aarch64, dynamic) |
| layer linux/amd64 | `sha256:64d7fee152c93ea0c40f01123f75bc9500c0c9395406b065fd21d1795dc346a8` |
| layer linux/arm64 | `sha256:4084d185ea2d92d33f0e38fd91289900e6907df1f8eb939d782c552db808b36a` |
| image linux/amd64 | `sha256:df3b32210d865289821c1b3a79c8cedb37b2585f43a4a3b6277f58249c4a9df8` |
| image linux/arm64 | `sha256:2bd748ab4b598fdd4f810e15921a032ffab7d9ab29708e59005d834840588e1b` |
| index | `sha256:186842a50fa8dd21a35f04b93aa4cfb10572baea8f7ebba1ae873e145da358f5` |
| run | `/healthz` returned `ok` on linux/amd64 and linux/arm64, running as user `65532:65532` |

## What the platform needs for this shape

| Need | Value |
|---|---|
| Find the target | `bazel query 'kind("^cc_binary rule$", //...)'`, excluding `linkshared = True` (that is a `.so`, not a program), or `bazel-targets` |
| Get the output | One file, `cquery --output=files`, packed right after each per-platform build with the ELF guard (`--platform=linux/<arch>`) |
| Base image | Chosen from the ELF, not from the rule kind: a `PT_INTERP` means glibc, so `cc-debian13`; no `PT_INTERP` (fully static) means `static-debian13` |
| Toolchain | A **hermetic cross toolchain is required**: zig here, or toolchains_llvm with a sysroot. A host gcc would make the binary depend on the runner's glibc, and on a macOS host it would produce Mach-O, which the ELF guard refuses. |
| Own `.so` files | A `cc_binary` with `cc_import` or `linkstatic = False` libraries needs its runfiles and an `LD_LIBRARY_PATH` (or rpath). Not covered by this example. |
