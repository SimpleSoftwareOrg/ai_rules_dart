"""Public utility functions for Dart rules.

Provides helpers for package resolution, source collection, library root
derivation, `package_config.json` generation, and `DartInfo` / `DartAnalyzableInfo`
construction.
"""

load(
    "//dart:providers.bzl",
    _DartKernelInfo = "DartKernelInfo",
)
load(
    "//dart/internal:utils.bzl",
    _APPLE_HOOK_OSES = "APPLE_HOOK_OSES",
    _BIG_MODULE_MIN_SOURCES = "BIG_MODULE_MIN_SOURCES",
    _BUILD_HOOK_ATTRS = "BUILD_HOOK_ATTRS",
    _BUILD_HOOK_FRAGMENTS = "BUILD_HOOK_FRAGMENTS",
    _COPY_TO_DIRECTORY_TOOLCHAINS = "COPY_TO_DIRECTORY_TOOLCHAINS",
    _DartDefinesInfo = "DartDefinesInfo",
    _EXECUTABLE_DEFINES_ATTRS = "EXECUTABLE_DEFINES_ATTRS",
    _EXECUTABLE_DEFINES_FILE_SETTING = "EXECUTABLE_DEFINES_FILE_SETTING",
    _EXECUTABLE_DEFINES_SETTING = "EXECUTABLE_DEFINES_SETTING",
    _HOOK_TARGET_ATTRS = "HOOK_TARGET_ATTRS",
    _KEEP_MODULE_MIN_SOURCES = "KEEP_MODULE_MIN_SOURCES",
    _KERNEL_FILESYSTEM_SCHEME = "KERNEL_FILESYSTEM_SCHEME",
    _KERNEL_MODULE_ATTRS = "KERNEL_MODULE_ATTRS",
    _MODULAR_KERNEL_ATTRS = "MODULAR_KERNEL_ATTRS",
    _MODULAR_KERNEL_TOOLCHAINS = "MODULAR_KERNEL_TOOLCHAINS",
    _NATIVE_ASSETS_APP_ATTRS = "NATIVE_ASSETS_APP_ATTRS",
    _READ_ENV_ATTRS = "READ_ENV_ATTRS",
    _STABLE_SCHEME = "STABLE_SCHEME",
    _add_library_digest_args = "add_library_digest_args",
    _add_module_source_args = "add_module_source_args",
    _add_package_records = "add_package_records",
    _canonical_dart_defines = "canonical_dart_defines",
    _collect_native_assets = "collect_native_assets",
    _collect_transitive_resources = "collect_transitive_resources",
    _colocate_entrypoint = "colocate_entrypoint",
    _colocate_packages = "colocate_packages",
    _dart_analyzable_info_with_package = "dart_analyzable_info_with_package",
    _dart_info_multi = "dart_info_multi",
    _dart_kernel_module_aspect = "dart_kernel_module_aspect",
    _dart_link_hook_actions = "dart_link_hook_actions",
    _dart_package_identity = "dart_package_identity",
    _dart_test_kernel = "dart_test_kernel",
    _dart_test_package = "dart_test_package",
    _dart_test_runner_binary = "dart_test_runner_binary",
    _dart_test_runner_main = "dart_test_runner_main",
    _dart_test_runner_snapshot = "dart_test_runner_snapshot",
    _declare_hooks = "declare_hooks",
    _declare_library_digests = "declare_library_digests",
    _dep_kernels_or_none = "dep_kernels_or_none",
    _dep_library_digests = "dep_library_digests",
    _duplicated_source = "duplicated_source",
    _duplicated_source_message = "duplicated_source_message",
    _duplicated_source_owners = "duplicated_source_owners",
    _entry_point_library = "entry_point_library",
    _entry_source_uri = "entry_source_uri",
    _entry_sources = "entry_sources",
    _entry_sources_from_library = "entry_sources_from_library",
    _executable_dart_defines = "executable_dart_defines",
    _executable_defines_settings = "executable_defines_settings",
    _executable_defines_transition = "executable_defines_transition",
    _find_kernel_module_tools = "find_kernel_module_tools",
    _first_per_package = "first_per_package",
    _generate_package_config_content = "generate_package_config_content",
    _generate_stable_package_config = "generate_stable_package_config",
    _global_dart_defines = "global_dart_defines",
    _has_cross_pkg_cycle = "has_cross_pkg_cycle",
    _hook_errors = "hook_errors",
    _hook_target = "hook_target",
    _kernel_compile_settings = "kernel_compile_settings",
    _kernel_keep_args = "kernel_keep_args",
    _kernel_link_action = "kernel_link_action",
    _kernel_mnemonic = "kernel_mnemonic",
    _kernel_module_action = "kernel_module_action",
    _kernel_module_inputs = "kernel_module_inputs",
    _kernel_module_options = "kernel_module_options",
    _kernel_module_outputs = "kernel_module_outputs",
    _kernel_package_config = "kernel_package_config",
    _kernel_packages_consistent = "kernel_packages_consistent",
    _kernel_tools_for = "kernel_tools_for",
    _kernel_uri = "kernel_uri",
    _library_kernel_info = "library_kernel_info",
    _library_kernel_options = "library_kernel_options",
    _library_kernel_sources = "library_kernel_sources",
    _library_module_source = "library_module_source",
    _library_source_uri = "library_source_uri",
    _link_hook_runner_attr = "link_hook_runner_attr",
    _merge_env_keys = "merge_env_keys",
    _modular_executable_kernel = "modular_executable_kernel",
    _modular_executable_tools = "modular_executable_tools",
    _multi_root_uri = "multi_root_uri",
    _native_assets_manifest = "native_assets_manifest",
    _native_defines_reset = "native_defines_reset",
    _no_kernel_module = "no_kernel_module",
    _owned_package_records = "owned_package_records",
    _package_of_source = "package_of_source",
    _parse_data_asset_ids = "parse_data_asset_ids",
    _pinned_download = "pinned_download",
    _pinned_download_and_extract = "pinned_download_and_extract",
    _read_env = "read_env",
    _register_hook_actions = "register_hook_actions",
    _shared_source_scan_needed = "shared_source_scan_needed",
    _stable_entry_path = "stable_entry_path",
    _stable_path = "stable_path",
)
load(
    "//dart/private:common.bzl",
    _collect_packages = "collect_packages",
    _collect_transitive_srcs = "collect_transitive_srcs",
    _generate_package_config = "generate_package_config",
    _runfiles_path = "runfiles_path",
)
load(
    "//dart/private:dart_info.bzl",
    _dart_analyzable_info = "dart_analyzable_info",
    _dart_info = "dart_info",
    _dart_info_no_package = "dart_info_no_package",
)
load(
    "//dart/private:dart_library.bzl",
    _derive_lib_root = "derive_lib_root",
    _derive_package_name = "derive_package_name",
)

