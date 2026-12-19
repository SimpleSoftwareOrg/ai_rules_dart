# `@rules_dart//dart:extensions.bzl`

[API reference](README.md)

Extensions for bzlmod.

Installs a Dart toolchain.
Every module can define a toolchain version under the default name, "dart".
The root module's request wins when present, even if it is older than a
dependency's request (rules_dart's included); otherwise the highest requested
version is selected. A root pin older than a dependency's request prints a
NOTE naming both versions.

Additionally, the root module can define arbitrarily many more toolchain versions under different
names (the latest version will be picked for each name) and can register them as it sees fit,
effectively overriding the default named toolchain due to toolchain resolution precedence.

## Contents

- [`dart`](#dart)

## `dart`

*Module extension*

```starlark
dart = use_extension("@rules_dart//dart:extensions.bzl", "dart")
```

Installs a Dart SDK toolchain. Multiple modules may request different versions. The root module's request wins when present (even if older than a dependency's); otherwise the highest requested version is selected.

### `dart.toolchain`

Requests a Dart SDK toolchain: the SDK version to install and the base name of the generated repositories. Every module may request a version under the default name; only the root module may register additional names. A root request wins when present, even when older; otherwise the highest requested version is selected.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | No | `"dart"` | Base name for generated repositories, allowing more than one Dart toolchain to be registered. Overriding the default is only permitted in the root module. |
| `dart_version` | `STRING` | Yes | — | Explicit version of the Dart SDK. A version requested by the root module takes precedence over versions requested by dependencies (rules_dart's included), even when the root's version is older; without a root request, the highest requested version is selected. |
