"""Analysis tests for `--@rules_flutter//flutter:android_abis` debug ABI narrowing."""

load("@bazel_skylib//lib:unittest.bzl", "analysistest", "asserts", "unittest")
load("//flutter:providers.bzl", "FlutterBundleInfo")
load(
    "//flutter/private/android_model:targets.bzl",
    "internal_for_test",
    "rules_for_test",
    "select_abi_target_for_test",
    "select_abi_when_explicit_for_test",
    "select_first_bundle_for_test",
    "wrap_group_for_test",
)

visibility(["//flutter/tests/..."])

_FLAG = str(Label("//flutter:android_abis"))
_FIXTURE = ":"
_KERNEL_ENTRY = "assets/flutter_assets/kernel_blob.bin"

def _input_paths(action):
    return [f.path for f in action.inputs.to_list()]

def _apk_action(env):
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "RdfApk"]
    asserts.equals(env, 1, len(actions), "expected one RdfApk action")
    return actions[0] if actions else None

def _bundle_action(env):
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "RdfBundle"]
    asserts.equals(env, 1, len(actions), "expected one RdfBundle action")
    return actions[0] if actions else None

def _native_assets_action(env):
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "RdfNativeAssets"]
    asserts.equals(env, 1, len(actions), "expected one RdfNativeAssets action")
    return actions[0] if actions else None

def _assert_abi_inputs(env, paths, present_abis, absent_abis):
    for abi in present_abis:
        ident = abi.replace("-", "_")
        asserts.true(
            env,
            any(["/libdummy.so" in p and ("/" + abi + "/") in p for p in paths]),
            "expected stripped %s libdummy.so in inputs, got %s" % (abi, [p for p in paths if "libdummy" in p]),
        )
        asserts.true(
            env,
            any([("_bundle_" + ident + "_native_dir.zip") in p for p in paths]),
            "expected %s native_dir zip in inputs, got %s" % (abi, [p for p in paths if "native_dir" in p]),
        )
    for abi in absent_abis:
        ident = abi.replace("-", "_")
        asserts.false(
            env,
            any([("/" + abi + "/libdummy.so") in p for p in paths]),
            "unexpected %s libdummy.so in inputs" % abi,
        )
        asserts.false(
            env,
            any([("_bundle_" + ident + "_native_dir.zip") in p for p in paths]),
            "unexpected %s native_dir zip in inputs" % abi,
        )

def _apk_abis_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _apk_action(env)
    if action:
        paths = _input_paths(action)
        _assert_abi_inputs(env, paths, ctx.attr.present_abis, ctx.attr.absent_abis)
    return analysistest.end(env)

def _bundle_abis_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _bundle_action(env)
    if action:
        _assert_abi_inputs(env, _input_paths(action), ctx.attr.present_abis, ctx.attr.absent_abis)
    return analysistest.end(env)

def _split_dart_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _apk_action(env)
    if action:
        paths = _input_paths(action)
        assets = [p for p in paths if p.endswith("flutter_app_flutter_assets")]
        asserts.equals(env, 1, len(assets), "expected one flutter_assets dir, got %s" % assets)
    return analysistest.end(env)

def _whole_apk_kernel_test_impl(ctx):
    """The whole debug APK stores the kernel from where it is built; no copy or zip part of it is an input."""
    env = analysistest.begin(ctx)
    action = _apk_action(env)
    if action:
        argv = action.argv
        kernels = [argv[i + 1] for i in range(len(argv) - 1) if argv[i] == "--stored-file" and argv[i + 1].startswith(_KERNEL_ENTRY + "=")]
        asserts.equals(env, 1, len(kernels), "expected the kernel as one stored file in %s" % argv)
        paths = _input_paths(action)
        asserts.true(env, any([p.endswith("/dbg_app_dart.zip") for p in paths]), "expected the zip part of the assets in %s" % paths)
        asserts.false(env, any([p.endswith("/dbg_app_dart_kernel.zip") or p.endswith("_debug_flutter_assets") for p in paths]), "unexpected copy of the kernel in %s" % paths)
    return analysistest.end(env)

