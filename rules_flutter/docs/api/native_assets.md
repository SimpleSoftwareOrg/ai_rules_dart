# `@rules_flutter//flutter:native_assets.bzl`

[API reference](README.md)

Public surface for Flutter data assets.

`flutter_data_asset` declares a file a Flutter app bundles at
`flutter_assets/packages/<pkg>/<name>`, for a `flutter_plugin`'s
`data_assets`:

    load("@rules_flutter//flutter:native_assets.bzl", "flutter_data_asset")

    flutter_data_asset(
        name = "blob",
        asset_id = "package:pkg/blob.bin",
        file = "data/blob.bin",
    )

Code assets come from the packages' own build hooks, which rules_dart runs. A
native library Bazel builds itself is bound to an asset id with rules_dart's
`dart_code_asset`, listed in the owning `flutter_library` or `flutter_plugin`'s
`code_assets`.

## Contents

- [`flutter_data_asset`](#flutter_data_asset)

## `flutter_data_asset`

*Rule*

```starlark
load("@rules_flutter//flutter:native_assets.bzl", "flutter_data_asset")
```

Captures a Native Assets `DataAsset` declaration.

### Attributes

| Attribute | Type | Mandatory | Default | Description |
| --- | --- | --- | --- | --- |
| `name` | `NAME` | Yes | — | A unique name for this target. |
| `asset_id` | `STRING` | Yes | — | Native Assets `DataAsset` id of the form `package:<pkg>/<within-package-name>`. Bundled at `flutter_assets/packages/<pkg>/<within-package-name>`. |
| `file` | `LABEL` | Yes | — | The data file to bundle. A single file label. |
