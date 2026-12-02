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
# 1. The layer writer is the platform's, not this repo's: fetch the reference copy at a pinned commit and check it.
GP_SHA=120d34569fa1759b90c02563e1afcdd23e740cca
LAYER="${TMPDIR:-/tmp}/oci_layer.py"
curl -fsSL "https://raw.githubusercontent.com/ohanalabs-ai/github-platform/$GP_SHA/products/devsecops-docker/proof/oci_layer.py" -o "$LAYER"
echo "0c3e88f2bbea2d93690d7aaf8969523a4dac64e86e6cf0e44c94e37667caf102  $LAYER" | shasum -a 256 -c -
BASE=gcr.io/distroless/java21-debian13:nonroot@sha256:128bd878463537eef7771b50fecf68faace9089f654a2d233f1c4f344e6817d9
REPO=127.0.0.1:5055/bazel-java-binary-only
mkdir -p .proof
for a in amd64 arm64; do
  bazel build //:server_deploy.jar
  out="$(bazel info execution_root)/$(bazel cquery //:server_deploy.jar --output=files)"
  # one artifact for every platform: no --platforms, no ELF guard
  python3 -I "$LAYER" .proof/layer-$a.tar /app/server_deploy.jar="$out":0644
  # crane append needs a tag: it goes to a scratch repository, and the image is then pushed BY DIGEST to $REPO
  d=$(crane append --platform linux/$a -b "$BASE" -f .proof/layer-$a.tar -t "$REPO-scratch:$a" | sed 's/.*@//')
  ref=$(crane mutate "$REPO-scratch@$d" --cmd /app/server_deploy.jar --user 65532:65532 --exposed-ports 8080/tcp --repo "$REPO")
  echo "${ref#*@}" > .proof/digest-$a
done
crane index append -m "$REPO@$(cat .proof/digest-amd64)" -m "$REPO@$(cat .proof/digest-arm64)" -t "$REPO:proof"
docker run --rm -d -p 127.0.0.1:18100:8080 --platform linux/arm64 "$REPO@$(crane digest $REPO:proof)"
curl --retry 10 --retry-all-errors --retry-delay 1 http://127.0.0.1:18100/healthz   # ok
```

Results on 2026-12-02 (two runs gave identical digests):

| What | Value |
|---|---|
| deploy jar | `6fc93da35c45aca6e64671a0a744cc71acdce2379734380dcdc7f9f56725dea4` |
| layer (both platforms) | `sha256:474883725c912718e402bb5b0d3028ae35775f105cd193558b5343c5b6806254` |
| image linux/amd64 | `sha256:2a74918ecc24be8c8bab097ba44f7f8c5db567a776ba34e6e6e9bcee9e959662` |
| image linux/arm64 | `sha256:14fe1cecc9a69af4b55c3f005922ab55bcdad37f39f469af7e95b0410d046a59` |
| index | `sha256:aa229a27f7bcbee222b06a115c2433dd811388d4080cf0cc2e195060c3d246f4` |
| run | `/healthz` returned `ok` on linux/amd64 and linux/arm64, running as user `65532:65532` |

## What the platform needs for this shape

| Need | Value |
|---|---|
| Find the target | `bazel query 'kind("java_binary", //...)'`. Build `<target>_deploy.jar`, not `<target>`: `bazel build //:server` gives a launcher script plus a runfiles classpath, and neither belongs in an image. |
| Get the output | `bazel cquery <target>_deploy.jar --output=files` gives one file. Build it once. |
| Base image | `gcr.io/distroless/java21-debian13:nonroot` (or `java25-debian13`), pinned by digest. Its major version must be at least `--java_runtime_version`. The platform reads the version from `.bazelrc`, takes it from an input, or defaults to 21. |
| Entrypoint / user | The base keeps `["/usr/bin/java","-jar"]`. `cmd` is `/app/<name>_deploy.jar`, the user is `65532:65532`, and `jvm_flags` from the BUILD file do not apply: the launcher script is not used. They go into a `JAVA_TOOL_OPTIONS` env input. |
| SBOM | Syft identifies Java packages from `META-INF/maven/**/pom.properties` and the jar manifests. This example has no Maven dependencies, so it cannot show whether a merged deploy jar keeps those files for its third-party jars. That is not measured yet: it needs a rules_jvm_external dependency (design doc, SBOM item). |
