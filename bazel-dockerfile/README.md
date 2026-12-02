# bazel-dockerfile/: Bazel builds the binary, a Dockerfile builds the image

**Shape E** of the Bazel build-coverage design (https://github.com/ohanalabs-ai/github-platform/issues/82). The repo keeps a Dockerfile, and the Dockerfile owns the base image, the user and the entrypoint. It does not run Bazel. It `COPY`s a binary that Bazel already built and staged in `dist/linux_<arch>/`. This is common in repos that adopted Bazel for the build but kept their Docker image definition.

| File | What it does |
|---|---|
| `.bazelversion`, `MODULE.bazel`, `MODULE.bazel.lock`, `BUILD.bazel`, `main.go` | The same static `go_binary` `//:server` as [`../bazel-go-binary-only/`](../bazel-go-binary-only/README.md) (Bazel 9.3.3, rules_go 0.65.0, Go 1.26.11) |
| `Dockerfile` | `FROM gcr.io/distroless/static-debian13:nonroot@sha256:8ce6…`, then `COPY dist/linux_${TARGETARCH}/server`, with `USER 65532:65532` and `ENTRYPOINT ["/usr/local/bin/server"]` |
| `.dockerignore` | Only `dist/` goes into the build context |
| `docker-compose.yaml` | One service, `server`, with `build: {context: ., dockerfile: Dockerfile}`. This is what `docker-multiarch-cicd.yaml` bakes. |

## Build (local proof)

This is rev. 2 of the proof. It matches what the design specifies for CI:
- a **`docker-container` builder** pinned to BuildKit v0.35.1 by digest;
- an OCI layout **directory** (`tar=false`);
- **no buildx attestations** (`--provenance=false --sbom=false`), so the index holds exactly the two images;
- a **fixed `SOURCE_DATE_EPOCH`**. CI uses the head commit's time (`git log -1 --format=%ct <head-sha>`); the proof pins a constant so this README's digests stay checkable.

The per-arch staging uses the platform's layer writer as a guard only. Its `--platform` check refuses an ELF for the other CPU, because Bazel reuses one output path for every `--platforms` value. Run the commands in bash.

```bash
cd bazel-dockerfile
GP_SHA=d951c1391bec6abf0cf685096e44574468443f86
LAYER="${TMPDIR:-/tmp}/oci_layer.py"
curl -fsSL "https://raw.githubusercontent.com/ohanalabs-ai/github-platform/$GP_SHA/products/devsecops-docker/proof/oci_layer.py" -o "$LAYER"
echo "0380d0375908e9fbc11116fe62a8a2529bcd159a650d7706468d4b581a5728ad  $LAYER" | shasum -a 256 -c -
# 1. Bazel: one binary per platform, staged where the Dockerfile expects it, checked for its CPU
for a in amd64 arm64; do
  bazel build //:server --platforms=//:linux_$a
  mkdir -p dist/linux_$a
  cp -f "$(bazel info execution_root)/$(bazel cquery //:server --platforms=//:linux_$a --output=files)" dist/linux_$a/server
  python3 -I "$LAYER" --platform=linux/$a "${TMPDIR:-/tmp}/guard-$a.tar" /x=dist/linux_$a/server:0755
done
# 2. Docker: a multi-platform build on a pinned docker-container builder; BuildKit sets TARGETARCH per platform
docker buildx create --name bazel-coverage --driver docker-container \
  --driver-opt image=moby/buildkit:v0.35.1@sha256:baf6138eb8c37644800c7c913fba051e840ebb9ba13eaf92d92ef9a1712d0b4c
SOURCE_DATE_EPOCH=1764633600 docker buildx build --builder bazel-coverage --platform linux/amd64,linux/arm64 \
  --provenance=false --sbom=false --output type=oci,dest=.proof/layout,tar=false,rewrite-timestamp=true .
crane push .proof/layout 127.0.0.1:5055/bazel-dockerfile:proof
docker run --rm -d -p 127.0.0.1:18140:8080 --platform linux/arm64 127.0.0.1:5055/bazel-dockerfile@sha256:a53a5af489d15777aeac3661e296ab31931c8fb1e293fdb73df3e8d499d4f074
curl --retry 10 --retry-all-errors --retry-delay 1 http://127.0.0.1:18140/healthz   # ok
```

Results on 2026-12-02 (two runs gave identical digests):

| What | Value |
|---|---|
| `dist/linux_amd64/server` | `69aa413688a3de16f46cb9a757212382766b6feb059f3ed11f5d049df207dc04` |
| `dist/linux_arm64/server` | `dfa041e9f883af7e263ed346c2b36ca41010f5cac9dce17b2ac7c9669fcd7fd2` |
| image linux/amd64 | `sha256:ea2dcda6825b07b83357e55b66eff06312cf52be8ed78ba0fc701fc0bbcf99b3` |
| image linux/arm64 | `sha256:27782e3042e840d9a8e2fd3e14592a76bfee7e969e170c71f25b53a32f9756b2` |
| index (OCI layout root = pushed digest) | `sha256:a53a5af489d15777aeac3661e296ab31931c8fb1e293fdb73df3e8d499d4f074` |
| run | `/healthz` returned `ok` on linux/amd64 and linux/arm64, running as user `65532:65532` |
| bake | `docker compose config -q` passes, and `docker buildx bake --print -f docker-compose.yaml` shows target `server` (context `.`, `Dockerfile`) |

The first proof (rev. 1) used Docker's default builder with the containerd image store, `SOURCE_DATE_EPOCH=0` and a tar output. It gave index `sha256:a3971dee…`: amd64 `f242205d…` and arm64 `844631d1…`. The rev. 1 README had those two per-arch digests swapped. The binaries differ from `../bazel-go-binary-only/`'s only because `main.go` logs a different name.

`SOURCE_DATE_EPOCH` plus `rewrite-timestamp=true` is what makes the Docker half reproducible. Without them, BuildKit stamps the build time into the config and the layers.

## What the platform needs for this shape

`docker-multiarch-cicd.yaml` cannot build this today. It runs `docker buildx bake` on a fresh checkout, `dist/` does not exist there, and the `COPY` fails. There are two ways to compose it, and the design doc recommends the first:

1. **`oci-build-cicd.yaml` with `packaging: dockerfile`**. The workflow runs the Bazel step it already has (per platform, `--platforms`, the same cache), stages each output at `dist/linux_<arch>/<name>`, and runs `docker buildx build --output type=oci` into a layout. The existing crane push, tag and attest path then takes over. One job, and the PR, ref and release jobs stay the same.
2. **A `pre-build-command` input on `docker-multiarch-cicd.yaml`** that runs before bake. This is less work in `docker-multiarch-cicd.yaml`, but bake then builds from a context that a script produced, and a script that runs Bazel inside a Docker-pipeline input gets none of the Bazel cache handling.

Inputs needed with option 1 (design rev. 3, §3 E): `packaging: dockerfile` (shape E is never auto-detected) and `bazel-targets: //:server` (the binaries to stage). The Dockerfile name (`Dockerfile`) and the stage directory (`dist`) are fixed. The Dockerfile's naming contract, `dist/linux_${TARGETARCH}/<name>`, is the platform's convention, and it is documented in the design doc.
