"""Unit tests pinning the public API and 1-release compatibility shims.

Generated `package:test` spoke repositories, module extensions in other
repositories, and rules_flutter load internal helpers from `//dart/internal`
and `//dart/pub/internal`, while external consumers from the prior release load
the compatibility shims at the old paths for one release. These tests pin
both that the public facades (`//dart:providers.bzl`, `//dart:utils.bzl`,
`//dart/pub:defs.bzl`, `//dart:repositories.bzl`) export their intended symbols
and that the shims preserve exact provider, rule, aspect, transition, and
helper identity.
"""

load("@bazel_skylib//lib:unittest.bzl", "asserts", "unittest")
load(
    "//dart:import_check.bzl",
    _shim_executable_import_check = "executable_import_check",
    _shim_import_check_aspect = "dart_import_check_aspect",
    _shim_import_check_attrs = "EXECUTABLE_IMPORT_CHECK_ATTRS",
    _shim_library_import_check = "library_import_check",
)
load(
    "//dart:prebuilt_tools.bzl",
    _shim_all_snapshot_tools = "ALL_SNAPSHOT_TOOLS",
    _shim_optional_snapshot_tools = "OPTIONAL_SNAPSHOT_TOOLS",
    _shim_prebuilt_dart_tool = "prebuilt_dart_tool",
    _shim_snapshot_tools = "SNAPSHOT_TOOLS",
)
load(
    "//dart:project.bzl",
    _shim_add_project_files = "add_project_files",
)
load(
    "//dart:providers.bzl",
    "DartKernelInfo",
    "DartTestRunnerInfo",
    "DartTestRunnerSnapshotInfo",
)
load("//dart:repositories.bzl", "dart_module_compiler_sources", "declare_dart_sdk_toolchains")
load(
    "//dart:utils.bzl",
    "collect_packages",
    "collect_transitive_srcs",
    "dart_analyzable_info",
    "dart_info",
    "dart_info_no_package",
    "dart_test_kernel",
    "dart_test_package",
    "dart_test_runner_binary",
    "dart_test_runner_main",
    "dart_test_runner_snapshot",
    "derive_lib_root",
    "derive_package_name",
    "generate_package_config",
    "pinned_download",
    "pinned_download_and_extract",
    "runfiles_path",
    _shim_DartDefinesInfo = "DartDefinesInfo",
    _shim_dart_kernel_module_aspect = "dart_kernel_module_aspect",
    _shim_executable_defines_transition = "executable_defines_transition",
    _shim_native_defines_reset = "native_defines_reset",
    _shim_utils_DartKernelInfo = "DartKernelInfo",
)
load(
    "//dart/internal:import_check.bzl",
    _int_executable_import_check = "executable_import_check",
    _int_import_check_aspect = "dart_import_check_aspect",
    _int_import_check_attrs = "EXECUTABLE_IMPORT_CHECK_ATTRS",
    _int_library_import_check = "library_import_check",
)
load(
    "//dart/internal:prebuilt_tools.bzl",
    _int_all_snapshot_tools = "ALL_SNAPSHOT_TOOLS",
    _int_module_compiler_abi = "MODULE_COMPILER_ABI",
    _int_optional_snapshot_tools = "OPTIONAL_SNAPSHOT_TOOLS",
    _int_prebuilt_dart_tool = "prebuilt_dart_tool",
    _int_prebuilt_tool_abi = "PREBUILT_TOOL_ABI",
    _int_snapshot_tools = "SNAPSHOT_TOOLS",
)
load(
    "//dart/internal:project.bzl",
    _int_add_project_files = "add_project_files",
)
load(
    "//dart/internal:utils.bzl",
    _int_COVERAGE_MAP_TOOLCHAINS = "COVERAGE_MAP_TOOLCHAINS",
    _int_CoverageOriginInfo = "CoverageOriginInfo",
    _int_DartDefinesInfo = "DartDefinesInfo",
    _int_dart_kernel_module_aspect = "dart_kernel_module_aspect",
    _int_dart_test_kernel = "dart_test_kernel",
    _int_dart_test_package = "dart_test_package",
    _int_dart_test_runner_binary = "dart_test_runner_binary",
    _int_dart_test_runner_main = "dart_test_runner_main",
    _int_dart_test_runner_snapshot = "dart_test_runner_snapshot",
    _int_executable_defines_transition = "executable_defines_transition",
    _int_forward_origins = "forward_origins",
    _int_native_defines_reset = "native_defines_reset",
    _int_pinned_download = "pinned_download",
    _int_pinned_download_and_extract = "pinned_download_and_extract",
    _int_write_coverage_files = "write_coverage_files",
    _int_write_coverage_map = "write_coverage_map",
    _int_write_generated_list = "write_generated_list",
)
load(
    "//dart/private:coverage_map.bzl",
    _priv_COVERAGE_MAP_TOOLCHAINS = "COVERAGE_MAP_TOOLCHAINS",
    _priv_CoverageOriginInfo = "CoverageOriginInfo",
    _priv_forward_origins = "forward_origins",
    _priv_write_coverage_files = "write_coverage_files",
    _priv_write_coverage_map = "write_coverage_map",
    _priv_write_generated_list = "write_generated_list",
)
load(
    "//dart/private:prebuilt_tools.bzl",
    _priv_module_compiler_abi = "MODULE_COMPILER_ABI",
    _priv_prebuilt_tool_abi = "PREBUILT_TOOL_ABI",
)
load("//dart/pub:defs.bzl", "parse_semver", "pub_lock_test", "pub_package", "semver_gt")
load(
    "//dart/pub:pinned_sources.bzl",
    _shim_pinned_source_error = "pinned_source_error",
)
load(
    "//dart/pub:project.bzl",
    _shim_dart_projects_json = "DART_PROJECTS_JSON",
    _shim_project_index = "project_index",
)
load(
    "//dart/pub:pub_lock_hub.bzl",
    _shim_pub_lock_hub = "pub_lock_hub",
)
load(
    "//dart/pub:pub_lock_package.bzl",
    _shim_derive_language_version = "derive_language_version",
    _shim_pub_lock_git_package = "pub_lock_git_package",
    _shim_pub_lock_package = "pub_lock_package",
)
load(
    "//dart/pub:pub_lock_scc.bzl",
    _shim_pub_lock_scc_package = "pub_lock_scc_package",
)
load(
    "//dart/pub:pub_plan.bzl",
    _shim_plan_pub_graph = "plan_pub_graph",
)
load(
    "//dart/pub:pub_scan.bzl",
    _shim_pub_scanner_label = "PUB_SCANNER_LABEL",
    _shim_run_pub_archive_scan = "run_pub_archive_scan",
)
load(
    "//dart/pub:pub_scanner.bzl",
    _shim_pub_scanner_repo = "pub_scanner_repo",
)
load(
    "//dart/pub:pub_scc.bzl",
    _shim_compute_sccs = "compute_sccs",
)
load(
    "//dart/pub:yaml.bzl",
    _shim_yaml_to_json = "yaml_to_json",
)
load(
    "//dart/pub/internal:pinned_sources.bzl",
    _int_pinned_source_error = "pinned_source_error",
)
load(
    "//dart/pub/internal:project.bzl",
    _int_dart_projects_json = "DART_PROJECTS_JSON",
    _int_project_index = "project_index",
)
load(
    "//dart/pub/internal:pub_lock_hub.bzl",
    _int_pub_lock_hub = "pub_lock_hub",
)
load(
    "//dart/pub/internal:pub_lock_package.bzl",
    _int_derive_language_version = "derive_language_version",
    _int_pub_lock_git_package = "pub_lock_git_package",
    _int_pub_lock_package = "pub_lock_package",
)
load(
    "//dart/pub/internal:pub_lock_scc.bzl",
    _int_pub_lock_scc_package = "pub_lock_scc_package",
)
load(
    "//dart/pub/internal:pub_plan.bzl",
    _int_plan_pub_graph = "plan_pub_graph",
)
load(
    "//dart/pub/internal:pub_scan.bzl",
    _int_pub_scanner_label = "PUB_SCANNER_LABEL",
    _int_run_pub_archive_scan = "run_pub_archive_scan",
)
load(
    "//dart/pub/internal:pub_scanner.bzl",
    _int_pub_scanner_repo = "pub_scanner_repo",
)
load(
    "//dart/pub/internal:pub_scc.bzl",
    _int_compute_sccs = "compute_sccs",
)
load(
    "//dart/pub/internal:yaml.bzl",
    _int_yaml_to_json = "yaml_to_json",
)
load(":small_suite.bzl", "small_unittest_suite")

