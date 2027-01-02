# Internal to rules_flutter. No promise; may change in any release.

"""Internal utility helpers for rules_flutter and generated repositories."""

load(
    "//dart/private:build_hooks.bzl",
    _APPLE_HOOK_OSES = "APPLE_HOOK_OSES",
    _BUILD_HOOK_ATTRS = "BUILD_HOOK_ATTRS",
    _BUILD_HOOK_FRAGMENTS = "BUILD_HOOK_FRAGMENTS",
    _HOOK_LINKING_SETTING = "HOOK_LINKING_SETTING",
    _HOOK_TARGET_ATTRS = "HOOK_TARGET_ATTRS",
    _NATIVE_ASSETS_APP_ATTRS = "NATIVE_ASSETS_APP_ATTRS",
    _declare_hooks = "declare_hooks",
    _flutter_native_assets_manifest = "flutter_native_assets_manifest",
    _hook_target = "hook_target",
    _native_assets_manifest = "native_assets_manifest",
    _register_hook_actions = "register_hook_actions",
)
load(
    "//dart/private:build_settings.bzl",
    _DartDefinesInfo = "DartDefinesInfo",
    _DartEnvKeysInfo = "DartEnvKeysInfo",
    _EXECUTABLE_DEFINES_ATTRS = "EXECUTABLE_DEFINES_ATTRS",
    _EXECUTABLE_DEFINES_FILE_SETTING = "EXECUTABLE_DEFINES_FILE_SETTING",
    _EXECUTABLE_DEFINES_SETTING = "EXECUTABLE_DEFINES_SETTING",
    _READ_ENV_ATTRS = "READ_ENV_ATTRS",
    _canonical_dart_defines = "canonical_dart_defines",
    _env_keys_info = "env_keys_info",
    _executable_dart_defines = "executable_dart_defines",
    _executable_defines_settings = "executable_defines_settings",
    _executable_defines_transition = "executable_defines_transition",
    _merge_env_keys = "merge_env_keys",
    _native_defines_reset = "native_defines_reset",
    _read_env = "read_env",
)
load(
    "//dart/private:common.bzl",
    _KERNEL_FILESYSTEM_SCHEME = "KERNEL_FILESYSTEM_SCHEME",
    _STABLE_SCHEME = "STABLE_SCHEME",
    _collect_native_assets = "collect_native_assets",
    _collect_transitive_resources = "collect_transitive_resources",
    _generate_package_config_content = "generate_package_config_content",
    _generate_stable_package_config = "generate_stable_package_config",
    _hook_errors = "hook_errors",
    _kernel_uri = "kernel_uri",
    _owned_package_records = "owned_package_records",
    _stable_entry_path = "stable_entry_path",
    _stable_path = "stable_path",
    _writable_home_env = "writable_home_env",
)
load(
    "//dart/private:coverage_map.bzl",
    _COVERAGE_MAP_TOOLCHAINS = "COVERAGE_MAP_TOOLCHAINS",
    _CoverageOriginInfo = "CoverageOriginInfo",
    _forward_origins = "forward_origins",
    _write_coverage_files = "write_coverage_files",
    _write_coverage_map = "write_coverage_map",
    _write_generated_list = "write_generated_list",
)
load(
    "//dart/private:dart_binary.bzl",
    _dart_test_runner_binary = "dart_test_runner_binary",
)
load(
    "//dart/private:dart_info.bzl",
    _dart_analyzable_info_extending = "dart_analyzable_info_extending",
    _dart_analyzable_info_with_package = "dart_analyzable_info_with_package",
    _dart_info_multi = "dart_info_multi",
)
load(
    "//dart/private:dart_info_params.bzl",
    _dart_package_identity = "dart_package_identity",
)
load(
    "//dart/private:dart_kernel.bzl",
    _BIG_MODULE_MIN_SOURCES = "BIG_MODULE_MIN_SOURCES",
    _KEEP_MODULE_MIN_SOURCES = "KEEP_MODULE_MIN_SOURCES",
    _KERNEL_MODULE_ATTRS = "KERNEL_MODULE_ATTRS",
    _MODULAR_KERNEL_ATTRS = "MODULAR_KERNEL_ATTRS",
    _MODULAR_KERNEL_TOOLCHAINS = "MODULAR_KERNEL_TOOLCHAINS",
    _add_library_digest_args = "add_library_digest_args",
    _add_module_source_args = "add_module_source_args",
    _dart_kernel_module_aspect = "dart_kernel_module_aspect",
    _declare_library_digests = "declare_library_digests",
    _dep_kernels_or_none = "dep_kernels_or_none",
    _dep_library_digests = "dep_library_digests",
    _duplicated_source = "duplicated_source",
    _duplicated_source_message = "duplicated_source_message",
    _duplicated_source_owners = "duplicated_source_owners",
    _entry_source_uri = "entry_source_uri",
    _entry_sources = "entry_sources",
    _find_kernel_module_tools = "find_kernel_module_tools",
    _first_per_package = "first_per_package",
    _global_dart_defines = "global_dart_defines",
    _has_cross_pkg_cycle = "has_cross_pkg_cycle",
    _kernel_keep_args = "kernel_keep_args",
    _kernel_link_action = "kernel_link_action",
    _kernel_mnemonic = "kernel_mnemonic",
    _kernel_module_action = "kernel_module_action",
    _kernel_package_config = "kernel_package_config",
    _kernel_packages_consistent = "kernel_packages_consistent",
    _kernel_tools_for = "kernel_tools_for",
    _kernel_worker_flags = "kernel_worker_flags",
    _kernel_worker_startup_args = "kernel_worker_startup_args",
    _kernel_worker_vm_flags = "kernel_worker_vm_flags",
    _library_kernel_info = "library_kernel_info",
    _library_module_source = "library_module_source",
    _library_source_uri = "library_source_uri",
    _modular_executable_kernel = "modular_executable_kernel",
    _modular_executable_tools = "modular_executable_tools",
    _multi_root_uri = "multi_root_uri",
    _no_kernel_module = "no_kernel_module",
    _package_of_source = "package_of_source",
    _shared_source_scan_needed = "shared_source_scan_needed",
    _write_closure_file = "write_closure_file",
)
load(
    "//dart/private:dart_link_hook.bzl",
    _dart_link_hook_actions = "dart_link_hook_actions",
    _has_link_hooks = "has_link_hooks",
    _link_hook_runner_attr = "link_hook_runner_attr",
    _parse_data_asset_ids = "parse_data_asset_ids",
)
load(
    "//dart/private:dart_test.bzl",
    _dart_test_kernel = "dart_test_kernel",
)
load(
    "//dart/private:dart_test_runner.bzl",
    _dart_test_package = "dart_test_package",
    _dart_test_runner_main = "dart_test_runner_main",
    _dart_test_runner_snapshot = "dart_test_runner_snapshot",
    _dart_test_suite_host = "dart_test_suite_host",
)
load(
    "//dart/private:dart_web_module.bzl",
    _DartWebModuleInfo = "DartWebModuleInfo",
    _WEB_MODULE_ATTRS = "WEB_MODULE_ATTRS",
    _dart_web_entry_module = "dart_web_entry_module",
    _dart_web_module_aspect = "dart_web_module_aspect",
    _dart_web_module_info = "dart_web_module_info",
    _library_web_module = "library_web_module",
)
load(
    "//dart/private:download.bzl",
    _pinned_download = "pinned_download",
    _pinned_download_and_extract = "pinned_download_and_extract",
)
load(
    "//dart/private:entry_point.bzl",
    _entry_point_library = "entry_point_library",
    _entry_sources_from_library = "entry_sources_from_library",
)
load(
    "//dart/private:kernel_library_state.bzl",
    _add_package_records = "add_package_records",
)
load(
    "//dart/private:kernel_params.bzl",
    _kernel_compile_settings = "kernel_compile_settings",
    _kernel_module_inputs = "kernel_module_inputs",
    _kernel_module_options = "kernel_module_options",
    _kernel_module_outputs = "kernel_module_outputs",
    _library_kernel_options = "library_kernel_options",
    _library_kernel_sources = "library_kernel_sources",
)
load(
    "//dart/private:source_set.bzl",
    _COPY_TO_DIRECTORY_TOOLCHAINS = "COPY_TO_DIRECTORY_TOOLCHAINS",
    _colocate_entrypoint = "colocate_entrypoint",
    _colocate_packages = "colocate_packages",
)

