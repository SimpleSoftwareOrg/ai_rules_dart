"""optlab: the Dart symbols of the App that ships, from the app's own configuration.

An aspect over a flutter_macos_app's `macos_application`: down `additional_contents` to `__<name>_app_framework`, then
`application` to the flutter_application, whose `debug_info` and `obfuscation_map` output groups it collects as
`lab_symbols`. `bazel build --aspects=//:lab_sym.bzl%lab_symbols --output_groups=+lab_symbols //:app_macos` then gives the
files of the AOT action whose dylib is in the app, in the app's configuration: no second build."""

def _impl(target, ctx):
    t = []
    if OutputGroupInfo in target:
        og = target[OutputGroupInfo]
        for g in ("debug_info", "obfuscation_map"):
            if hasattr(og, g):
                t.append(getattr(og, g))
    for a in ("additional_contents", "application", "deps", "frameworks"):
        v = getattr(ctx.rule.attr, a, None)
        if v == None:
            continue
        vs = v.keys() if type(v) == "dict" else (v if type(v) == "list" else [v])
        for d in vs:
            if type(d) == "Target" and OutputGroupInfo in d and hasattr(d[OutputGroupInfo], "lab_symbols"):
                t.append(d[OutputGroupInfo].lab_symbols)
    return [OutputGroupInfo(lab_symbols = depset(transitive = t))]

lab_symbols = aspect(
    implementation = _impl,
    attr_aspects = ["additional_contents", "application", "deps", "frameworks"],
)