visibility(["//dart/..."])

def _providers_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.true(env, DartTestRunnerInfo != None, "DartTestRunnerInfo is exported by //dart:providers.bzl")
    asserts.true(env, DartTestRunnerSnapshotInfo != None, "DartTestRunnerSnapshotInfo is exported by //dart:providers.bzl")
    asserts.equals(env, DartKernelInfo, _shim_utils_DartKernelInfo, "DartKernelInfo identity matches between //dart:providers.bzl and //dart:utils.bzl")
    asserts.equals(env, _int_DartDefinesInfo, _shim_DartDefinesInfo, "DartDefinesInfo identity matches between //dart/internal:utils.bzl and //dart:utils.bzl")
    return unittest.end(env)

def _utils_test_impl(ctx):
    env = unittest.begin(ctx)
    for name, fn in [
        ("dart_info", dart_info),
        ("dart_info_no_package", dart_info_no_package),
        ("dart_analyzable_info", dart_analyzable_info),
        ("generate_package_config", generate_package_config),
        ("collect_packages", collect_packages),
        ("collect_transitive_srcs", collect_transitive_srcs),
        ("derive_lib_root", derive_lib_root),
        ("derive_package_name", derive_package_name),
        ("runfiles_path", runfiles_path),
    ]:
        asserts.true(env, fn != None, "%s is exported by //dart:utils.bzl" % name)

    asserts.equals(env, _int_dart_test_kernel, dart_test_kernel)
    asserts.equals(env, _int_dart_test_package, dart_test_package)
    asserts.equals(env, _int_dart_test_runner_binary, dart_test_runner_binary)
    asserts.equals(env, _int_dart_test_runner_main, dart_test_runner_main)
    asserts.equals(env, _int_dart_test_runner_snapshot, dart_test_runner_snapshot)
    asserts.equals(env, _int_pinned_download, pinned_download)
    asserts.equals(env, _int_pinned_download_and_extract, pinned_download_and_extract)
    asserts.equals(env, _int_dart_kernel_module_aspect, _shim_dart_kernel_module_aspect)
    asserts.equals(env, _int_executable_defines_transition, _shim_executable_defines_transition)
    asserts.equals(env, _int_native_defines_reset, _shim_native_defines_reset)
    asserts.equals(env, _int_COVERAGE_MAP_TOOLCHAINS, _priv_COVERAGE_MAP_TOOLCHAINS)
    asserts.equals(env, _int_CoverageOriginInfo, _priv_CoverageOriginInfo)
    asserts.equals(env, _int_forward_origins, _priv_forward_origins)
    asserts.equals(env, _int_write_coverage_files, _priv_write_coverage_files)
    asserts.equals(env, _int_write_coverage_map, _priv_write_coverage_map)
    asserts.equals(env, _int_write_generated_list, _priv_write_generated_list)
    return unittest.end(env)

