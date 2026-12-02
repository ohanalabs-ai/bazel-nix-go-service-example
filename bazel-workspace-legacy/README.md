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

| What | Value |
|---|---|
| layer linux/amd64 | `sha256:f40ba44ca70329b4eac880b56e31c8efa4d35ae08dc7b4e1e0716722a6fa2f6f` |
| layer linux/arm64 | `sha256:e1636f3093967baf4812516fa57b0a7bf00b1656d5885c148ec4906d7183cecc` |
| image linux/amd64 | `sha256:15046f3560f5a0a7d195bab3f9f530114860d86c561b5cc6baa725f94f63e1e1` |
| image linux/arm64 | `sha256:07fe8c6135228c476e274b519069729fdca7b8e8f7d03ca71c695ff5ffd8c450` |
| index | `sha256:274d88a67aa12c147e1b9a0cca4063b5b459cd4b97406cff9f8771137ab9766e` |
| run | `/healthz` returned `ok` on linux/amd64 and linux/arm64, running as user `65532:65532` |

## What the platform needs for this shape

- `actions/oci/build.ts` today refuses a context without `MODULE.bazel`. For WORKSPACE it should accept `WORKSPACE` or `WORKSPACE.bazel` **if** `.bazelversion` is at most 8.x. It should fail with a clear message for 9.x and for a missing `.bazelversion`. Today `actions/oci/tools.ts` falls back to its default Bazel (9.3.3) with a warning when `.bazelversion` is missing, and Bazel 9 cannot build WORKSPACE.
- There is no lock file, so `--lockfile_mode=error` does not apply. Reproducibility rests on the `sha256` of each `http_archive`. The platform should warn on an `http_archive` without a `sha256`; Vionix can find those.
- The cache key cannot hash `MODULE.bazel.lock`. It hashes `WORKSPACE` plus `.bazelversion` instead.
- Recommendation: support WORKSPACE for **build and packaging only, on Bazel 7 and 8**, and recommend migrating to Bzlmod (https://bazel.build/external/migration). Do not invest beyond that: Bazel 9 removed WORKSPACE.
