"""go_service_image: the same four targets for every service of this module."""

load("@rules_go//go:def.bzl", "go_binary")
load("@rules_oci//oci:defs.bzl", "oci_image", "oci_image_index")
load("@rules_pkg//pkg:tar.bzl", "pkg_tar")

def go_service_image(name, srcs, title):
    """<name> (go_binary) -> layer -> image_linux (oci_image) -> image (oci_image_index, amd64 + arm64)."""
    go_binary(name = name, srcs = srcs, pure = "on")
    pkg_tar(name = "layer", srcs = [":" + name], mode = "0755", package_dir = "/usr/local/bin")
    oci_image(
        name = "image_linux",
        base = "@distroless_static",
        entrypoint = ["/usr/local/bin/" + name],
        exposed_ports = ["8080/tcp"],
        labels = {
            "org.opencontainers.image.source": "https://github.com/ohanalabs-ai/bazel-nix-go-service-example",
            "org.opencontainers.image.title": title,
        },
        tars = [":layer"],
        user = "65532:65532",
    )

    # rules_oci >= 2.2: oci_image_index builds `images` once per platform (no hand-written transition).
    oci_image_index(
        name = "image",
        images = [":image_linux"],
        platforms = ["//:linux_amd64", "//:linux_arm64"],
    )