visibility("public")

dart_info_multi = _dart_info_multi
dart_package_identity = _dart_package_identity
dart_analyzable_info_extending = _dart_analyzable_info_extending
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
DartWebModuleInfo = _DartWebModuleInfo
WEB_MODULE_ATTRS = _WEB_MODULE_ATTRS
dart_web_entry_module = _dart_web_entry_module
dart_web_module_aspect = _dart_web_module_aspect
dart_web_module_info = _dart_web_module_info
library_web_module = _library_web_module
find_kernel_module_tools = _find_kernel_module_tools
kernel_tools_for = _kernel_tools_for
dep_kernels_or_none = _dep_kernels_or_none
no_kernel_module = _no_kernel_module
kernel_module_action = _kernel_module_action
kernel_link_action = _kernel_link_action
write_closure_file = _write_closure_file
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
kernel_worker_flags = _kernel_worker_flags
kernel_worker_startup_args = _kernel_worker_startup_args
kernel_worker_vm_flags = _kernel_worker_vm_flags
writable_home_env = _writable_home_env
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
DartEnvKeysInfo = _DartEnvKeysInfo
env_keys_info = _env_keys_info

colocate_packages = _colocate_packages
colocate_entrypoint = _colocate_entrypoint
COPY_TO_DIRECTORY_TOOLCHAINS = _COPY_TO_DIRECTORY_TOOLCHAINS

