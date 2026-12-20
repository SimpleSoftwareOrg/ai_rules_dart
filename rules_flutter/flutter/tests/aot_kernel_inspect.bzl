"""Test aspect to inspect private `_android_aot_kernel` and `_android_aot_mapping` actions from a `flutter_application`."""

visibility(["//flutter/tests/..."])

AotKernelInspectInfo = provider(
    doc = "Actions collected from the shared Android AOT kernel and its per-ABI mapping inputs.",
    fields = {
        "kernel_actions": "List of actions registered by `_flutter_aot_kernel`.",
        "mapping_actions": "List of actions registered by `_flutter_aot_mapping` across ABIs.",
    },
)

def _inspect_impl(target, ctx):
    kernel_actions = []
    mapping_actions = []
    if ctx.rule.kind == "_flutter_aot_mapping":
        mapping_actions = list(target.actions)
    elif ctx.rule.kind == "_flutter_aot_kernel":
        kernel_actions = list(target.actions)
        mappings = getattr(ctx.rule.attr, "mappings", None)
        if type(mappings) == "list":
            for dep in mappings:
                if AotKernelInspectInfo in dep:
                    mapping_actions.extend(dep[AotKernelInspectInfo].mapping_actions)
        elif mappings != None and AotKernelInspectInfo in mappings:
            mapping_actions = list(mappings[AotKernelInspectInfo].mapping_actions)
    elif ctx.rule.kind == "_flutter_application_rule":
        aot_kernel = getattr(ctx.rule.attr, "aot_kernel", None)
        if type(aot_kernel) == "list":
            aot_kernel = aot_kernel[0] if aot_kernel else None
        if aot_kernel != None and AotKernelInspectInfo in aot_kernel:
            info = aot_kernel[AotKernelInspectInfo]
            kernel_actions = info.kernel_actions
            mapping_actions = info.mapping_actions
    return [AotKernelInspectInfo(
        kernel_actions = kernel_actions,
        mapping_actions = mapping_actions,
    )]

aot_kernel_inspect_aspect = aspect(
    attr_aspects = ["aot_kernel", "mappings"],
    implementation = _inspect_impl,
)