visibility("public")

# Build a `DartInfo` from what a target contributes itself, merging every
# dependency's closure internally. Any rule set that wraps Dart libraries should
# construct through this rather than calling `DartInfo(...)`: a field added to
# the provider is then a change here and nowhere else, and no caller can silence
# a missing field by declaring it empty and dropping its dependencies' values.
# Reading stays direct — `DartInfo` is indexed off targets as before.
dart_info = _dart_info

# The other constructor, for a target that ships no Dart package at all and
# provides `DartInfo` only to satisfy a `deps` attribute that requires one (a
# font-only target, a facade grouping other libraries). Takes `deps` and nothing
# else: with no package there is no `package_name`, no `lib_root`, no sources,
# and no code assets to declare, and the signature says so.
dart_info_no_package = _dart_info_no_package

# For an executable rule — a binary, a test — whose entrypoint belongs to no
# package's `lib/` and so can appear in no `DartInfo`. Returns the wrapper
# the `dart_analyze` aspect and `dart_fix` read, nesting a `dart_info_no_package()`
# closure beside those sources. Deliberately not what an executable returns for
# `deps` to see: `deps` requires `DartInfo`, and a binary is not a dependency.
dart_analyzable_info = _dart_analyzable_info

collect_packages = _collect_packages

# Returns a depset[File]; pass it to action inputs / runfiles directly and
# flatten (once) only where per-file paths are inspected.
collect_transitive_srcs = _collect_transitive_srcs

# The exec-root-relative package_config generator: resolves each package's
# actual exec-root location from its source Files and computes `rootUri` as a
# path relative to the config file. (Distinct from `generate_package_config_content`,
# which is the simpler prefix-based variant for static staging-directory layouts.)
generate_package_config = _generate_package_config

runfiles_path = _runfiles_path
derive_lib_root = _derive_lib_root
derive_package_name = _derive_package_name
DartKernelInfo = _DartKernelInfo

# public-api: shim-exports-below
# Compatibility re-exports kept for one release for callers migrating to
# `//dart/internal:utils.bzl`. Not part of the 1.0 public API.

dart_info_multi = _dart_info_multi
dart_package_identity = _dart_package_identity
dart_analyzable_info_with_package = _dart_analyzable_info_with_package
owned_package_records = _owned_package_records
collect_transitive_resources = _collect_transitive_resources
generate_package_config_content = _generate_package_config_content