def _assets_zip_test_impl(ctx):
    """The zip part of the assets has the snapshots and not the kernel, so a Dart edit does not make it again."""
    env = analysistest.begin(ctx)
    actions = [a for a in analysistest.target_actions(env) if a.mnemonic == "RdfZip"]
    asserts.equals(env, 1, len(actions), "expected one RdfZip action")
    if actions:
        entries = [a.split("=")[0] for a in actions[0].argv]
        for snapshot in ("vm_snapshot_data", "isolate_snapshot_data"):
            asserts.true(env, "assets/flutter_assets/" + snapshot in entries, "expected %s in %s" % (snapshot, entries))
        paths = _input_paths(actions[0])
        asserts.false(env, _KERNEL_ENTRY in entries or any([p.endswith(".dill") or p.endswith("_debug_flutter_assets") for p in paths]), "unexpected kernel in %s" % paths)
    return analysistest.end(env)

def _bundle_kernel_test_impl(ctx):
    """The app bundle of a debug build has the assets and the kernel, each as a zip part."""
    env = analysistest.begin(ctx)
    action = _bundle_action(env)
    if action:
        paths = _input_paths(action)
        for part in ("/dbg_app_dart.zip", "/dbg_app_dart_kernel.zip"):
            asserts.true(env, any([p.endswith(part) for p in paths]), "expected %s in %s" % (part, paths))
    return analysistest.end(env)

def _native_assets_manifest_test_impl(ctx):
    env = analysistest.begin(ctx)
    action = _native_assets_action(env)
    if action:
        paths = _input_paths(action)
        assets = [p for p in paths if p.endswith("flutter_app_flutter_assets")]
        asserts.equals(
            env,
            ctx.attr.expected_count,
            len(assets),
            "expected %d flutter_assets dir(s) in RdfNativeAssets, got %s" % (ctx.attr.expected_count, assets),
        )
    return analysistest.end(env)

def _native_assets_direct_manifests_test_impl(ctx):
    """Non-narrow_debug multi-ABI builds merge direct native_assets_manifest files instead of FlutterAssets dirs."""
    env = analysistest.begin(ctx)
    action = _native_assets_action(env)
    if action:
        paths = _input_paths(action)
        dirs = [p for p in paths if p.endswith("flutter_app_flutter_assets")]
        asserts.equals(
            env,
            [],
            dirs,
            "release/profile RdfNativeAssets should not depend on per-ABI FlutterAssets dirs, got %s" % dirs,
        )
        manifests = [p for p in paths if p.endswith(".native_assets.json")]
        asserts.equals(
            env,
            ctx.attr.expected_count,
            len(manifests),
            "expected %d .native_assets.json input(s) in RdfNativeAssets, got %s" % (ctx.attr.expected_count, manifests),
        )
    return analysistest.end(env)

def _files_empty_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    files = [f.basename for f in target[DefaultInfo].files.to_list()]
    if ctx.attr.expect_empty:
        asserts.equals(env, [], files, "expected empty files when ABI is pruned")
    else:
        asserts.true(env, len(files) > 0, "expected non-empty files when ABI is selected")
    return analysistest.end(env)

def _first_bundle_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    groups = target[OutputGroupInfo]
    files = groups.flutter_assets if hasattr(groups, "flutter_assets") else target[DefaultInfo].files
    assets = [f.path for f in files.to_list()]
    asserts.equals(env, 1, len(assets))
    if assets:
        asserts.true(
            env,
            ctx.attr.expected_asset_cpu in assets[0],
            "expected first_bundle for %s, got %s" % (ctx.attr.expected_asset_cpu, assets[0]),
        )
    return analysistest.end(env)

def _bundle_info_test_impl(ctx):
    env = analysistest.begin(ctx)
    target = analysistest.target_under_test(env)
    asserts.true(env, FlutterBundleInfo in target, "expected FlutterBundleInfo")
    if FlutterBundleInfo in target:
        info = target[FlutterBundleInfo]
        asserts.equals(env, "android", info.platform)
        asserts.equals(env, "debug", info.mode)
        asserts.true(env, info.bundle.basename.endswith(ctx.attr.extension), "unexpected bundle %s" % info.bundle.basename)
        asserts.equals(env, ctx.attr.expected_cpu, info.application.target_cpu, "FlutterBundleInfo describes the wrong ABI bundle")
    return analysistest.end(env)

