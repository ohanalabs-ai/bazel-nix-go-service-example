# bazel-java-binary-only/: a `java_binary` and no image rule

**Shape D (Java)** of the Bazel build-coverage design (https://github.com/ohanalabs-ai/github-platform/issues/82). The deployable is the implicit `<name>_deploy.jar`: one self-contained jar with `Main-Class` set. The repo has no image rule.

| File | What it does |
|---|---|
| `.bazelversion` | Bazel 9.3.3 |
| `MODULE.bazel` | rules_java 9.9.0 only |
| `MODULE.bazel.lock` | The resolved module graph. `.bazelrc` sets `--lockfile_mode=error`, so a stale lock fails every command in this README. |
| `.bazelrc` | Java 21 language level, with the hermetic `remotejdk_21` as both runtime and tool runtime. The host JDK is never used (this Mac has JDK 24). |
| `BUILD.bazel` | `//:server` is a `java_binary` with `main_class = dev.planeo.healthz.Server`. |
| `src/main/java/…/Server.java` | `GET /healthz` returns `ok` on `:8080`, using the JDK's `com.sun.net.httpserver`. It has no dependencies. |

## Build and find the artifact

```console
cd bazel-java-binary-only
bazel build //:server_deploy.jar            # the deploy jar is an implicit output: it is not built by `bazel build //:server`
bazel cquery //:server_deploy.jar --output=files
# bazel-out/darwin_arm64-fastbuild/bin/server_deploy.jar
unzip -p bazel-bin/server_deploy.jar META-INF/MANIFEST.MF
# Created-By: singlejar
# Main-Class: dev.planeo.healthz.Server
```

The jar does not depend on the architecture, so it is built once. The platform appends the same layer to each platform of the base image index, and no `--platforms` flag is needed. A `java_binary` that uses JNI (native deps) is the exception: it needs a per-platform build, like a `cc_binary`.

## Proof of packaging strategy (i): crane layers the jar onto distroless Java

The setup is the same as in [`../bazel-go-binary-only/`](../bazel-go-binary-only/README.md): a local registry on `127.0.0.1:5055`, crane v0.22.1, and bash. The distroless Java image's entrypoint is `["/usr/bin/java", "-jar"]`, so only the jar path goes into `cmd`.

```bash
# 0. Prerequisites: Docker, crane v0.22.1, a local registry (docker run -d -p 127.0.0.1:5055:5000 registry:3), bash.
# 1. The layer and config writers are the platform's, not this repo's: fetch the reference copies at a pinned
#    commit of ohanalabs-ai/github-platform and check them.
GP_SHA=d951c1391bec6abf0cf685096e44574468443f86
T="${TMPDIR:-/tmp}"
curl -fsSL "https://raw.githubusercontent.com/ohanalabs-ai/github-platform/$GP_SHA/products/devsecops-docker/proof/oci_layer.py" -o "$T/oci_layer.py"
curl -fsSL "https://raw.githubusercontent.com/ohanalabs-ai/github-platform/$GP_SHA/products/devsecops-docker/proof/oci_config.py" -o "$T/oci_config.py"
printf "%s  %s\n" 0380d0375908e9fbc11116fe62a8a2529bcd159a650d7706468d4b581a5728ad "$T/oci_layer.py" 0ade184ec7c550154b9b2c4a80f9572b659473b3aa69a360a6041bbd85d0fc3f "$T/oci_config.py" | shasum -a 256 -c -
BASE=gcr.io/distroless/java21-debian13:nonroot@sha256:128bd878463537eef7771b50fecf68faace9089f654a2d233f1c4f344e6817d9
REPO=127.0.0.1:5055/bazel-java-binary-only
mkdir -p .proof
# 2. Per platform, the CI path of the design (§5): layer -> crane append to an ARCHIVE -> config -> digest -> push by digest
for a in amd64 arm64; do
  bazel build //:server_deploy.jar
  out="$(bazel info execution_root)/$(bazel cquery //:server_deploy.jar --output=files)"
  # one artifact for every platform: no --platforms, no ELF guard
  python3 -I "$T/oci_layer.py" .proof/layer-$a.tar /app/server_deploy.jar="$out":0644
  crane append --platform linux/$a -b "$BASE" -f .proof/layer-$a.tar -t local/proof:$a -o .proof/raw-$a.tar
  python3 -I "$T/oci_config.py" .proof/raw-$a.tar .proof/image-$a.tar '{"Cmd":["/app/server_deploy.jar"],"ExposedPorts":["8080/tcp"]}'
  d=$(crane digest --tarball .proof/image-$a.tar); echo "$d" > .proof/digest-$a
  crane push .proof/image-$a.tar "$REPO@$d"   # by digest: no per-arch tag
done
# 3. The index. Locally crane writes it to a tag; in CI push.ts PUTs it by digest first (design §5).
crane index append -m "$REPO@$(cat .proof/digest-amd64)" -m "$REPO@$(cat .proof/digest-arm64)" -t "$REPO:proof"
docker run --rm -d -p 127.0.0.1:18100:8080 --platform linux/arm64 "$REPO@$(crane digest $REPO:proof)"
curl --retry 10 --retry-all-errors --retry-delay 1 http://127.0.0.1:18100/healthz   # ok
```

Results on 2026-12-02, rev. 3: the CI path (archive → config → push by digest), the block above run verbatim twice with identical digests:

| What | Value |
|---|---|
| deploy jar | `6fc93da35c45aca6e64671a0a744cc71acdce2379734380dcdc7f9f56725dea4` |
| layer (both platforms) | `sha256:474883725c912718e402bb5b0d3028ae35775f105cd193558b5343c5b6806254` |
| image linux/amd64 | `sha256:d8ec20fdd5dd569f6dda3406c42b97f44728ed0a30e6b8a58c4ead53e3cedd45` |
| image linux/arm64 | `sha256:b342f600081e48081ac59e1c26fa884d07d2fbee883054722c670b49f150741d` |
| index | `sha256:e666bdb881f256b8d158621c7ac01eadb1c3a0018f98cf3a33ad51afd9cbfaa7` |
| run | `/healthz` returned `ok` on linux/amd64 and linux/arm64, running as user `65532:65532` |

## What the platform needs for this shape

| Need | Value |
|---|---|
| Find the target | `bazel query 'kind("java_binary", //...)'`. Build `<target>_deploy.jar`, not `<target>`: `bazel build //:server` gives a launcher script plus a runfiles classpath, and neither belongs in an image. |
| Get the output | `bazel cquery <target>_deploy.jar --output=files` gives one file. Build it once. |
| Base image | `gcr.io/distroless/java21-debian13:nonroot` (or `java25-debian13`), pinned by digest. Its major version must be at least `--java_runtime_version`. The platform reads the version from `.bazelrc`, takes it from an input, or defaults to 21. |
| Entrypoint / user | The base keeps `["/usr/bin/java","-jar"]`. `cmd` is `/app/<name>_deploy.jar`, the user is `65532:65532`, and `jvm_flags` from the BUILD file do not apply: the launcher script is not used. They go into a `JAVA_TOOL_OPTIONS` env input. |
| SBOM | Syft identifies Java packages from `META-INF/maven/**/pom.properties` and the jar manifests. This example has no Maven dependencies, so it cannot show whether a merged deploy jar keeps those files for its third-party jars. That is not measured yet: it needs a rules_jvm_external dependency (design doc, SBOM item). |
