# bazel-node-binary-only/: a rules_js `js_binary` and no image rule

**Shape D (Node)** of the Bazel build-coverage design (https://github.com/ohanalabs-ai/github-platform/issues/82). It uses rules_js (https://github.com/aspect-build/rules_js, Apache-2.0) with **no npm dependencies**, so there is no `pnpm-lock.yaml` and no `npm_translate_lock`. The pnpm-lock shape is `bazel-rules-js-pnpm/`, planned in another PR (not in this one).

The owner decided (in session, 2026-12-02) that Node images use the **JavaScript launcher** on distroless/nodejs24, or the repo's own `js_image_layer`, and never a base with bash. This example is the first of those options. It sets `--@aspect_rules_js//js:use_hermetic_launcher` (experimental: https://github.com/aspect-build/rules_js/blob/main/docs/hermetic_launcher.md). With that flag, `js_binary`'s executable is no longer a bash script: it is a small static native stub that execs node on `<name>_/<name>.cjs`.

| File | What it does |
|---|---|
| `.bazelversion` | Bazel 9.3.3 |
| `MODULE.bazel` | aspect_rules_js 3.6.1, rules_nodejs 6.7.7 (Node.js **24.23.0**, chosen per target platform) and platforms 1.1.0 |
| `MODULE.bazel.lock` | The resolved module graph. `.bazelrc` sets `--lockfile_mode=error`. |
| `.bazelrc` | `--@aspect_rules_js//js:use_hermetic_launcher` |
| `BUILD.bazel` | `//:server` is a `js_binary` with `entry_point = "server.js"`. It also defines `//:linux_amd64` and `//:linux_arm64`. |
| `server.js` | `GET /healthz` returns `ok` on `:8080`, using `node:http` |

## Build and find the artifact

```console
cd bazel-node-binary-only
bazel build //:server --platforms=//:linux_arm64
bazel cquery //:server --platforms=//:linux_arm64 --output=files
# bazel-out/darwin_arm64-fastbuild/bin/server_/server     <- the launcher stub: ELF aarch64, statically linked
ls bazel-bin/server_/server.runfiles
# _main  _repo_mapping  aspect_rules_js+  MANIFEST  rules_nodejs++node+nodejs_linux_arm64
```

The runfiles take 129 MB and carry the **Linux** Node.js of the target platform. The image runs that node, not the base's: `docker top` shows `/app/server.runfiles/rules_nodejs++node+nodejs_linux_arm64/bin/nodejs/bin/node --preserve-symlinks-main /app/server.runfiles/_main/server_/server.cjs`. The base's `/nodejs/bin/node` is unused, and `distroless/cc` would work as well. The base is `nodejs24` because the owner chose it.

## Proof of packaging strategy (i)

These are the same steps as [`../bazel-go-binary-only/`](../bazel-go-binary-only/README.md), plus two settings the launcher needs outside Bazel. `js_image_layer` sets the same two (https://github.com/aspect-build/rules_js/blob/main/js/private/js_image_layer.bzl). It also flips the launcher's `JS_IMAGE_LAYER` switch, so the launcher works out `JS_BINARY__BINDIR` and the target CPU from the container. Strategy (i) leaves those at their analysis-time values; this proof runs without them, and the design (§3 D) records it.
- `BAZEL_BINDIR=.`, without which the launcher exits with "BAZEL_BINDIR must be set";
- `workdir` set to the runfiles root, `/app/server.runfiles/_main`.

```bash
# 0. Prerequisites: Docker, crane v0.22.1, a local registry (docker run -d -p 127.0.0.1:5055:5000 registry:3), bash.
# 1. The layer and config writers are the platform's, not this repo's: fetch the reference copies at a pinned
#    commit of ohanalabs-ai/github-platform and check them.
GP_SHA=d951c1391bec6abf0cf685096e44574468443f86
T="${TMPDIR:-/tmp}"
curl -fsSL "https://raw.githubusercontent.com/ohanalabs-ai/github-platform/$GP_SHA/products/devsecops-docker/proof/oci_layer.py" -o "$T/oci_layer.py"
curl -fsSL "https://raw.githubusercontent.com/ohanalabs-ai/github-platform/$GP_SHA/products/devsecops-docker/proof/oci_config.py" -o "$T/oci_config.py"
printf "%s  %s\n" 0380d0375908e9fbc11116fe62a8a2529bcd159a650d7706468d4b581a5728ad "$T/oci_layer.py" 0ade184ec7c550154b9b2c4a80f9572b659473b3aa69a360a6041bbd85d0fc3f "$T/oci_config.py" | shasum -a 256 -c -
BASE=gcr.io/distroless/nodejs24-debian13:nonroot@sha256:8beef58914f2d015cc01f24e8b004761363b7613163049cb7b751eb475cfe5a7
REPO=127.0.0.1:5055/bazel-node-binary-only
mkdir -p .proof
# 2. Per platform, the CI path of the design (§5): layer -> crane append to an ARCHIVE -> config -> digest -> push by digest
for a in amd64 arm64; do
  bazel build //:server --platforms=//:linux_$a
  out="$(bazel info execution_root)/$(bazel cquery //:server --platforms=//:linux_$a --output=files | grep -vE '\.(py|js|cjs)$' | head -1)"
  # --platform refuses an ELF for the other CPU: Bazel reuses one output path for every --platforms value
  python3 -I "$T/oci_layer.py" --platform=linux/$a .proof/layer-$a.tar /app/server="$out":0755 /app/server.runfiles="$out.runfiles"
  echo "base family linux/$a: $(python3 -I "$T/oci_layer.py" --interp=linux/$a "$out" "$out.runfiles")"   # static or cc, from PT_INTERP
  crane append --platform linux/$a -b "$BASE" -f .proof/layer-$a.tar -t local/proof:$a -o .proof/raw-$a.tar
  python3 -I "$T/oci_config.py" .proof/raw-$a.tar .proof/image-$a.tar '{"Entrypoint":["/app/server"],"Env":["BAZEL_BINDIR=."],"WorkingDir":"/app/server.runfiles/_main","ExposedPorts":["8080/tcp"]}'
  d=$(crane digest --tarball .proof/image-$a.tar); echo "$d" > .proof/digest-$a
  crane push .proof/image-$a.tar "$REPO@$d"   # by digest: no per-arch tag
done
# 3. The index. Locally crane writes it to a tag; in CI push.ts PUTs it by digest first (design §5).
crane index append -m "$REPO@$(cat .proof/digest-amd64)" -m "$REPO@$(cat .proof/digest-arm64)" -t "$REPO:proof"
docker run --rm -d -p 127.0.0.1:18210:8080 --platform linux/amd64 "$REPO@$(crane digest $REPO:proof)"
curl --retry 10 --retry-all-errors --retry-delay 1 http://127.0.0.1:18210/healthz   # ok
```

Results on 2026-12-02, rev. 3: the CI path (archive → config → push by digest), the block above run verbatim twice with identical digests:

| What | Value |
|---|---|
| launcher stub linux/amd64 / arm64 | `cdfa709ed80877b301e886d389b5da433836f321037a1e0d65d8e53f6896aaec` / `96b33b12dc71944c1ad336206108e320aba33da29fe3f86e8248172755181f6e` |
| layer linux/amd64 | `sha256:14d1bc44198b60a78e1cf79e567376048d7bf7fbbee61e3e6698d410f697d460` (127,047,680 bytes, `MANIFEST` skipped) |
| layer linux/arm64 | `sha256:30906d94815e0cedff11937cff749ce2ce5057e2929cdfdd44a522d1e7a7d47c` (123,586,560 bytes) |
| image linux/amd64 | `sha256:9b631918e45c2375f605be1dfe10e3907e39c3a41f72ce93c51253186bd7eaec` |
| image linux/arm64 | `sha256:1cd1e0d633bfc8e87af1777ba76db5219861c0db819423e5c7856ccf49249a98` |
| index | `sha256:8219dab83c37d7db33de958c55639f5d63bf62018aa28e21d7a6a5efe9dc2a5e` |
| run | `/healthz` returned `ok` on linux/amd64 and linux/arm64, running as user `65532:65532` |

## What the platform needs for this shape

| Need | Value |
|---|---|
| Find the target | `bazel query 'kind("^js_binary rule$", //...)'`, minus js_binaries used only as tools of a `js_run_binary`, or `bazel-targets` |
| Launcher | Require `use_hermetic_launcher`. If the executable is a bash script (`#!/usr/bin/env bash`), fail with a message naming the flag, or `js_image_layer`. |
| Get the output | The stub plus `<stub>.runfiles`, per platform, with the `MANIFEST` skipped and the ELF guard (the stub and node are both ELF) |
| Image config | `entrypoint` is the stub, `env` is `BAZEL_BINDIR=.`, and `workdir` is `/app/<name>.runfiles/_main`. This is why the design's `image-env` and `workdir` inputs exist. |
| Base image | `gcr.io/distroless/nodejs24-debian13:nonroot`, pinned by digest (owner decision) |
