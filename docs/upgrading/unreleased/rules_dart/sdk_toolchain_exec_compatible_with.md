### `declare_dart_sdk_toolchains` accepts `exec_compatible_with`

**Who is affected:** repository rules and rule sets that call `declare_dart_sdk_toolchains` and build with execution platforms of more than one kind.

**Before / after:** the new optional `exec_compatible_with` pins the targets that run the SDK's own programs (the native and cross `dart_toolchain` targets and the module compiler) to the SDK host platform. Omitted or `None`, the targets stay unconstrained as before.

**What to do:** pass the SDK host platform's constraint labels to `exec_compatible_with` when the SDK repository can be selected beside execution platforms of another kind; existing calls need no change.
