# bazel-workspace-legacy/: a WORKSPACE-only repo (pre-Bzlmod)

**Shape G, legacy** in the Bazel build-coverage design (https://github.com/ohanalabs-ai/github-platform/issues/82). The repo has dependencies in `WORKSPACE`, and it has no `MODULE.bazel` and no `MODULE.bazel.lock`. Many repos still look like this. Bazel 8 stopped reading WORKSPACE by default, and Bazel 9 removed it: https://github.com/bazelbuild/bazel/releases/tag/8.0.0 and https://github.com/bazelbuild/bazel/releases/tag/9.0.0.

| File | What it does |
|---|---|
| `.bazelversion` | Bazel 7.7.3, the last line where WORKSPACE works without extra flags |
| `.bazelrc` | `--noenable_bzlmod` makes it a pure WORKSPACE build. `--enable_workspace` is also set, which a Bazel 8 build needs. |
| `WORKSPACE` | rules_go v0.65.0 through `http_archive`, with its SHA-256 taken from the release's own WORKSPACE snippet (https://github.com/bazel-contrib/rules_go/releases/tag/v0.65.0). It also has `go_register_toolchains(version = "1.26.11")`. |
| `BUILD.bazel` | `//:server` is a `go_binary` (`pure = "on"`) loaded from `@io_bazel_rules_go`, the WORKSPACE name. It also defines `//:linux_amd64` and `//:linux_arm64`. |

## Build

```console
cd bazel-workspace-legacy
bazel build //:server --platforms=//:linux_arm64
bazel cquery //:server --platforms=//:linux_arm64 --output=files
# bazel-out/darwin_arm64-fastbuild-ST-d45aeea7532a/bin/server_/server
```

With Bazel 9, the build fails, as expected:

```console
USE_BAZEL_VERSION=9.3.3 bazel build //:server
# WARNING: --enable_bzlmod is set, but no MODULE.bazel file was found at the workspace root. Bazel will create an empty MODULE.bazel file. …
# ERROR: … No repository visible as '@io_bazel_rules_go' from main repository.
```

That failed Bazel 9 run also **writes a `MODULE.bazel` (a reminder comment, no dependencies) and a `MODULE.bazel.lock`** into the directory. Bazel does that whenever Bzlmod is on and no `MODULE.bazel` exists, on Bazel 7 and 8 too, not only on 9. Here `.bazelrc` turns Bzlmod off, so a later Bazel 7.7.3 build ignores the file. The checkout is dirty anyway, and a platform that tests for `MODULE.bazel` *after* any Bazel call would classify this repo as Bzlmod. That is why the platform must detect the shape before it runs Bazel at all, and fail if a Bazel call creates either file (`git status --porcelain`). The files were deleted after this test.

## Proof of packaging strategy (i)

This is the same layering as [`../bazel-go-binary-only/`](../bazel-go-binary-only/README.md), with the same commands, the fetched `oci_layer.py` and its `--platform` guard, push by digest, and the same distroless digest. The rev. 2 run, with the current layer writer, gave the same digests as rev. 1. WORKSPACE makes no difference to the packaging step: the output is still one static binary per platform.

```bash
# 0. Prerequisites: Docker, crane v0.22.1, a local registry (docker run -d -p 127.0.0.1:5055:5000 registry:3), bash.
# 1. The layer and config writers are the platform's, not this repo's: fetch the reference copies at a pinned
#    commit of ohanalabs-ai/github-platform and check them.
GP_SHA=d951c1391bec6abf0cf685096e44574468443f86
T="${TMPDIR:-/tmp}"
curl -fsSL "https://raw.githubusercontent.com/ohanalabs-ai/github-platform/$GP_SHA/products/devsecops-docker/proof/oci_layer.py" -o "$T/oci_layer.py"
curl -fsSL "https://raw.githubusercontent.com/ohanalabs-ai/github-platform/$GP_SHA/products/devsecops-docker/proof/oci_config.py" -o "$T/oci_config.py"
printf "%s  %s\n" 0380d0375908e9fbc11116fe62a8a2529bcd159a650d7706468d4b581a5728ad "$T/oci_layer.py" 0ade184ec7c550154b9b2c4a80f9572b659473b3aa69a360a6041bbd85d0fc3f "$T/oci_config.py" | shasum -a 256 -c -
BASE=gcr.io/distroless/static-debian13:nonroot@sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5
REPO=127.0.0.1:5055/bazel-workspace-legacy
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
docker run --rm -d -p 127.0.0.1:18150:8080 --platform linux/amd64 "$REPO@$(crane digest $REPO:proof)"
curl --retry 10 --retry-all-errors --retry-delay 1 http://127.0.0.1:18150/healthz   # ok
```

| What | Value |
|---|---|
| layer linux/amd64 | `sha256:f40ba44ca70329b4eac880b56e31c8efa4d35ae08dc7b4e1e0716722a6fa2f6f` |
| layer linux/arm64 | `sha256:e1636f3093967baf4812516fa57b0a7bf00b1656d5885c148ec4906d7183cecc` |
| image linux/amd64 | `sha256:dead29243984dae9a0ea671143e9f676ec47ecf3f368225d05915346c45bf2cc` |
| image linux/arm64 | `sha256:366b0056e65c795a705cdd1c38dd0e3db6d16a824ea9b3fc6ce152b31460e838` |
| index | `sha256:af1812c295346d992be30040b90bfa99db4db39891538a1b1a86ef741fd37c20` |
| run | `/healthz` returned `ok` on linux/amd64 and linux/arm64, running as user `65532:65532` |

## What the platform needs for this shape

- `actions/oci/build.ts` today refuses a context without `MODULE.bazel`. For WORKSPACE it should accept `WORKSPACE` or `WORKSPACE.bazel` **if** `.bazelversion` is at most 8.x. It should fail with a clear message for 9.x and for a missing `.bazelversion`. Today `actions/oci/tools.ts` falls back to its default Bazel (9.3.3) with a warning when `.bazelversion` is missing, and Bazel 9 cannot build WORKSPACE.
- There is no lock file, so `--lockfile_mode=error` does not apply. Reproducibility rests on the `sha256` of each `http_archive`. The platform should warn on an `http_archive` without a `sha256`; Vionix can find those.
- The cache key cannot hash `MODULE.bazel.lock`. It hashes `WORKSPACE` plus `.bazelversion` instead.
- Recommendation: support WORKSPACE for **build and packaging only, on Bazel 7 and 8**, and recommend migrating to Bzlmod (https://bazel.build/external/migration). Do not invest beyond that: Bazel 9 removed WORKSPACE.