STABLE_SCHEME = _STABLE_SCHEME
KERNEL_FILESYSTEM_SCHEME = _KERNEL_FILESYSTEM_SCHEME
kernel_uri = _kernel_uri
stable_path = _stable_path
stable_entry_path = _stable_entry_path
generate_stable_package_config = _generate_stable_package_config

KERNEL_MODULE_ATTRS = _KERNEL_MODULE_ATTRS
MODULAR_KERNEL_ATTRS = _MODULAR_KERNEL_ATTRS
MODULAR_KERNEL_TOOLCHAINS = _MODULAR_KERNEL_TOOLCHAINS
kernel_compile_settings = _kernel_compile_settings
kernel_module_inputs = _kernel_module_inputs
kernel_module_options = _kernel_module_options
kernel_module_outputs = _kernel_module_outputs
library_kernel_sources = _library_kernel_sources
library_kernel_options = _library_kernel_options
dart_kernel_module_aspect = _dart_kernel_module_aspect
find_kernel_module_tools = _find_kernel_module_tools
kernel_tools_for = _kernel_tools_for
dep_kernels_or_none = _dep_kernels_or_none
no_kernel_module = _no_kernel_module
kernel_module_action = _kernel_module_action
kernel_link_action = _kernel_link_action
library_kernel_info = _library_kernel_info
modular_executable_kernel = _modular_executable_kernel
modular_executable_tools = _modular_executable_tools
multi_root_uri = _multi_root_uri
entry_source_uri = _entry_source_uri
library_source_uri = _library_source_uri
library_module_source = _library_module_source
add_module_source_args = _add_module_source_args
BIG_MODULE_MIN_SOURCES = _BIG_MODULE_MIN_SOURCES
KEEP_MODULE_MIN_SOURCES = _KEEP_MODULE_MIN_SOURCES
kernel_keep_args = _kernel_keep_args
kernel_mnemonic = _kernel_mnemonic
entry_sources = _entry_sources
kernel_package_config = _kernel_package_config
kernel_packages_consistent = _kernel_packages_consistent

add_package_records = _add_package_records
first_per_package = _first_per_package
duplicated_source = _duplicated_source
duplicated_source_message = _duplicated_source_message
duplicated_source_owners = _duplicated_source_owners
shared_source_scan_needed = _shared_source_scan_needed

declare_library_digests = _declare_library_digests
dep_library_digests = _dep_library_digests
add_library_digest_args = _add_library_digest_args

entry_point_library = _entry_point_library
entry_sources_from_library = _entry_sources_from_library
has_cross_pkg_cycle = _has_cross_pkg_cycle
package_of_source = _package_of_source
global_dart_defines = _global_dart_defines

DartDefinesInfo = _DartDefinesInfo
EXECUTABLE_DEFINES_ATTRS = _EXECUTABLE_DEFINES_ATTRS
EXECUTABLE_DEFINES_SETTING = _EXECUTABLE_DEFINES_SETTING
EXECUTABLE_DEFINES_FILE_SETTING = _EXECUTABLE_DEFINES_FILE_SETTING
canonical_dart_defines = _canonical_dart_defines
executable_dart_defines = _executable_dart_defines
executable_defines_settings = _executable_defines_settings
executable_defines_transition = _executable_defines_transition
native_defines_reset = _native_defines_reset
read_env = _read_env
READ_ENV_ATTRS = _READ_ENV_ATTRS
merge_env_keys = _merge_env_keys

colocate_packages = _colocate_packages
colocate_entrypoint = _colocate_entrypoint
COPY_TO_DIRECTORY_TOOLCHAINS = _COPY_TO_DIRECTORY_TOOLCHAINS

dart_link_hook_actions = _dart_link_hook_actions
link_hook_runner_attr = _link_hook_runner_attr
parse_data_asset_ids = _parse_data_asset_ids

dart_test_kernel = _dart_test_kernel
dart_test_package = _dart_test_package
dart_test_runner_binary = _dart_test_runner_binary
dart_test_runner_main = _dart_test_runner_main
dart_test_runner_snapshot = _dart_test_runner_snapshot
pinned_download = _pinned_download
pinned_download_and_extract = _pinned_download_and_extract

BUILD_HOOK_ATTRS = _BUILD_HOOK_ATTRS
BUILD_HOOK_FRAGMENTS = _BUILD_HOOK_FRAGMENTS
declare_hooks = _declare_hooks
register_hook_actions = _register_hook_actions

HOOK_TARGET_ATTRS = _HOOK_TARGET_ATTRS
APPLE_HOOK_OSES = _APPLE_HOOK_OSES
NATIVE_ASSETS_APP_ATTRS = _NATIVE_ASSETS_APP_ATTRS
hook_target = _hook_target
native_assets_manifest = _native_assets_manifest

collect_native_assets = _collect_native_assets
hook_errors = _hook_errors
