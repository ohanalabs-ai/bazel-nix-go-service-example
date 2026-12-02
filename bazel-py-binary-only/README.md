# bazel-py-binary-only/: a `py_binary` and no image rule

**Shape D (Python)** of the Bazel build-coverage design (https://github.com/ohanalabs-ai/github-platform/issues/82). Unlike Go and Java, the deployable is **not one file**. It is the launcher plus its `<name>.runfiles` tree: the sources, the dependencies and the **hermetic CPython** that rules_python selects for the target platform.

| File | What it does |
|---|---|
| `.bazelversion` | Bazel 9.3.3 |
| `MODULE.bazel` | rules_python 2.5.2 and platforms 1.1.0, with a hermetic Python 3.13 toolchain (python-build-standalone) as the default |
| `MODULE.bazel.lock` | The resolved module graph. `--lockfile_mode=error` passes. |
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
- Size: the runfiles take 317 MB on arm64 and 345 MB on amd64, and the layer tars are 258 MB and 281 MB. The hermetic interpreter accounts for almost all of it: it ships unstripped, with headers and Tcl/Tk. See the trade-offs in the design doc.
- The output path is the same for both platforms, so the platform copies or packs the files after each per-platform build.

## Proof of packaging strategy (i): crane layers the runfiles onto distroless cc

The base is **`distroless/cc`, not `distroless/python3`**. The image runs the hermetic interpreter from its own runfiles, and that interpreter needs only glibc. It does not use the base's Python. That avoids a second Python, and it avoids `distroless/python3-debian13`'s `libreadline8t64` (GPL-3). Distroless has no `/usr/bin/env`, so the entrypoint calls the venv interpreter by path. That path, `/app/server.runfiles/_main/_server.venv/bin/python3`, is the same on every architecture.

```bash
# The layer writer is the platform's, not this repo's: fetch the reference copy at a pinned commit and check it
GP_SHA=8d8b8e6199c33cd6ba98c9375a5f8b5503b931bd
LAYER="${TMPDIR:-/tmp}/oci_layer.py"
curl -fsSL "https://raw.githubusercontent.com/ohanalabs-ai/github-platform/$GP_SHA/products/devsecops-docker/proof/oci_layer.py" -o "$LAYER"
echo "86241b552664946e5c2891246dfd48792edb4927adbd9ab1beb17db0381bba97  $LAYER" | shasum -a 256 -c -
BASE=gcr.io/distroless/cc-debian13:nonroot@sha256:29ee70762214fe8190cea04ef1c0a84a8365879e047ce8f911ae5a5ab2355fa2
REPO=127.0.0.1:5055/bazel-py-binary-only
mkdir -p .proof
for a in amd64 arm64; do
  bazel build //:server --platforms=//:linux_$a
  launcher=$(bazel cquery //:server --platforms=//:linux_$a --output=files | grep -v '\.py$' | head -1)
  bin=$(bazel info bazel-bin --platforms=//:linux_$a)
  python3 -I "$LAYER" .proof/layer-$a.tar "/app/server=$launcher:0755" "/app/server.runfiles=$bin/server.runfiles"
  crane append --platform linux/$a -b "$BASE" -f .proof/layer-$a.tar -t "$REPO:$a"
  crane mutate "$REPO:$a" --entrypoint /app/server.runfiles/_main/_server.venv/bin/python3,/app/server \
    --user 65532:65532 --exposed-ports 8080/tcp -t "$REPO:$a"
done
crane index append -m "$REPO:amd64" -m "$REPO:arm64" -t "$REPO:latest"
docker run --rm -d -p 127.0.0.1:18110:8080 --platform linux/amd64 "$REPO@$(crane digest $REPO:latest)"
curl --retry 10 --retry-all-errors --retry-delay 1 http://127.0.0.1:18110/healthz   # ok
```

Results on 2026-12-02 (two runs gave identical digests):

| What | Value |
|---|---|
| layer linux/amd64 | `sha256:79be33dd46d8a63518da03428a961d32d9ef6b98dc33b5bcfbedd92a0accb706` (280,524,800 bytes) |
| layer linux/arm64 | `sha256:f3f0245de3e6305d3db3cc34b53879eff82f16e221f6683fd8eb5e70bc715426` (257,832,960 bytes) |
| image linux/amd64 | `sha256:6530a0d6a2a45eadbb03560cc2a945d68c4215afc15cad4a303fe05d697e3258` |
| image linux/arm64 | `sha256:d50d5c06261af7674fd38a97b6c4430ce71d766d8e0d264d2993fd5187c2ac90` |
| index | `sha256:d318ccdf12762e1cf4ba4dce2aaf50f4c9d3a260a16a83ea5c2a304740dd419e` |
| run | `/healthz` returned `ok` on linux/amd64 and linux/arm64, running as user `65532:65532`. `docker top` shows the process `/app/server.runfiles/_main/_server.venv/bin/python3 /app/server.runfiles/_main/_server_stage2_bootstrap.py`, which is the hermetic interpreter. |

The same layers on `gcr.io/distroless/python3-debian13:nonroot@sha256:72de1dda…`, with entrypoint `/usr/bin/python3 /app/server`, also returned `ok`, as index `sha256:26e7c52f15872b1064a512117fd498c884498dc8b770f934f59fa6ef162d08c3`. The base's Python only starts the launcher, which then runs the hermetic interpreter anyway. That base brings GPL-3 readline and buys nothing.

## What the platform needs for this shape

| Need | Value |
|---|---|
| Find the target | `bazel query 'kind("py_binary", //...)'`, or the `bazel-binary-target` input |
| Get the output | The launcher (the non-`.py` line of `cquery --output=files`) plus `$(bazel info bazel-bin)/<name>.runfiles`, packed per platform, with the symlink rule above |
| Base image | `gcr.io/distroless/cc-debian13:nonroot`, pinned by digest: glibc for the hermetic interpreter, no Python of its own |
| Entrypoint / user | `["/app/<name>.runfiles/_main/_<name>.venv/bin/python3", "/app/<name>"]`, `65532:65532`. That venv path is how rules_python 2.5.2 lays out runfiles. The platform should check that it exists and fail loudly if it does not, rather than assume it. |
| pip dependencies | `pip.parse` with a lock file (`requirements_lock.txt`), resolved per target platform. Wheels with native code need the Linux wheel for each platform, which rules_python's `pip.parse` selects. This example has no pip dependencies, so this is untested here. |
| Size | It is large. Strategy (ii) with aspect rules_py `py_image_layer` splits the interpreter, the dependencies and the app into separately cached layers. See the design doc. |
