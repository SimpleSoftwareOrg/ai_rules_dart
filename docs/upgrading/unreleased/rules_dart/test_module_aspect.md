### `@rules_dart//dart:test_module_aspect` is removed

**Who is affected:** builds that set `--@rules_dart//dart:test_module_aspect` in `.bazelrc` or on the command line.

**Before / after:**

```sh
# before
common --@rules_dart//dart:test_module_aspect

# after (remove the line; dart_test uses its default configuration transition)
```

**What to do:**

Remove `--@rules_dart//dart:test_module_aspect` from `.bazelrc` and scripts. Bazel stops with an error if the unknown flag remains. `dart_test_runner_binary` stays as another name of `dart_binary`. `library_kernel_options` still accepts `test_vm` and ignores it.