def _dart_shims_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, _int_import_check_attrs, _shim_import_check_attrs)
    asserts.equals(env, _int_import_check_aspect, _shim_import_check_aspect)
    asserts.equals(env, _int_executable_import_check, _shim_executable_import_check)
    asserts.equals(env, _int_library_import_check, _shim_library_import_check)
    asserts.equals(env, _int_all_snapshot_tools, _shim_all_snapshot_tools)
    asserts.equals(env, _int_optional_snapshot_tools, _shim_optional_snapshot_tools)
    asserts.equals(env, _int_module_compiler_abi, _priv_module_compiler_abi)
    asserts.equals(env, _int_prebuilt_tool_abi, _priv_prebuilt_tool_abi)
    asserts.equals(env, _int_snapshot_tools, _shim_snapshot_tools)
    asserts.equals(env, _int_prebuilt_dart_tool, _shim_prebuilt_dart_tool)
    asserts.equals(env, _int_add_project_files, _shim_add_project_files)
    return unittest.end(env)

def _pub_shims_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.equals(env, _int_pinned_source_error, _shim_pinned_source_error)
    asserts.equals(env, _int_dart_projects_json, _shim_dart_projects_json)
    asserts.equals(env, _int_project_index, _shim_project_index)
    asserts.equals(env, _int_pub_lock_hub, _shim_pub_lock_hub)
    asserts.equals(env, _int_derive_language_version, _shim_derive_language_version)
    asserts.equals(env, _int_pub_lock_package, _shim_pub_lock_package)
    asserts.equals(env, _int_pub_lock_git_package, _shim_pub_lock_git_package)
    asserts.equals(env, _int_pub_lock_scc_package, _shim_pub_lock_scc_package)
    asserts.equals(env, _int_plan_pub_graph, _shim_plan_pub_graph)
    asserts.equals(env, _int_pub_scanner_label, _shim_pub_scanner_label)
    asserts.equals(env, _int_run_pub_archive_scan, _shim_run_pub_archive_scan)
    asserts.equals(env, _int_pub_scanner_repo, _shim_pub_scanner_repo)
    asserts.equals(env, _int_compute_sccs, _shim_compute_sccs)
    asserts.equals(env, _int_yaml_to_json, _shim_yaml_to_json)
    return unittest.end(env)

