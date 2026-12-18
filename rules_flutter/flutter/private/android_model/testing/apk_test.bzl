"""A test of what a `flutter_android_app` built: the whole APK and its splits."""

load("@rules_java//java:defs.bzl", "java_binary")
load("//flutter/private/android_model:rules.bzl", "rdf_android_test")

def _wrapped_android_test(name, main_class, data, args, default_size, **kwargs):
    bin_name = name + "_bin"
    java_binary(
        name = bin_name,
        testonly = True,
        main_class = main_class,
        runtime_deps = [Label("//flutter/private/android_model/testing:apk_check")],
        tags = ["manual"],
        visibility = ["//visibility:private"],
    )
    rdf_android_test(
        name = name,
        size = kwargs.pop("size", default_size),
        binary = ":" + bin_name,
        data = data,
        args = args,
        **kwargs
    )

def _quoted(value):
    """One argument of the test, as `args` wants it: `$` and the shell's characters kept."""
    return "'%s'" % value.replace("$", "$$").replace("'", "'\\''")

def android_apk_test(
        name,
        app,
        hub = "@android_model//:",
        abi = None,
        splits = [],
        classes = [],
        absent_classes = [],
        entries = [],
        absent_entries = [],
        split_classes = {},
        split_entries = {},
        version_name = None,
        version_code = None,
        badging = [],
        strings = {},
        string_files = {},
        signed = True,
        certificate_sha256 = None,
        page_size = True,
        **kwargs):
    """Builds `app`'s APKs and checks them.

    Always checked: the whole APK defines no class twice, holds no class file, stores native
    libraries uncompressed at 16 KB boundaries, and is signed (v2); with `splits`, the splits hold
    the same classes and files as the whole APK and no class twice. With `page_size`, its 64-bit
    native libraries are ready for 16 KB memory pages (as `page_size_check` of the app checks them).

    Args:
      name: test name.
      app: name of the `flutter_android_app` target in this package.
      hub: label prefix of the pin's repository, for aapt2.
      abi: check the APK of this ABI (an app built with `split_per_abi`) instead of the whole one.
      splits: names of the app's splits besides `base` (`app`, `dart`, a project's target name).
      classes: class descriptors the app must define, for example `Lcom/example/Plugin;`.
      absent_classes: class descriptors it must not define.
      entries: APK entries it must hold.
      absent_entries: glob patterns no entry may match.
      split_classes: split name to a class that must be in that split and in no other.
      split_entries: split name to an entry that must be in that split and in no other.
      version_name: the versionName of the manifest.
      version_code: the versionCode of the manifest.
      badging: lines that `aapt2 dump badging` must print for the APK, whole, for example
        `application-label:'My App'`: what the merged manifest says.
      strings: string resources the APK must have, name to a regular expression the whole value of
        the default configuration must match, as `aapt2 dump resources` prints it.
      string_files: string resources the APK must have, name to the label of a values file (in this
        package) that holds the string's value.
      signed: False for a release whose signing configuration is not the debug one: the build must
        leave it unsigned.
      certificate_sha256: the SHA-256 fingerprint of the certificate the APK and every split must be
        signed with (`keytool -list -v` prints it), for example that of the debug key store.
      page_size: False for an app that packages a 64-bit native library that is not ready for 16 KB
        memory pages (a LOAD segment aligned to less, or a RELRO segment that ends inside a page).
      **kwargs: common test attributes.
    """
    apk = ":%s_apk%s" % (app, ("_" + abi.replace("-", "_")) if abi else "")
    data = [apk, hub + "aapt2"]
    args = ["--apk", "$(rootpath %s)" % apk, "--aapt2", "$(rootpath %saapt2)" % hub]
    for split in (["base"] + splits) if splits else []:
        label = ":%s_base" % app if split == "base" else ":%s_split_%s" % (app, split)
        data.append(label)
        args += ["--split", "%s=$(rootpath %s)" % (split, label)]
    for c in classes:
        args += ["--class", _quoted(c)]
    for c in absent_classes:
        args += ["--no-class", _quoted(c)]
    for e in entries:
        args += ["--entry", e]
    for e in absent_entries:
        args += ["--no-entry", _quoted(e)]
    for split, c in split_classes.items():
        args += ["--split-class", _quoted("%s=%s" % (split, c))]
    for split, e in split_entries.items():
        args += ["--split-entry", "%s=%s" % (split, e)]
    if version_name != None:
        args += ["--version-name", version_name]
    if version_code != None:
        args += ["--version-code", str(version_code)]
    for line in badging:
        args += ["--badging", _quoted(line)]
    for rname, pattern in strings.items():
        args += ["--string", _quoted("%s=%s" % (rname, pattern))]
    for rname, values in string_files.items():
        data.append(values)
        args += ["--string-file", "%s=$(rootpath %s)" % (rname, values)]
    if not signed:
        args += ["--signed", "false"]
    if certificate_sha256:
        args += ["--certificate-sha256", certificate_sha256]
    if not page_size:
        args += ["--page-size", "false"]
    _wrapped_android_test(
        name = name,
        main_class = "rules_flutter.android.testing.ApkCheck",
        data = data,
        args = args,
        default_size = "small",
        **kwargs
    )

