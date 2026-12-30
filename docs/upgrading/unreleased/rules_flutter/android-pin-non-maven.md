### `bazel run //:android_pin` refuses Ivy (non-Maven) and `flatDir` artifacts that Bazel fetches

**Who is affected:** Android apps whose Gradle build resolves an artifact that Bazel must fetch from an Ivy repository
without `layout("maven")`, or from a `flatDir` repository. An existing pin keeps building; the next run of
`bazel run //:android_pin` stops and names the repository. Compile-only and annotation-processor dependencies of
`gradle_fallback` projects and unreachable library variants are allowed.

**Before / after:** `android_pin` previously wrote wrong Maven addresses (or other repositories' addresses) for
artifacts from pattern-only Ivy and `flatDir` repositories. Now it refuses those repositories because Bazel fetches
only from the Maven layout.

**What to do:** move the artifact to a Maven repository, switch an Ivy repository to `ivy { layout("maven") }`, or, for
a local `.jar`/`.aar` file inside the workspace, reference it with `files(...)` or `fileTree(...)`. See
[Private repositories](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/android-model.md#private-repositories)
and [Local `.jar` and `.aar` files](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/android-model.md).