def _pub_defs_test_impl(ctx):
    env = unittest.begin(ctx)
    asserts.true(env, pub_lock_test != None, "pub_lock_test is exported by //dart/pub:defs.bzl")
    asserts.true(env, pub_package != None, "pub_package is exported by //dart/pub:defs.bzl")
    asserts.true(env, parse_semver("1.2.3") < parse_semver("1.10.0"), "parse_semver orders numerically")
    asserts.true(env, semver_gt("2.0.0", "1.9.9"), "semver_gt is exported by //dart/pub:defs.bzl")
    return unittest.end(env)

def _repositories_test_impl(ctx):
    env = unittest.begin(ctx)

    # rules_flutter's extension declares one for a tools pin's module compiler.
    asserts.true(env, dart_module_compiler_sources != None, "dart_module_compiler_sources is exported by //dart:repositories.bzl")
    asserts.true(env, declare_dart_sdk_toolchains != None, "declare_dart_sdk_toolchains is exported by //dart:repositories.bzl")
    return unittest.end(env)

_providers_test = unittest.make(_providers_test_impl)
_repositories_test = unittest.make(_repositories_test_impl)
_utils_test = unittest.make(_utils_test_impl)
_dart_shims_test = unittest.make(_dart_shims_test_impl)
_pub_shims_test = unittest.make(_pub_shims_test_impl)
_pub_defs_test = unittest.make(_pub_defs_test_impl)

def ruleset_api_reexports_test_suite(name):
    """Declares the suite checking the facades and 1-release shims.

    Args:
      name: Name of the generated `test_suite`.
    """
    small_unittest_suite(
        name,
        _providers_test,
        _utils_test,
        _dart_shims_test,
        _pub_shims_test,
        _pub_defs_test,
        _repositories_test,
    )
