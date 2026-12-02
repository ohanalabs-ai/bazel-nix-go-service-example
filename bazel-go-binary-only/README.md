# bazel-go-binary-only/: a `go_binary` and no image rule

**Shape D (Go)** of the Bazel build-coverage design (https://github.com/ohanalabs-ai/github-platform/issues/82). The repo builds a static Go binary with rules_go and has no rules_oci, no rules_pkg, no base image and no Dockerfile. The platform turns the binary into an image.

| File | What it does |
|---|---|
| `.bazelversion` | Bazel 9.3.3. Bzlmod is always on and there is no WORKSPACE. |
| `MODULE.bazel` | rules_go 0.65.0, platforms 1.1.0 and Go SDK 1.26.11. Nothing about images. |
| `MODULE.bazel.lock` | The resolved module graph. `.bazelrc` sets `--lockfile_mode=error`, so a stale lock fails every command in this README. |
| `BUILD.bazel` | `//:server` is a `go_binary` with `pure = "on"`, so it has no cgo and no libc. It also defines `//:linux_amd64` and `//:linux_arm64`. |
| `main.go` | `GET /healthz` returns `ok` on `:8080`. |

## Build and find the artifact

```console
cd bazel-go-binary-only
bazel build //:server --platforms=//:linux_arm64
bazel cquery //:server --platforms=//:linux_arm64 --output=files
# bazel-out/darwin_arm64-fastbuild-ST-2c5af747e1f8/bin/server_/server
file -L "$(bazel cquery //:server --platforms=//:linux_arm64 --output=files)"
# ELF 64-bit LSB executable, ARM aarch64, statically linked, Go BuildID=…
```

Multi-arch is a cross-compile. One host builds both Linux architectures by changing `--platforms`, with no QEMU and no second runner. **The output path is the same for both platforms**: rules_go names the directory after its own settings, not the CPU. The platform must therefore copy the binary out after each per-platform build, before it builds the next platform.

## Proof of packaging strategy (i): crane layers the binary onto distroless

This runs locally on macOS arm64 with Docker. The layer is written by `oci_layer.py`, the platform's **reference** layer writer, which lives in ohanalabs-ai/github-platform at `products/devsecops-docker/proof/`. The commands fetch it at a pinned commit and check its sha256, so this repo carries no packaging code. In CI the platform does this step itself, in TypeScript that must reproduce that file's golden vectors byte for byte. Images are pushed **by digest**, with no per-arch tags, as the platform's IMAGES contract does. Run the commands in `bash`: zsh reads `$REPO:a` as a modifier.

```bash
# 0. Prerequisites: Docker, crane v0.22.1, a local registry (docker run -d -p 127.0.0.1:5055:5000 registry:3), bash.
# 1. The layer writer is the platform's, not this repo's: fetch the reference copy at a pinned commit and check it.
GP_SHA=120d34569fa1759b90c02563e1afcdd23e740cca
LAYER="${TMPDIR:-/tmp}/oci_layer.py"
curl -fsSL "https://raw.githubusercontent.com/ohanalabs-ai/github-platform/$GP_SHA/products/devsecops-docker/proof/oci_layer.py" -o "$LAYER"
echo "0c3e88f2bbea2d93690d7aaf8969523a4dac64e86e6cf0e44c94e37667caf102  $LAYER" | shasum -a 256 -c -
BASE=gcr.io/distroless/static-debian13:nonroot@sha256:8ce6dd87e9823c5b48dcfb2c8604714ccb351ce59607327bcc4957448da279b5
REPO=127.0.0.1:5055/bazel-go-binary-only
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
docker run --rm -d -p 127.0.0.1:18080:8080 --platform linux/amd64 "$REPO@$(crane digest $REPO:proof)"
curl --retry 10 --retry-all-errors --retry-delay 1 http://127.0.0.1:18080/healthz   # ok
```

Results on 2026-12-02 (two runs gave identical digests):

| What | Value |
|---|---|
| binary linux/amd64 | `b400d45d52f3b6ba0eb4f924188618de22dceb19e98126f6b31e1b0b256dc98a` (ELF x86-64, statically linked) |
| binary linux/arm64 | `ba396c7136e01869ac0c8698a13cc559ab29065b2e69f726772e03548d0a7310` (ELF aarch64, statically linked) |
| layer linux/amd64 | `sha256:1a52c1e45b3d46e6ed27e96fec7bbf10ef6e14839a021a4c56b1a8f04bd4a09a` (tar, uncompressed) |
| layer linux/arm64 | `sha256:b32ea6d39e59eb887d99d9dd7cc127069c17432787a9247fd5e6c7fb99728ad0` |
| image linux/amd64 | `sha256:b4357894058c1e8fa5e9c8eb11d054192d8fcd50cf1b85db8e9f0b61d08befa4` |
| image linux/arm64 | `sha256:30dec5f5b3d01f924e4db7d60321251d650c808051725c217455a2c8b9ddee78` |
| index | `sha256:856a3c783d230186fe0eca4c15fd631bad346f5ca1ea1107cdc74c776cda9a09` (linux/amd64 + linux/arm64/v8) |
| run | `/healthz` returned `ok` on both `--platform linux/amd64` and `linux/arm64`, running as user `65532:65532` |

## Strategy (ii) for comparison: a generated overlay module

The platform can also write a throwaway root module outside the repo. That module has `bazel_dep(name = "go_binary_only")` plus a `local_path_override` to this directory, and it adds rules_oci 2.3.5, rules_pkg 1.3.0 and an `oci.pull` of the same distroless digest. It wraps `@go_binary_only//:server` in `pkg_tar`, `oci_image` and `oci_image_index(platforms = …)`. That build also worked: index `sha256:4018f4718da3ed5503b79f27b8bca1335059948217e183a5b2d7c88b9fcadb42`, and `/healthz` returned `ok` on both architectures.

It also showed why strategy (ii) is not the default:
- The repo's `MODULE.bazel.lock` is not used. The overlay is the root module, and its extra dependencies moved `bazel_skylib` from 1.8.2 (this repo's lock) to 1.9.0.
- The binary it built was different: arm64 `b817ac7f…` against `ba396c71…` from the repo's own `bazel build`.
- The image therefore does not contain the binary the repo's own build and tests produce.

## What the platform needs for this shape

| Need | Value |
|---|---|
| Find the target | `bazel query 'kind("go_binary", //...)'`: exactly one result, or the `bazel-binary-target` input (`//:server`) |
| Get the output | `bazel cquery <target> --platforms=<p> --output=files` gives one file. Copy it out per platform. |
| Platforms | The repo's `platform()` targets, or platforms the platform injects. The design doc discusses rules_go's `@rules_go//go/toolchain:linux_{amd64,arm64}`. |
| Base image | `gcr.io/distroless/static-debian13:nonroot`, pinned by digest. That needs `pure = "on"` or `CGO_ENABLED=0`. A cgo binary needs `cc-debian13` instead. |
| Entrypoint / user | `/usr/local/bin/<binary name>`, `65532:65532`, `8080/tcp` from the input or no port |
| SBOM | rules_go writes no module build info, so a scan finds 0 Go packages. See the SBOM item in the design doc. |
