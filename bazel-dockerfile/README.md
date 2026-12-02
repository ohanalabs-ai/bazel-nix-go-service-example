# bazel-dockerfile/: Bazel builds the binary, a Dockerfile builds the image

**Shape E** of the Bazel build-coverage design (https://github.com/ohanalabs-ai/github-platform/issues/82). The repo keeps a Dockerfile, and the Dockerfile owns the base image, the user and the entrypoint. It does not run Bazel. It `COPY`s a binary that Bazel already built and staged in `dist/linux_<arch>/`. This is common in repos that adopted Bazel for the build but kept their Docker image definition.

| File | What it does |
|---|---|
| `.bazelversion`, `MODULE.bazel`, `MODULE.bazel.lock`, `BUILD.bazel`, `main.go` | The same static `go_binary` `//:server` as [`../bazel-go-binary-only/`](../bazel-go-binary-only/README.md) (Bazel 9.3.3, rules_go 0.65.0, Go 1.26.11) |
| `Dockerfile` | `FROM gcr.io/distroless/static-debian13:nonroot@sha256:8ce6…`, then `COPY dist/linux_${TARGETARCH}/server`, with `USER 65532:65532` and `ENTRYPOINT ["/usr/local/bin/server"]` |
| `.dockerignore` | Only `dist/` goes into the build context |
| `docker-compose.yaml` | One service, `server`, with `build: {context: ., dockerfile: Dockerfile}`. This is what `docker-multiarch-cicd.yaml` bakes. |

## Build (local proof)

```bash
cd bazel-dockerfile
# 1. Bazel: one binary per platform, staged where the Dockerfile expects it
for a in amd64 arm64; do
  bazel build //:server --platforms=//:linux_$a
  mkdir -p dist/linux_$a
  cp -f "$(bazel cquery //:server --platforms=//:linux_$a --output=files)" dist/linux_$a/server
done
# 2. Docker: a multi-platform build; BuildKit sets TARGETARCH per platform
SOURCE_DATE_EPOCH=0 docker buildx build --platform linux/amd64,linux/arm64 --provenance=false --sbom=false \
  --output type=oci,dest=.proof/oci.tar,rewrite-timestamp=true .
mkdir -p .proof/layout && tar -xf .proof/oci.tar -C .proof/layout
crane push .proof/layout 127.0.0.1:5055/bazel-dockerfile:latest
docker run --rm -d -p 127.0.0.1:18140:8080 --platform linux/arm64 127.0.0.1:5055/bazel-dockerfile@sha256:a3971dee5d929ad6dd75b2538fb5c213c66db4a48fecf05aebbd71aebc43f37e
curl --retry 10 --retry-all-errors --retry-delay 1 http://127.0.0.1:18140/healthz   # ok
```

Results on 2026-12-02 (Docker 29.5.2 with its containerd image store; two runs gave identical digests):

| What | Value |
|---|---|
| `dist/linux_amd64/server` | `69aa413688a3de16f46cb9a757212382766b6feb059f3ed11f5d049df207dc04` |
| `dist/linux_arm64/server` | `dfa041e9f883af7e263ed346c2b36ca41010f5cac9dce17b2ac7c9669fcd7fd2` |
| image linux/amd64 | `sha256:844631d1d70d03ae6088119830e80123f2020f6a646a530171ba917bfe781dd3` |
| image linux/arm64 | `sha256:f242205d271a8018ab3e67e8f643184d0d8dbe273425eec8d73738e3430988e2` |
| index (OCI layout root = pushed digest) | `sha256:a3971dee5d929ad6dd75b2538fb5c213c66db4a48fecf05aebbd71aebc43f37e` |
| run | `/healthz` returned `ok` on linux/amd64 and linux/arm64, running as user `65532:65532` |
| bake | `docker compose config -q` passes, and `docker buildx bake --print -f docker-compose.yaml` shows target `server` (context `.`, `Dockerfile`) |

The binaries differ from `../bazel-go-binary-only/`'s only because `main.go` logs a different name.

`SOURCE_DATE_EPOCH=0` plus `rewrite-timestamp=true` is what makes the Docker half reproducible. Without them, BuildKit stamps the build time into the config and the layers.

## What the platform needs for this shape

`docker-multiarch-cicd.yaml` cannot build this today. It runs `docker buildx bake` on a fresh checkout, `dist/` does not exist there, and the `COPY` fails. There are two ways to compose it, and the design doc recommends the first:

1. **`oci-build-cicd.yaml` with `packaging: dockerfile`**. The workflow runs the Bazel step it already has (per platform, `--platforms`, the same cache), stages each output at `dist/linux_<arch>/<name>`, and runs `docker buildx build --output type=oci` into a layout. The existing crane push, tag and attest path then takes over. One job, and the PR, ref and release jobs stay the same.
2. **A `pre-build-command` input on `docker-multiarch-cicd.yaml`** that runs before bake. This is less work in `docker-multiarch-cicd.yaml`, but bake then builds from a context that a script produced, and a script that runs Bazel inside a Docker-pipeline input gets none of the Bazel cache handling.

Inputs needed with option 1: `packaging: dockerfile`, `bazel-binary-target: //:server` (or discovery), `dockerfile: Dockerfile` (default) and `dockerfile-stage-dir: dist` (default). The Dockerfile's naming contract, `dist/linux_${TARGETARCH}/<name>`, is the platform's convention, and it is documented in the design doc.