def _failure_test_impl(ctx):
    env = analysistest.begin(ctx)
    for msg in ctx.attr.messages:
        asserts.expect_failure(env, msg)
    return analysistest.end(env)

_APK_ATTRS = {
    "present_abis": attr.string_list(mandatory = True),
    "absent_abis": attr.string_list(mandatory = True),
}

_apk_default_test = analysistest.make(_apk_abis_test_impl, attrs = _APK_ATTRS)
_apk_x64_test = analysistest.make(_apk_abis_test_impl, attrs = _APK_ATTRS, config_settings = {_FLAG: ["x86_64"]})
_apk_subset_test = analysistest.make(_apk_abis_test_impl, attrs = _APK_ATTRS, config_settings = {_FLAG: ["arm64-v8a", "x86_64"]})

_bundle_x64_test = analysistest.make(
    _bundle_abis_test_impl,
    attrs = {"present_abis": attr.string_list(mandatory = True), "absent_abis": attr.string_list(mandatory = True)},
    config_settings = {_FLAG: ["x86_64"]},
)

_split_dart_x64_test = analysistest.make(
    _split_dart_test_impl,
    config_settings = {_FLAG: ["x86_64"]},
)

_whole_apk_kernel_test = analysistest.make(_whole_apk_kernel_test_impl)
_assets_zip_test = analysistest.make(_assets_zip_test_impl)
_bundle_kernel_test = analysistest.make(_bundle_kernel_test_impl)

_native_assets_default_test = analysistest.make(
    _native_assets_manifest_test_impl,
    attrs = {"expected_count": attr.int(mandatory = True)},
)
_native_assets_x64_test = analysistest.make(
    _native_assets_manifest_test_impl,
    attrs = {"expected_count": attr.int(mandatory = True)},
    config_settings = {_FLAG: ["x86_64"]},
)
_native_assets_subset_test = analysistest.make(
    _native_assets_manifest_test_impl,
    attrs = {"expected_count": attr.int(mandatory = True)},
    config_settings = {_FLAG: ["arm64-v8a", "x86_64"]},
)
_native_assets_direct_test = analysistest.make(
    _native_assets_direct_manifests_test_impl,
    attrs = {"expected_count": attr.int(mandatory = True)},
)

_sel_default_test = analysistest.make(_files_empty_test_impl, attrs = {"expect_empty": attr.bool(mandatory = True)})
_sel_x64_test = analysistest.make(_files_empty_test_impl, attrs = {"expect_empty": attr.bool(mandatory = True)}, config_settings = {_FLAG: ["x86_64"]})
_sel_subset_test = analysistest.make(_files_empty_test_impl, attrs = {"expect_empty": attr.bool(mandatory = True)}, config_settings = {_FLAG: ["arm64-v8a", "x86_64"]})

_first_bundle_x64_test = analysistest.make(
    _first_bundle_test_impl,
    attrs = {"expected_asset_cpu": attr.string(mandatory = True)},
    config_settings = {_FLAG: ["x86_64"]},
)
_first_bundle_subset_test = analysistest.make(
    _first_bundle_test_impl,
    attrs = {"expected_asset_cpu": attr.string(mandatory = True)},
    config_settings = {_FLAG: ["arm64-v8a", "x86_64"]},
)

_BUNDLE_INFO_ATTRS = {
    "expected_cpu": attr.string(mandatory = True),
    "extension": attr.string(mandatory = True),
}
_bundle_info_default_test = analysistest.make(_bundle_info_test_impl, attrs = _BUNDLE_INFO_ATTRS)
_bundle_info_x64_test = analysistest.make(_bundle_info_test_impl, attrs = _BUNDLE_INFO_ATTRS, config_settings = {_FLAG: ["x86_64"]})
_bundle_info_subset_test = analysistest.make(_bundle_info_test_impl, attrs = _BUNDLE_INFO_ATTRS, config_settings = {_FLAG: ["arm64-v8a", "x86_64"]})

_failure_arm64_test = analysistest.make(
    _failure_test_impl,
    expect_failure = True,
    attrs = {"messages": attr.string_list(mandatory = True)},
    config_settings = {_FLAG: ["arm64-v8a"]},
)
_failure_bogus_test = analysistest.make(
    _failure_test_impl,
    expect_failure = True,
    attrs = {"messages": attr.string_list(mandatory = True)},
    config_settings = {_FLAG: ["bogus"]},
)

