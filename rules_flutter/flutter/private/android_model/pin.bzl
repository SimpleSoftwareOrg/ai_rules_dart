"""The pin step of the Android model as a runnable target."""

load("@rules_java//java:java_binary.bzl", "java_binary")
load(":rules.bzl", "rdf_android_tool")

def flutter_android_pin(name = "android_pin", out = "android_model.json", variants = [], gradle_fallback = [], ignored_gradle_plugins = [], ignored_gradle_tasks = [], init_scripts = [], **kwargs):
    """`bazel run //:android_pin`: Gradle writes the app's Android model, once.

    Call it in the BUILD file beside the app's `pubspec.yaml`. Running it executes the app's own Gradle
    wrapper (`android/gradlew`) with an init script that dumps the model of the app and of every plugin
    project, with the resolved Maven graph and hashes, into `out`. Check that file in and name it in
    `android_model.pin(model = ...)`. Run it again when the lock, a Gradle file or the plugin set
    changes; a build with a stale pin fails and says so.

    It needs what a stock Flutter Android build needs (a JDK, the Android SDK, `flutter pub get` done);
    a build needs none of that. `bazel run //:android_pin -- --check` fails when the file is not what
    Gradle gives now, without writing it.

    Args:
      name: target name; `android_pin` is what error messages name.
      out: the pin file, relative to this package.
      variants: app variants to record, for example `["debug", "devDebug"]`. By default every variant
        of the `debug` build type.
      gradle_fallback: Experimental. Gradle paths of plugin projects the model cannot express (a Gradle plugin that
        generates code, for example); they are recorded as built by Gradle itself.
      ignored_gradle_plugins: Gradle plugin classes the pin accepts although the rules do not run them,
        for a plugin that leaves the app as it is (one that only tests, checks style or uploads): a
        class name such as `com.example.FooPlugin`, or a prefix that ends with `.`. The pin records
        which classes it ignored, project by project, and the build prints them. A plugin that
        generates code or resources, adds a dependency or rewrites bytecode is then missing from the
        app without an error: see "Gradle plugins" in docs/android-model.md for what each loses.
        Plugins the rules know to be harmless need no entry.
      ignored_gradle_tasks: Gradle tasks the pin accepts although no build runs them, by name (`lint`,
        in every project) or by path (`:app:lint`). The pin fails on a task that a variant's build
        waits for (from `preBuild`, sources, resources, assets and native libraries) and that is not
        one of AGP, Kotlin, KSP, google-services or Flutter's Gradle plugin, since what it writes
        would be missing: an `Exec`, `Copy` or `Download` task, or one with code of a build file or
        buildSrc. List a task that changes nothing the app is built from (a lint or report task), or
        one whose files are already in the sources. The pin records which tasks it ignored, and the
        build prints them. See "Gradle tasks" in docs/android-model.md.
      init_scripts: labels of extra Gradle init scripts, applied to the pin run (`gradlew -I <script>`)
        after the rules' own, in the order given. They shape what Gradle resolves while pinning, without
        a change to the app's or a plugin's Gradle files: a repository that serves a vendored AAR
        (`flatDir` plus `implementation(name: ..., ext: 'aar')` gives Gradle a module with no group and
        no address, so give it a coordinate with `resolutionStrategy.eachDependency { useTarget(...) }`
        and serve the file from a Maven-layout directory of the workspace; the pin then records it as
        `ws:<path>`). Only the pin run applies them; a Bazel build and the Gradle build of a
        `gradle_fallback` project never do. Init scripts also run in the builds the app
        includes (Flutter's tool build, for example), some of which forbid project repositories: a script
        that adds repositories starts with `if (gradle.parent != null) return`. The pin does not record
        them, so pin again when one changes.
      **kwargs: common attributes (`tags`, `visibility`).
    """
    init = Label("//flutter/private/android_model/tools:model.init.gradle")
    pub_get_helper = Label("//flutter/private/tools:flutter_pub_get")
    cli_info = Label("@flutter_cli_sdk//:cli_info.json")
    args = [
        "--app",
        native.package_name() or ".",
        "--out",
        out,
        "--init",
        "$(rootpath %s)" % init,
        "--pub-get-helper",
        "$(rootpath %s)" % pub_get_helper,
        "--cli-info",
        "$(rootpath %s)" % cli_info,
    ]
    if variants:
        args += ["--variants", ",".join(variants)]
    if gradle_fallback:
        args += ["--fallback", ",".join(gradle_fallback)]
    for cls in ignored_gradle_plugins:
        if not cls or "," in cls or " " in cls:
            fail("flutter_android_pin: ignored_gradle_plugins: %r is not a class name or a prefix that ends with `.`" % cls)
    if ignored_gradle_plugins:
        args += ["--ignored-plugins", ",".join(ignored_gradle_plugins)]
    for task in ignored_gradle_tasks:
        if not task or "," in task or " " in task:
            fail("flutter_android_pin: ignored_gradle_tasks: %r is not a task name or path" % task)
    if ignored_gradle_tasks:
        args += ["--ignored-tasks", ",".join(ignored_gradle_tasks)]
    for script in init_scripts:
        args += ["--init-extra", "$(rootpath %s)" % script]
    java_binary(
        name = name + "_raw",
        main_class = "rules_flutter.android.Pin",
        runtime_deps = [Label("//flutter/private/android_model/tools:pin_lib")],
        tags = ["manual"],
        visibility = ["//visibility:private"],
    )
    tool_kwargs = {k: v for k, v in kwargs.items()}
    rdf_android_tool(
        name = name,
        binary = ":" + name + "_raw",
        data = [init, pub_get_helper, cli_info] + init_scripts,
        args = args,
        **tool_kwargs
    )
