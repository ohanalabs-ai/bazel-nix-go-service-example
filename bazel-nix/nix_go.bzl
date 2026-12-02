"""The Nix Go toolchain as a module extension.

rules_nixpkgs_go 0.14.2 ships the `nixpkgs_go_configure` repository macro, not an extension (the issue's
`@rules_nixpkgs_go//extensions:go.bzl` does not exist). This wraps it, as tweag/rules_nixpkgs's own
examples/toolchains/go/extension.bzl does.
"""

load("@rules_nixpkgs_go//:go.bzl", "nixpkgs_go_configure")

def _nix_go_impl(_module_ctx):
    nixpkgs_go_configure(
        repository = "@nixpkgs",
        attribute_path = "go",  # nixos-26.11: go_1_27
        sdk_name = "nix_go_sdk",
        register = False,  # registered in MODULE.bazel (register_toolchains)
    )

nix_go = module_extension(implementation = _nix_go_impl)