def _internal_helpers_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, [], ctx.attr.problems, "\n".join(ctx.attr.problems))
    return unittest.end(env)

_internal_helpers_test = unittest.make(
    _internal_helpers_test_impl,
    attrs = {"problems": attr.string_list(mandatory = True)},
)

def _untagged_internal_wrapper_test_impl(ctx):
    env = unittest.begin(ctx)
    calls = []

    def record(**kwargs):
        calls.append(kwargs)

    wrapped_alias = internal_for_test(record)
    wrapped_fg = internal_for_test(record)

    select_abi_target_for_test("app_sel_native_x86_64", "x86_64", ":t", ":empty", wrapped_alias)
    select_abi_when_explicit_for_test("app_sel_native_arm64", "arm64-v8a", ":t", ":empty", wrapped_alias)
    select_first_bundle_for_test("app", ["armeabi-v7a", "arm64-v8a", "x86_64"], wrapped_alias)
    wrap_group_for_test("app_all_symbols_x86_64", [":a", ":b"], wrapped_fg)
    select_abi_target_for_test("custom_sel", "x86_64", ":t", ":empty", wrapped_alias, tags = ["custom"])

    asserts.true(env, len(calls) == 9, "expected 9 wrapped calls, got %d" % len(calls))
    for call in calls:
        asserts.equals(env, ["//visibility:private"], call.get("visibility"), "expected private visibility on %s" % call.get("name"))
        asserts.true(env, "manual" in (call.get("tags") or []), "expected manual tag on %s" % call.get("name"))
    custom_calls = [c for c in calls if str(c.get("name", "")).startswith("custom_sel")]
    asserts.equals(env, 2, len(custom_calls))
    for call in custom_calls:
        asserts.true(env, "custom" in (call.get("tags") or []), "expected caller tag preserved on %s" % call.get("name"))
    return unittest.end(env)

_untagged_internal_wrapper_test = unittest.make(_untagged_internal_wrapper_test_impl)

