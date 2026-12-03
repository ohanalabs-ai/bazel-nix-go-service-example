# nix/: the image built by Nix (phase 1 of https://github.com/ohanalabs-ai/github-platform/issues/82)

This is the same `/healthz` service as `bazel/`, built and packaged by Nix. There is no Dockerfile, no base image and no Docker daemon.

| File | What it does |
|---|---|
| `flake.nix` | `packages.<system>.server` (`buildGoModule`, CGO off), `rootfs` (the same paths as the bazel/ image), `image` (`dockerTools.buildLayeredImage`, `compressor = "none"`), and the issue's `devShell` (Bazel 7 + Go) |
| `flake.lock` | nixpkgs pinned to one commit and `narHash` (`nixos-26.11`, Go 1.27.4) |
| `go.mod`, `main.go` | the issue's app (imports fixed) |
| `rootfs/etc/{passwd,group}` | the `nonroot` user (65532) the image runs as |

The image contains:
- `/usr/local/bin/server`;
- the CA bundle at `/etc/ssl/certs/ca-certificates.crt`;
- `/etc/passwd`;
- their Nix closure (nss-cacert, tzdata, iana-etc, mailcap) under `/nix/store`.

It runs as `65532:65532` on port 8080.

```console
cd nix
nix build .#image --print-out-paths        # an uncompressed Docker image archive
docker load -i "$(nix build .#image --print-out-paths)"
docker run --rm -p 8080:8080 bazel-nix-go-service-example/nix:latest
curl http://localhost:8080/healthz         # ok
```

CI (`.github/workflows/oci-build-cicd-nix.yaml`) calls `oci-build-cicd.yaml` with `builder: nix`.
- It builds `.#image` natively on `ubuntu-24.04` (linux/amd64) and `ubuntu-24.04-arm` (linux/arm64).
- It pushes both images by digest, then the OCI index, as `ghcr.io/ohanalabs-ai/bazel-nix-go-service-example/nix`.
