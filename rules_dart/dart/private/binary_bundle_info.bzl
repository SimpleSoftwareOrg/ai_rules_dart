"""Private provider carrying `dart_binary` details needed by `dart_binary_bundle`."""

visibility(["//dart/..."])

DartBinaryBundleInfo = provider(
    doc = "Internal details emitted by `dart_binary` for `dart_binary_bundle`.",
    fields = {
        "compile_mode": "str: Resolved `dart compile` mode (`exe`, `aot-snapshot`, `kernel`, or `jit-snapshot`).",
        "compiled": "File: The binary's compiled `.exe`/binary or `.aot` snapshot File.",
        "output_basename": "str: Output basename inside `bin/` (including `.exe` on Windows or `.aot` for `aot-snapshot`).",
        "dartaotruntime": "File or None: Pinned `dartaotruntime` File when `compile_mode == \"aot-snapshot\"`, else None.",
        "dartaotruntime_dlls": "list[File]: The `.dll` files beside a native Windows `dartaotruntime.exe`; empty otherwise.",
        "target_abi": "str: Target Dart ABI string (`<os>_<arch>`).",
        "is_windows": "bool: Whether the target platform is Windows.",
        "is_macos": "bool: Whether the target platform is macOS.",
        "native_assets": "depset[File]: Transitive native code assets for the binary.",
        "data_files": "depset[File]: Runtime `data` files declared on the `dart_binary`.",
        "extra_flags": "list[str]: `dart_compile_flags` from the `dart_binary`.",
        "recipe": "struct or None: Whole-program source compile inputs when `native_assets` is non-empty.",
        "dart_sdk_info": "DartSdkInfo: Toolchain SDK used to compile the binary.",
        "toolchain_type": "str: Toolchain type label used for compile actions.",
    },
)