def android_debug_abis_test_suite(name):
    """Declares analysis tests for `--@rules_flutter//flutter:android_abis`.

    Args:
      name: test suite name.
    """
    tests = []

    def add(suffix, rule, target, **kwargs):
        t = "%s_%s" % (name, suffix)
        rule(name = t, target_under_test = _FIXTURE + target, **kwargs)
        tests.append(t)

    # 1. Default (unset flag): all 3 ABIs in plain APK and seed APK.
    add("default_apk", _apk_default_test, "dbg_app_apk", present_abis = ["armeabi-v7a", "arm64-v8a", "x86_64"], absent_abis = [])
    add("default_seed_apk", _apk_default_test, "dbg_app_apk_seed", present_abis = ["armeabi-v7a", "arm64-v8a", "x86_64"], absent_abis = [])
    add("default_native_assets", _native_assets_default_test, "dbg_app_native_assets_manifest", expected_count = 3)
    add("whole_apk_kernel", _whole_apk_kernel_test, "dbg_app_apk")
    add("assets_zip", _assets_zip_test, "dbg_app_dart")
    add("debug_bundle_kernel", _bundle_kernel_test, "dbg_app_bundle")

    # 2. Single ABI (`x86_64`): plain APK, seed APK, base split, dart split, and pruning checks.
    add("x64_apk", _apk_x64_test, "dbg_app_apk", present_abis = ["x86_64"], absent_abis = ["armeabi-v7a", "arm64-v8a"])
    add("x64_seed_apk", _apk_x64_test, "dbg_app_apk_seed", present_abis = ["x86_64"], absent_abis = ["armeabi-v7a", "arm64-v8a"])
    add("x64_base_split", _apk_x64_test, "dbg_app_base", present_abis = ["x86_64"], absent_abis = ["armeabi-v7a", "arm64-v8a"])
    add("x64_dart_split", _split_dart_x64_test, "dbg_app_split_dart")
    add("x64_first_bundle", _first_bundle_x64_test, "dbg_app_first_bundle", expected_asset_cpu = "x86_64")
    add("x64_native_assets", _native_assets_x64_test, "dbg_app_native_assets_manifest", expected_count = 1)

    # FlutterBundleInfo of a narrowed debug APK and AAB describes the active ABI's bundle (Dart's `x64`), not
    # the first of the app's ABIs (`arm`, as without the flag).
    add("default_apk_bundle_info", _bundle_info_default_test, "dbg_app_apk", expected_cpu = "arm", extension = ".apk")
    add("x64_apk_bundle_info", _bundle_info_x64_test, "dbg_app_apk", expected_cpu = "x64", extension = ".apk")
    add("x64_aab_bundle_info", _bundle_info_x64_test, "dbg_app_bundle", expected_cpu = "x64", extension = ".aab")
    add("subset_apk_bundle_info", _bundle_info_subset_test, "dbg_app_apk", expected_cpu = "arm64", extension = ".apk")
    add("x64_prunes_arm32_native", _sel_x64_test, "dbg_app_sel_native_armeabi_v7a", expect_empty = True)
    add("x64_prunes_arm64_native", _sel_x64_test, "dbg_app_sel_native_arm64_v8a", expect_empty = True)
    add("x64_keeps_x64_native", _sel_x64_test, "dbg_app_sel_native_x86_64", expect_empty = False)
    add("x64_prunes_arm32_dirs", _sel_x64_test, "dbg_app_sel_dirs_armeabi_v7a", expect_empty = True)
    add("x64_prunes_arm64_dirs", _sel_x64_test, "dbg_app_sel_dirs_arm64_v8a", expect_empty = True)
    add("x64_keeps_x64_dirs", _sel_x64_test, "dbg_app_sel_dirs_x86_64", expect_empty = False)

    # 3. Subset (`arm64-v8a,x86_64`): preserves intersection and drops armeabi-v7a.
    add("subset_apk", _apk_subset_test, "dbg_app_apk", present_abis = ["arm64-v8a", "x86_64"], absent_abis = ["armeabi-v7a"])
    add("subset_seed_apk", _apk_subset_test, "dbg_app_apk_seed", present_abis = ["arm64-v8a", "x86_64"], absent_abis = ["armeabi-v7a"])
    add("subset_first_bundle", _first_bundle_subset_test, "dbg_app_first_bundle", expected_asset_cpu = "arm64")
    add("subset_native_assets", _native_assets_subset_test, "dbg_app_native_assets_manifest", expected_count = 2)
    add("subset_prunes_arm32", _sel_subset_test, "dbg_app_sel_native_armeabi_v7a", expect_empty = True)

    # 4. Model without ndk_abi_filters (`empty_abis_dbg_app`): narrows to `x86_64` when requested.
    add("empty_model_x64_apk", _apk_x64_test, "empty_abis_dbg_app_apk", present_abis = ["x86_64"], absent_abis = ["armeabi-v7a", "arm64-v8a"])
    add("empty_model_x64_drops_unfiltered", _sel_x64_test, "empty_abis_dbg_app_sel_native_unfiltered", expect_empty = True)
    add("empty_model_default_keeps_unfiltered", _sel_default_test, "empty_abis_dbg_app_sel_native_unfiltered", expect_empty = False)
    add("empty_model_default_drops_explicit_x64", _sel_default_test, "empty_abis_dbg_app_sel_native_x86_64", expect_empty = True)

    # 5. Empty intersection errors loudly, naming flag ABIs and target ABIs.
    add("empty_intersection_disjoint", _failure_arm64_test, "x64_only_dbg_app_apk", messages = ["android_abis=arm64-v8a", "x86_64"])
    add("empty_intersection_disjoint_seed", _failure_arm64_test, "x64_only_dbg_app_apk_seed", messages = ["android_abis=arm64-v8a", "x86_64"])
    add("empty_intersection_unknown", _failure_bogus_test, "dbg_app_apk", messages = ["android_abis=bogus", "armeabi-v7a, arm64-v8a, x86_64"])
    add("empty_intersection_unknown_base", _failure_bogus_test, "dbg_app_base", messages = ["android_abis=bogus", "armeabi-v7a, arm64-v8a, x86_64"])

    # 6. Release and profile ignore `--@rules_flutter//flutter:android_abis` and merge direct ABI manifests.
    add("release_ignores_flag_apk", _apk_x64_test, "rel_app_apk", present_abis = ["armeabi-v7a", "arm64-v8a", "x86_64"], absent_abis = [])
    add("release_ignores_flag_bundle", _bundle_x64_test, "rel_app_bundle", present_abis = ["armeabi-v7a", "arm64-v8a", "x86_64"], absent_abis = [])
    add("release_native_assets_manifest", _native_assets_direct_test, "rel_app_native_assets_manifest", expected_count = 3)
    add("profile_ignores_flag_apk", _apk_x64_test, "prof_app_apk", present_abis = ["armeabi-v7a", "arm64-v8a", "x86_64"], absent_abis = [])
    add("profile_native_assets_manifest", _native_assets_direct_test, "prof_app_native_assets_manifest", expected_count = 3)

    # 7. All internal ABI-narrowing aliases/groups stay private and manual (even when caller omits tags).
    internal_helpers = [
        "sym_dbg_app_abi_empty",
        "sym_dbg_app_first_bundle",
        "sym_dbg_app_first_bundle_nonempty",
        "sym_dbg_app_first_bundle_step_1",
        "sym_dbg_app_app_flutter_assets_sel_armeabi_v7a",
        "sym_dbg_app_app_flutter_assets_sel_armeabi_v7a_fallback",
        "sym_dbg_app_all_native_x86_64",
        "sym_dbg_app_sel_native_x86_64",
        "sym_dbg_app_sel_native_x86_64_fallback",
        "sym_dbg_app_sel_dirs_x86_64",
        "sym_dbg_app_sel_dirs_x86_64_fallback",
        "sym_dbg_app_all_symbols_x86_64",
        "sym_dbg_app_sel_symbols_x86_64",
        "sym_dbg_app_sel_symbols_x86_64_fallback",
        "empty_sym_dbg_app_abi_empty",
        "empty_sym_dbg_app_all_native_unfiltered",
        "empty_sym_dbg_app_sel_native_unfiltered",
        "empty_sym_dbg_app_sel_dirs_unfiltered",
        "empty_sym_dbg_app_all_symbols_unfiltered",
        "empty_sym_dbg_app_sel_symbols_unfiltered",
        "empty_sym_dbg_app_all_symbols_x86_64",
        "empty_sym_dbg_app_sel_symbols_x86_64",
    ]
    problems = []
    r_int = rules_for_test(True)
    r_pub = rules_for_test(False)
    if r_int.native.alias == r_pub.native.alias:
        problems.append("_rules(True).native.alias must wrap native.alias in _internal")
    if r_int.native.filegroup == r_pub.native.filegroup:
        problems.append("_rules(True).native.filegroup must wrap native.filegroup in _internal")
    if r_int.rdf_native_part_group == r_pub.rdf_native_part_group:
        problems.append("_rules(True).rdf_native_part_group must wrap rdf_native_part_group in _internal")
    for target in internal_helpers:
        r = native.existing_rule(target)
        if not r:
            problems.append("missing internal helper %s" % target)
        else:
            vis = [str(v) for v in (r.get("visibility") or [])]
            if not [v for v in vis if v.endswith("//visibility:private")]:
                problems.append("%s is not private: %s" % (target, vis))
            if "manual" not in (r.get("tags") or []):
                problems.append("%s is not manual" % target)
    for target, want_abis in (
        ("x64_only_rel_app_bundle_x86_64", ["x86_64"]),
        ("rel_app_bundle_arm64_v8a", []),
    ):
        r = native.existing_rule(target)
        if not r:
            problems.append("missing bundle %s" % target)
        else:
            got_abis = list(r.get("android_aot_abis") or [])
            if got_abis != want_abis:
                problems.append("%s: expected android_aot_abis=%s, got %s" % (target, want_abis, got_abis))
    helpers_test = "%s_internal_helpers_private_and_manual" % name
    _internal_helpers_test(name = helpers_test, problems = problems)
    tests.append(helpers_test)

    wrapper_test = "%s_untagged_internal_wrapper" % name
    _untagged_internal_wrapper_test(name = wrapper_test)
    tests.append(wrapper_test)

    native.test_suite(name = name, tests = tests)