dart_link_hook_actions = _dart_link_hook_actions
has_link_hooks = _has_link_hooks
link_hook_runner_attr = _link_hook_runner_attr
parse_data_asset_ids = _parse_data_asset_ids

dart_test_kernel = _dart_test_kernel
dart_test_package = _dart_test_package
dart_test_runner_binary = _dart_test_runner_binary
dart_test_runner_main = _dart_test_runner_main
dart_test_runner_snapshot = _dart_test_runner_snapshot
dart_test_suite_host = _dart_test_suite_host
pinned_download = _pinned_download
pinned_download_and_extract = _pinned_download_and_extract

BUILD_HOOK_ATTRS = _BUILD_HOOK_ATTRS
BUILD_HOOK_FRAGMENTS = _BUILD_HOOK_FRAGMENTS
HOOK_LINKING_SETTING = _HOOK_LINKING_SETTING
declare_hooks = _declare_hooks
register_hook_actions = _register_hook_actions

HOOK_TARGET_ATTRS = _HOOK_TARGET_ATTRS

# The Apple `hook_target` OSes, `("macos", "ios")`. Build hooks run for macOS
# and iOS (simulator and device); rules_flutter before 1.0.0 reads this list as
# the OSes whose app embeds each library as a File.
APPLE_HOOK_OSES = _APPLE_HOOK_OSES
NATIVE_ASSETS_APP_ATTRS = _NATIVE_ASSETS_APP_ATTRS
flutter_native_assets_manifest = _flutter_native_assets_manifest
hook_target = _hook_target
native_assets_manifest = _native_assets_manifest

collect_native_assets = _collect_native_assets
hook_errors = _hook_errors

COVERAGE_MAP_TOOLCHAINS = _COVERAGE_MAP_TOOLCHAINS
CoverageOriginInfo = _CoverageOriginInfo
forward_origins = _forward_origins
write_coverage_files = _write_coverage_files
write_coverage_map = _write_coverage_map
write_generated_list = _write_generated_list
