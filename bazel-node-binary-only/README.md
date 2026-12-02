# bazel-node-binary-only/: a rules_js `js_binary` and no image rule

**Shape D (Node)** of the Bazel build-coverage design (https://github.com/ohanalabs-ai/github-platform/issues/82). It uses rules_js (https://github.com/aspect-build/rules_js, Apache-2.0) with **no npm dependencies**, so there is no `pnpm-lock.yaml` and no `npm_translate_lock`. The pnpm-lock shape is `bazel-rules-js-pnpm/`, a separate example.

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

These are the same steps as [`../bazel-go-binary-only/`](../bazel-go-binary-only/README.md), plus two settings the launcher needs outside Bazel. `js_image_layer` sets the same two (https://github.com/aspect-build/rules_js/blob/main/js/private/js_image_layer.bzl):
- `BAZEL_BINDIR=.`, without which the launcher exits with "BAZEL_BINDIR must be set";
- `workdir` set to the runfiles root, `/app/server.runfiles/_main`.

```bash
# 0. Prerequisites: Docker, crane v0.22.1, a local registry (docker run -d -p 127.0.0.1:5055:5000 registry:3), bash.
# 1. The layer writer is the platform's, not this repo's: fetch the reference copy at a pinned commit and check it.
GP_SHA=120d34569fa1759b90c02563e1afcdd23e740cca
LAYER="${TMPDIR:-/tmp}/oci_layer.py"
curl -fsSL "https://raw.githubusercontent.com/ohanalabs-ai/github-platform/$GP_SHA/products/devsecops-docker/proof/oci_layer.py" -o "$LAYER"
echo "0c3e88f2bbea2d93690d7aaf8969523a4dac64e86e6cf0e44c94e37667caf102  $LAYER" | shasum -a 256 -c -
BASE=gcr.io/distroless/nodejs24-debian13:nonroot@sha256:8beef58914f2d015cc01f24e8b004761363b7613163049cb7b751eb475cfe5a7
REPO=127.0.0.1:5055/bazel-node-binary-only
mkdir -p .proof
for a in amd64 arm64; do
  bazel build //:server --platforms=//:linux_$a
  out="$(bazel info execution_root)/$(bazel cquery //:server --platforms=//:linux_$a --output=files | grep -vE '\.(py|js|cjs)$' | head -1)"
  # --platform: refuse an ELF for the other CPU (Bazel reuses one output path for every --platforms value)
  python3 -I "$LAYER" --platform=linux/$a .proof/layer-$a.tar /app/server="$out":0755 /app/server.runfiles="$out.runfiles"
  # crane append needs a tag: it goes to a scratch repository, and the image is then pushed BY DIGEST to $REPO
  d=$(crane append --platform linux/$a -b "$BASE" -f .proof/layer-$a.tar -t "$REPO-scratch:$a" | sed 's/.*@//')
  ref=$(crane mutate "$REPO-scratch@$d" --entrypoint /app/server --env BAZEL_BINDIR=. --workdir /app/server.runfiles/_main --user 65532:65532 --exposed-ports 8080/tcp --repo "$REPO")
  echo "${ref#*@}" > .proof/digest-$a
done
crane index append -m "$REPO@$(cat .proof/digest-amd64)" -m "$REPO@$(cat .proof/digest-arm64)" -t "$REPO:proof"
docker run --rm -d -p 127.0.0.1:18210:8080 --platform linux/amd64 "$REPO@$(crane digest $REPO:proof)"
curl --retry 10 --retry-all-errors --retry-delay 1 http://127.0.0.1:18210/healthz   # ok
```

Results on 2026-12-02 (two runs gave identical digests):

| What | Value |
|---|---|
| launcher stub linux/amd64 / arm64 | `cdfa709ed80877b301e886d389b5da433836f321037a1e0d65d8e53f6896aaec` / `96b33b12dc71944c1ad336206108e320aba33da29fe3f86e8248172755181f6e` |
| layer linux/amd64 | `sha256:14d1bc44198b60a78e1cf79e567376048d7bf7fbbee61e3e6698d410f697d460` (127,047,680 bytes, `MANIFEST` skipped) |
| layer linux/arm64 | `sha256:30906d94815e0cedff11937cff749ce2ce5057e2929cdfdd44a522d1e7a7d47c` (123,586,560 bytes) |
| image linux/amd64 | `sha256:f7409e3c81dc433d14fa9d181f5b75d710defb89061874c6c8bddd49d9f0bc6f` |
| image linux/arm64 | `sha256:40f732cec21296ba61257a2d0cbaf188b2e014a848ca8e9262970896416a8a58` |
| index | `sha256:e1ec565c3762351d41f94a85fd9b978fb8ae1295a6363c56f5a031011367b010` |
| run | `/healthz` returned `ok` on linux/amd64 and linux/arm64, running as user `65532:65532` |

## What the platform needs for this shape

| Need | Value |
|---|---|
| Find the target | `bazel query 'kind("^js_binary rule$", //...)'`, minus js_binaries used only as tools of a `js_run_binary`, or `bazel-targets` |
| Launcher | Require `use_hermetic_launcher`. If the executable is a bash script (`#!/usr/bin/env bash`), fail with a message naming the flag, or `js_image_layer`. |
| Get the output | The stub plus `<stub>.runfiles`, per platform, with the `MANIFEST` skipped and the ELF guard (the stub and node are both ELF) |
| Image config | `entrypoint` is the stub, `env` is `BAZEL_BINDIR=.`, and `workdir` is `/app/<name>.runfiles/_main`. This is why the design's `image-env` and `workdir` inputs exist. |
| Base image | `gcr.io/distroless/nodejs24-debian13:nonroot`, pinned by digest (owner decision) |
