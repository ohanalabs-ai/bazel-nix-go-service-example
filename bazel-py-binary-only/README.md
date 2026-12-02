# bazel-py-binary-only/: a `py_binary` and no image rule

**Shape D (Python)** of the Bazel build-coverage design (https://github.com/ohanalabs-ai/github-platform/issues/82). Unlike Go and Java, the deployable is **not one file**. It is the launcher plus its `<name>.runfiles` tree: the sources, the dependencies and the **hermetic CPython** that rules_python selects for the target platform.

| File | What it does |
|---|---|
| `.bazelversion` | Bazel 9.3.3 |
| `MODULE.bazel` | rules_python 2.5.2 and platforms 1.1.0, with a hermetic Python 3.13 toolchain (python-build-standalone) as the default |
| `MODULE.bazel.lock` | The resolved module graph. `.bazelrc` sets `--lockfile_mode=error`, so a stale lock fails every command in this README. |
| `BUILD.bazel` | `//:server` is a `py_binary`. It also defines `//:linux_amd64` and `//:linux_arm64`. |
| `server.py` | `GET /healthz` returns `ok` on `:8080` (standard library only) |

## Build and find the artifact

```console
cd bazel-py-binary-only
bazel build //:server --platforms=//:linux_arm64
bazel cquery //:server --platforms=//:linux_arm64 --output=files
# bazel-out/darwin_arm64-fastbuild/bin/server        <- the launcher (shebang #!/usr/bin/env python3)
# server.py                                          <- the main source, also listed
ls bazel-bin/server.runfiles
# _main  _repo_mapping  MANIFEST  rules_python++python+python_3_13_aarch64-unknown-linux-gnu
```

Facts the platform depends on, observed here:
- Building with `--platforms=//:linux_arm64` on a macOS host puts the **Linux** interpreter in the runfiles: `…python_3_13_aarch64-unknown-linux-gnu/bin/python3` is an ELF aarch64 binary. Multi-arch is a per-platform build, and no Linux runner is needed.
- `cquery --output=files` lists two files. The launcher is the one that is not `.py`, and the runfiles tree is the directory next to it.
- The runfiles mix two kinds of symlink. Bazel's links into the execroot and the source tree are absolute, so the platform must dereference them. rules_python's venv link `_main/_server.venv/bin/python3 -> ../../../<interpreter>/bin/python3` is relative and must stay a link. The platform's layer writer (`oci_layer.py`, fetched in the commands below) keeps a relative link that stays inside the tree and dereferences every other link.
- Size: the runfiles take 317 MB on arm64 and 345 MB on amd64, and the layer tars are 257 MB and 280 MB. The hermetic interpreter accounts for almost all of it: it ships unstripped, with headers and Tcl/Tk. See the trade-offs in the design doc.
- The output path is the same for both platforms, so the platform packs the files right after each per-platform build, with `--platform=linux/<arch>`. That flag refuses any ELF file for the other CPU, which here covers the interpreter and every `.so` in the runfiles.
- **`server.runfiles/MANIFEST` holds absolute paths** into the Bazel output base: `$HOME`, the user and the checkout path. Packing it made the layer depend on the machine. The first version of the layer writer gave `79be33dd…` (amd64) in this checkout and `4a763790…` in a second checkout of the same commit at another path. The current one skips that file and gave `3618dcd4…` in both. A directory-based runfiles tree does not need the manifest.

## Proof of packaging strategy (i): crane layers the runfiles onto distroless cc

The base is **`distroless/cc`, not `distroless/python3`**. The image runs the hermetic interpreter from its own runfiles, and that interpreter needs only glibc. It does not use the base's Python. That avoids a second Python, and it avoids `distroless/python3-debian13`'s `libreadline8t64` (GPL-3). Distroless has no `/usr/bin/env`, so the entrypoint calls the venv interpreter by path. That path, `/app/server.runfiles/_main/_server.venv/bin/python3`, is the same on every architecture.

```bash
# 0. Prerequisites: Docker, crane v0.22.1, a local registry (docker run -d -p 127.0.0.1:5055:5000 registry:3), bash.
# 1. The layer writer is the platform's, not this repo's: fetch the reference copy at a pinned commit and check it.
GP_SHA=120d34569fa1759b90c02563e1afcdd23e740cca
LAYER="${TMPDIR:-/tmp}/oci_layer.py"
curl -fsSL "https://raw.githubusercontent.com/ohanalabs-ai/github-platform/$GP_SHA/products/devsecops-docker/proof/oci_layer.py" -o "$LAYER"
echo "0c3e88f2bbea2d93690d7aaf8969523a4dac64e86e6cf0e44c94e37667caf102  $LAYER" | shasum -a 256 -c -
BASE=gcr.io/distroless/cc-debian13:nonroot@sha256:29ee70762214fe8190cea04ef1c0a84a8365879e047ce8f911ae5a5ab2355fa2
REPO=127.0.0.1:5055/bazel-py-binary-only
mkdir -p .proof
for a in amd64 arm64; do
  bazel build //:server --platforms=//:linux_$a
  out="$(bazel info execution_root)/$(bazel cquery //:server --platforms=//:linux_$a --output=files | grep -vE '\.(py|js|cjs)$' | head -1)"
  # --platform: refuse an ELF for the other CPU (Bazel reuses one output path for every --platforms value)
  python3 -I "$LAYER" --platform=linux/$a .proof/layer-$a.tar /app/server="$out":0755 /app/server.runfiles="$out.runfiles"
  # crane append needs a tag: it goes to a scratch repository, and the image is then pushed BY DIGEST to $REPO
  d=$(crane append --platform linux/$a -b "$BASE" -f .proof/layer-$a.tar -t "$REPO-scratch:$a" | sed 's/.*@//')
  ref=$(crane mutate "$REPO-scratch@$d" --entrypoint /app/server.runfiles/_main/_server.venv/bin/python3,/app/server --user 65532:65532 --exposed-ports 8080/tcp --repo "$REPO")
  echo "${ref#*@}" > .proof/digest-$a
done
crane index append -m "$REPO@$(cat .proof/digest-amd64)" -m "$REPO@$(cat .proof/digest-arm64)" -t "$REPO:proof"
docker run --rm -d -p 127.0.0.1:18110:8080 --platform linux/amd64 "$REPO@$(crane digest $REPO:proof)"
curl --retry 10 --retry-all-errors --retry-delay 1 http://127.0.0.1:18110/healthz   # ok
```

Results on 2026-12-02 (two runs gave identical digests):

| What | Value |
|---|---|
| launcher linux/amd64 / arm64 | `0f451f1fd9903bdd8882b55ad84475387a74735aad6ba406331a798c85df6e87` / `bdbf2a4f567e789c27f4fa718df98847f57635e8f8f9ee19a5dabc66da989e19` |
| layer linux/amd64 | `sha256:3618dcd4b6646015249eee4d9d1e3841a61eeeafa8538f818fe0dfa204634628` (280,012,800 bytes). Identical from a second checkout at another path, with another output base. |
| layer linux/arm64 | `sha256:4a39f9dc3be82c9539cc104316fc4dc0c61deb00caa67be07c6703fd8da56c83` (257,310,720 bytes) |
| image linux/amd64 | `sha256:4a3248127dc4df0b1260ed49b8def8f6e2baa19dcc3a499ea543024fa3c26e8e` |
| image linux/arm64 | `sha256:d76aface511b43bd28eb8314eeceddaa738056f474d54dfcb78bdc335ef16268` |
| index | `sha256:624741a64e410f1d89642129c060bec0f64916dfcbcdf7918c1267be6e2c1015` |
| run | `/healthz` returned `ok` on linux/amd64 and linux/arm64, running as user `65532:65532`. `docker top` shows the process `/app/server.runfiles/_main/_server.venv/bin/python3 /app/server.runfiles/_main/_server_stage2_bootstrap.py`, which is the hermetic interpreter. |

An earlier run put the same files on `gcr.io/distroless/python3-debian13:nonroot@sha256:72de1dda…`, with entrypoint `/usr/bin/python3 /app/server`, and that also returned `ok`. The base's Python only starts the launcher, which then runs the hermetic interpreter anyway. That base brings GPL-3 readline and Sleepycat libdb, and buys nothing.

## What the platform needs for this shape

| Need | Value |
|---|---|
| Find the target | `bazel query 'kind("py_binary", //...)'`, or the `bazel-binary-target` input |
| Get the output | The launcher (the non-`.py` line of `cquery --output=files`) plus `<launcher>.runfiles`, packed per platform right after its build, with the symlink rule above, the `MANIFEST` skipped and the ELF guard |
| Base image | `gcr.io/distroless/cc-debian13:nonroot`, pinned by digest: glibc for the hermetic interpreter, no Python of its own |
| Entrypoint / user | `["/app/<name>.runfiles/_main/_<name>.venv/bin/python3", "/app/<name>"]`, `65532:65532`. That venv path is how rules_python 2.5.2 lays out runfiles. The platform should check that it exists and fail loudly if it does not, rather than assume it. |
| pip dependencies | **Not cross-platform by default.** rules_python's `pip.parse` "by default does not provide cross-platform building support" (https://github.com/bazel-contrib/rules_python/blob/main/docs/pypi/download.md). A repo that cross-builds native wheels must set it up itself, for example `requirements_by_platform` with `download_only`. The platform cannot add that without editing `MODULE.bazel`, which breaks the lock. What the platform can do is run the ELF guard over every `.so`, so a macOS or wrong-arch wheel fails the build instead of shipping. This example has no pip dependencies. |
| Size | It is large. Strategy (ii) with aspect rules_py `py_image_layer` splits the interpreter, the dependencies and the app into separately cached layers. See the design doc. |
