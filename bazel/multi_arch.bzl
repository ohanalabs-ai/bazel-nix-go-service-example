"""multi_arch: build one oci_image for several target platforms (a 1:N platform transition).

rules_oci 2.0.1's oci_image_index has no `platforms` attribute (it arrived in rules_oci 2.2), so this
is the transition from rules_oci 2.0.1's own examples/multi_architecture_image/transition.bzl.
"""

def _multiarch_transition(_settings, attr):
    return [
        {"//command_line_option:platforms": str(platform)}
        for platform in attr.platforms
    ]

multiarch_transition = transition(
    implementation = _multiarch_transition,
    inputs = [],
    outputs = ["//command_line_option:platforms"],
)

def _impl(ctx):
    return DefaultInfo(files = depset(ctx.files.image))

multi_arch = rule(
    implementation = _impl,
    doc = "Builds `image` once per entry of `platforms`; feed it to oci_image_index.",
    attrs = {
        "image": attr.label(cfg = multiarch_transition),
        "platforms": attr.label_list(),
        "_allowlist_function_transition": attr.label(
            default = "@bazel_tools//tools/allowlists/function_transition_allowlist",
        ),
    },
)
