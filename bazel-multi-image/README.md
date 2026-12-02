# bazel-multi-image/: one Bazel module, two images

**Shape A with many images** in the Bazel build-coverage design (https://github.com/ohanalabs-ai/github-platform/issues/82). The module has two services, `//api` and `//worker`, and each has its own rules_oci image index. The platform must find both and build them as a matrix, one image name per target.

| File | What it does |
|---|---|
| `.bazelversion` | Bazel 9.3.3 |
| `MODULE.bazel` | rules_go 0.65.0, rules_oci 2.3.5, rules_pkg 1.3.0, platforms 1.1.0 and Go 1.26.11. `oci.pull` fetches `gcr.io/distroless/static-debian13` by digest `sha256:8ce6dd87…` for linux/amd64 and linux/arm64/v8. |
| `MODULE.bazel.lock` | The resolved module graph. `.bazelrc` sets `--lockfile_mode=error`, so a stale lock fails every command in this README. |
| `image.bzl` | `go_service_image(name, srcs, title)` is the macro both services use. It expands to `go_binary`, then `pkg_tar`, then `oci_image` (`:image_linux`), then `oci_image_index` (`:image`). The index uses rules_oci 2.2+'s `platforms` attribute, so no hand-written transition is needed (compare `../bazel/multi_arch.bzl` on rules_oci 2.0.1). |
| `api/`, `worker/` | Each has a `main.go` (`/healthz` returns `ok api` or `ok worker`) and a `BUILD.bazel` that calls the macro |

## Discovery: which targets are images

```console
cd bazel-multi-image
bazel query 'kind("oci_image_index", //...)'
# //api:image
# //worker:image
bazel query 'kind("oci_image rule", //...)'
# //api:image_linux
# //worker:image_linux                       <- per-platform children: NOT images to publish
bazel query 'kind("oci_image_index", //...) + (kind("oci_image rule", //...) except deps(kind("oci_image_index", //...)))'
# //api:image
# //worker:image                             <- the "root images": what the matrix builds
```

Two things the discovery query must get right:
- `kind()` takes a regex over `"<rule> rule"`. A bare `kind("oci_image", …)` also matches `oci_image_index`, so the pattern needs the trailing ` rule`.
- An `oci_image` that an index consumes is not a separate image. Subtracting `deps(<indexes>)` leaves the roots: every index, plus any stand-alone single-platform `oci_image`.

## Build and run

```bash
bazel build //api:image //worker:image
for s in api worker; do
  layout="$(bazel info execution_root)/$(bazel cquery //$s:image --output=files)"
  crane push "$layout" "127.0.0.1:5055/bazel-multi-image/${s}:latest"
done
docker run --rm -d -p 127.0.0.1:18120:8080 --platform linux/amd64 127.0.0.1:5055/bazel-multi-image/api@sha256:0f7df7fd73a71d316900f31a8405d8d1c6664d8424daa073277fc87c49ac1bbe
curl --retry 10 --retry-all-errors --retry-delay 1 http://127.0.0.1:18120/healthz   # ok api
```

Results on 2026-12-02:

| Target | OCI layout root = pushed digest | Run |
|---|---|---|
| `//api:image` | `sha256:0f7df7fd73a71d316900f31a8405d8d1c6664d8424daa073277fc87c49ac1bbe` | `ok api` on linux/amd64 and linux/arm64, running as user `65532:65532` |
| `//worker:image` | `sha256:5c1f8c5e73f0ed5d8e29320baa38357214efe6e7c5404818f0d0006dbb381c1f` | `ok worker` on linux/amd64 and linux/arm64, running as user `65532:65532` |

The index's arm64 entry is `{os: linux, architecture: arm64, variant: v8}`, copied from the distroless base. A platform check that compares `linux/arm64` as a plain string against `linux/arm64/v8` fails. The check must treat a missing `variant` on arm64 as `v8`, which is the OCI image-index spec's own default. That is how PR https://github.com/ohanalabs-ai/github-platform/pull/84 normalises it.

## What the platform needs for this shape

The build step, `bazel build <target>` and then `cquery --output=files` to get the OCI layout, is the one `oci-build-cicd.yaml` already has. What is missing is the fan-out:
- A **discover** job runs the query above, or reads a `bazel-targets` input that maps each target to an image-name suffix. It emits a matrix of `{target, suffix}`.
- The default suffix is the package path (`//api:image` becomes `api`, and `//services/billing:image` becomes `services-billing`). The image name is then `ghcr.io/<owner>/<repo>/<suffix>`, which already works for one target through `image-name-suffix`.
- Every matrix leg calls the existing build/push path. The concurrency group already includes `bazel-image-target`, so legs do not cancel each other. All legs share one Bazel cache key: the same module and the same lock.
- One Bazel server per leg rebuilds the shared dependencies, such as the Go SDK and stdlib, in each leg. Caching makes that cheap: the disk cache is shared through actions/cache. The alternative, one leg that builds all targets and then pushes each, is cheaper but loses per-image job names. See the trade-offs in the design doc.
