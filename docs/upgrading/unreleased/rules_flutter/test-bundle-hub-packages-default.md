### `//flutter:test_bundle_hub_packages` now defaults to `False`

**Who is affected:** pubspec-less `flutter_test` targets without an explicit `pub_packages` that rely on assets, fonts, shaders, or licences from a package of the project's `flutter.pub` hub outside their `deps` closure.

**Before / after:**

```starlark
# Before (1.17.x): pubspec-less flutter_test bundled every regular dependency of @<hub>//packages:main.
# After (1.18.0): pubspec-less flutter_test drops the hub edge and bundles only its deps (plus sky_engine in the package config for NOTICES).
flutter_test(
    name = "widget_test",
    main = "test/widget_test.dart",
    deps = ["@deps//:flutter", "@deps//:flutter_test", "@deps//:cupertino_icons"],
)
```

**What to do:**

If a test fails with `Unable to load asset: "packages/<pkg>/<path>".`, add `@<hub>//:<pkg>` to the test's `deps`. For icons from an undeclared hub package (such as `cupertino_icons`), a comparison with a golden turns red since the picture differs, and a test without a golden stays green; add that package to `deps` or restore the old default. To bring back the old behaviour across the whole workspace, add this line to `.bazelrc`:

```text
test --@rules_flutter//flutter:test_bundle_hub_packages=true
```