def android_bundle_test(
        name,
        app,
        hub = "@android_model//:",
        entries = [],
        absent_entries = [],
        version_name = None,
        version_code = None,
        signed = True,
        certificate_sha256 = None,
        page_size = True,
        **kwargs):
    """Builds `app`'s app bundle and checks it.

    Always checked: the bundle has a `base` module with a manifest, a resource table and dex files,
    and a bundle configuration, and is signed as a jar (or, with `signed = False`, is not). With
    `page_size`, its 64-bit native libraries are ready for 16 KB memory pages.

    Args:
      name: test name.
      app: name of the `flutter_android_app` target in this package.
      hub: label prefix of the pin's repository, for aapt2.
      entries: entries the bundle must hold, for example `base/lib/arm64-v8a/libapp.so`.
      absent_entries: glob patterns no entry may match.
      version_name: the versionName of the base module's manifest.
      version_code: the versionCode of the base module's manifest.
      signed: False for a release whose signing configuration is not the debug one.
      certificate_sha256: the SHA-256 fingerprint of the certificate the bundle must be signed with.
      page_size: False for an app that packages a 64-bit native library not ready for 16 KB pages.
      **kwargs: common test attributes.
    """
    bundle = ":%s_bundle" % app
    data = [bundle]
    args = ["--bundle", "$(rootpath %s)" % bundle]
    if version_name != None or version_code != None:
        data.append(hub + "aapt2")
        args += ["--aapt2", "$(rootpath %saapt2)" % hub]
    if version_name != None:
        args += ["--version-name", version_name]
    if version_code != None:
        args += ["--version-code", str(version_code)]
    for e in entries:
        args += ["--entry", e]
    for e in absent_entries:
        args += ["--no-entry", _quoted(e)]
    if not signed:
        args += ["--signed", "false"]
    if certificate_sha256:
        args += ["--certificate-sha256", certificate_sha256]
    if not page_size:
        args += ["--page-size", "false"]
    _wrapped_android_test(
        name = name,
        main_class = "rules_flutter.android.testing.ApkCheck",
        data = data,
        args = args,
        default_size = "small",
        **kwargs
    )

def android_sign_test(name, app, **kwargs):
    """Runs `app`'s sign programs with a key made in the test and checks what they signed.

    For an app whose signing configuration is its own (the build leaves its APKs and its bundle
    unsigned, and `bazel run :<app>_sign` and `:<app>_bundle_sign` sign them): the test makes a key
    store, gives it to both programs in their environment, as a CI job does, and checks that every
    APK has a v2 signature with that key's certificate and that the bundle verifies as a jar signed
    with it.

    Args:
      name: test name.
      app: name of the `flutter_android_app` target in this package.
      **kwargs: common test attributes.
    """
    programs = [":%s_sign" % app, ":%s_bundle_sign" % app]
    _wrapped_android_test(
        name = name,
        main_class = "rules_flutter.android.testing.SignCheck",
        data = programs,
        args = ["--sign", "$(rootpath %s)" % programs[0], "--bundle-sign", "$(rootpath %s)" % programs[1]],
        default_size = "medium",
        **kwargs
    )
