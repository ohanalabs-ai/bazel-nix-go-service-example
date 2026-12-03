# bazel-nix/: Bazel with Nix toolchains (the example of https://github.com/ohanalabs-ai/github-platform/issues/82)

This is the issue's full example:
- **Bazel** builds the image with rules_go 0.65.0, rules_pkg 1.0.1 and rules_oci 2.0.1.
- **Nix** supplies the **Go toolchain** and the **CA bundle**, through tweag/rules_nixpkgs 0.14.2 (Apache-2.0).
- **One `flake.lock`** pins nixpkgs for both: `nixos-26.11`, Go 1.27.4.

| File | What it does |
|---|---|
| `.bazelversion` | Bazel 7.7.3, the issue's `bazel_7` (rules_nixpkgs tests with 7.x) |
| `.bazelrc` | bzlmod. `--host_platform=@rules_nixpkgs_core//platforms:host` makes the Nix Go toolchain eligible (it is exec-compatible only with `support_nix`). Also a strict action env. |
| `MODULE.bazel` | the rules above. `rules_nixpkgs_core` comes from BCR. `rules_nixpkgs_go` comes from an `archive_override`, because it is not in BCR: tag v0.14.2 = commit `277db3e6…`, plus sha256 and a one-line patch. `nix_repo.flake` reads `//:flake.lock`. `nix_go` provides the toolchain, `nix_pkg.attr("cacert")` the certificates. |
| `MODULE.bazel.lock` | the resolved module graph. Every extension is `general` (not OS- or arch-specific), so one lock serves both runners. CI builds with `--lockfile_mode=error`. |
| `nix_go.bzl` | a module extension around rules_nixpkgs_go's `nixpkgs_go_configure` macro (0.14.2 ships no extension) |
| `patches/rules_nixpkgs_go-out_covdata.patch` | adds `out_covdata = "covdata.exe"` to the Go SDK BUILD that rules_nixpkgs_go generates. rules_go ≥ 0.64 requires it: without it, `go_tool_binary` fails with `at index 2 of outputs, got element of type NoneType`. Drop the patch once upstream sets it. |
| `flake.nix`, `flake.lock` | the issue's devShell (Bazel 7 + Go) on both Linux systems. The lock is the pin Bazel reads too. |
| `BUILD.bazel` | `:server` (go_binary, pure) → layers (binary, Nix CA bundle as `/etc/ssl/certs/ca-certificates.crt`, passwd/group for 65532) → `//:image` (one **host-platform** `oci_image`, from scratch) |

**Why there is no platform transition here**, unlike `bazel/`: Nix toolchains build for the host only.
- CI (`.github/workflows/oci-build-cicd-bazel-nix.yaml`, `builder: bazel-nix`) builds `//:image` natively on `ubuntu-24.04` (amd64) and `ubuntu-24.04-arm` (arm64).
- It pushes both images by digest, then writes one OCI index, as `ghcr.io/ohanalabs-ai/bazel-nix-go-service-example/bazel-nix`.

Build it locally on a Linux host. It needs Nix installed and python3 (rules_pkg 1.0.1 runs `build_tar` with the host Python).

```console
cd bazel-nix
bazel build //:image                 # OCI layout of the host's architecture in bazel-bin/image
bazel run //:load_local
docker run --rm -p 8080:8080 my-service:latest
curl http://localhost:8080/healthz   # ok
```
