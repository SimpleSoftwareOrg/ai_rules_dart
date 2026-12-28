"""Bootstrap template substitutions for `flutter_integration_test`.

The web, Linux and Android bootstrap generators expand their Dart templates
through the same binding and harness-URL substitutions. They live here so the
per-platform rule files and the iOS bootstrap rule load one definition.
"""

load("//flutter/private:constants.bzl", "GENERATED_DART_VERSION")
load(
    "//flutter/private:integration_test_bootstrap_snippets.bzl",
    "LINUX_HARNESS_URL_PROLOGUE",
    "integration_test_binding_substitutions",
)

visibility(["//flutter/..."])

_RUN_TEST_GROUP_HELPER = """Future<void> _runTestGroup(
  String name,
  FutureOr<void> Function() testMain,
) async {
  Future<void>? pending;
  var groupExited = false;
  group(name, () {
    try {
      final Object? result = (testMain as dynamic)();
      if (result is Future) {
        pending = result.then<void>((_) {});
      }
    } finally {
      groupExited = true;
    }
  });
  if (pending != null) {
    try {
      await pending;
    } on StateError catch (error, stackTrace) {
      if (groupExited &&
          error.message.contains('once tests have begun running')) {
        Error.throwWithStackTrace(
          StateError(
            'Multi-file integration test "$name" attempted to register tests '
            'after its synchronous `group()` body exited (e.g. after an '
            '`await` in an `async main()`). In multi-file '
            '`flutter_integration_test` suites, declare all `test()` / '
            '`testWidgets()` / `group()` calls synchronously and move '
            'async initialization into `setUpAll()`.',
          ),
          stackTrace,
        );
      }
      rethrow;
    }
  }
}

"""

def _escape_dart_string(value):
    """Escapes characters special in a single-quoted Dart string literal."""
    return (
        value
            .replace("\\", "\\\\")
            .replace("'", "\\'")
            .replace("$", "\\$")
            .replace("\r", "\\r")
            .replace("\n", "\\n")
    )

def make_web_integration_bootstrap_content(test_import = None, has_integration_test = False, test_entries = None):
    """Build the substitutions for the web integration test bootstrap template.

    The program is `web_bootstrap.dart.tpl`, expanded per target by the rule
    with `ctx.actions.expand_template`. `make_web_wrapper_main_content` wraps
    the result so `ui_web.bootstrapEngine` initializes the Flutter web engine
    and implicit view before calling its `main()`. The bootstrap dials the
    harness back over a WebSocket carrying the run's token (from the page URL
    the launcher opens), so the harness adopts only this run's app.

    Args:
        test_import: Import URI for a single integration test entrypoint.
        has_integration_test: Whether `deps` exposes `package:integration_test`.
        test_entries: Optional list of `struct(import_uri, name)` for
            single- or multi-file integration test suites.

    Returns:
        A `{placeholder: replacement}` dict for `ctx.actions.expand_template`.
    """
    return _bootstrap_substitutions(test_import, has_integration_test, test_entries = test_entries)

def make_linux_integration_bootstrap_content(test_import = None, has_integration_test = False, test_entries = None):
    """Build the substitutions for the Linux desktop bootstrap template.

    The program is `linux_bootstrap.dart.tpl`. It initializes the live
    integration test binding (`IntegrationTestWidgetsFlutterBinding` when
    `package:integration_test` is in `deps`, or a built-in
    `LiveTestWidgetsFlutterBinding` subclass otherwise), connects to the host
    runner over the WebSocket URL in `FLUTTER_INTEGRATION_TEST_HARNESS_URL`,
    forwards uncaught errors, and drives the suite via `RemoteListener`.

    Args:
        test_import: Import URI for a single integration test entrypoint.
        has_integration_test: Whether `deps` exposes `package:integration_test`.
        test_entries: Optional list of `struct(import_uri, name)` for
            single- or multi-file integration test suites.

    Returns:
        A `{placeholder: replacement}` dict for `ctx.actions.expand_template`.
    """
    return _bootstrap_substitutions(
        test_import,
        has_integration_test,
        harness_url_prologue = LINUX_HARNESS_URL_PROLOGUE,
        test_entries = test_entries,
    )

def make_android_integration_bootstrap_content(test_import = None, has_integration_test = False, test_entries = None):
    """Build the substitutions for the Android bootstrap template.

    The program is `android_bootstrap.dart.tpl`. It initializes the live
    integration test binding (`IntegrationTestWidgetsFlutterBinding` when
    `package:integration_test` is in `deps`, or a built-in
    `LiveTestWidgetsFlutterBinding` subclass otherwise), connects to the host
    runner over a localhost WebSocket forwarded via `adb reverse` (accepting
    the harness URL via `dart_entrypoint_args`,
    `FLUTTER_INTEGRATION_TEST_HARNESS_URL`, or the default
    `ws://127.0.0.1:38427/__flutter_integration_ws__`), forwards uncaught
    errors, and drives the suite via `RemoteListener`.

    Args:
        test_import: Import URI for a single integration test entrypoint.
        has_integration_test: Whether `deps` exposes `package:integration_test`.
        test_entries: Optional list of `struct(import_uri, name)` for
            single- or multi-file integration test suites.

    Returns:
        A `{placeholder: replacement}` dict for `ctx.actions.expand_template`.
    """
    return _bootstrap_substitutions(test_import, has_integration_test, test_entries = test_entries)

def _bootstrap_substitutions(test_import, has_integration_test, harness_url_prologue = None, test_entries = None):
    """The template substitutions the platform bootstrap generators share.

    Args:
        test_import: Import URI for a single integration test entrypoint.
        has_integration_test: Whether `deps` exposes `package:integration_test`.
        harness_url_prologue: The URL prologue the template substitutes, or
            `None` for a template that resolves the harness URL itself.
        test_entries: Optional list of `struct(import_uri, name)` for
            single- or multi-file integration test suites.

    Returns:
        A `{placeholder: replacement}` dict for `ctx.actions.expand_template`.
    """
    if test_entries != None:
        if not test_entries:
            fail("flutter_integration_test bootstrap requires at least one test entry.")
        entries = test_entries
    elif test_import != None:
        entries = [struct(import_uri = test_import, name = "")]
    else:
        fail("flutter_integration_test bootstrap requires test_import or test_entries.")

    if len(entries) == 1:
        test_imports = "import '%s' as test_entrypoint;" % _escape_dart_string(entries[0].import_uri)
        test_helpers = ""
        test_run = "  await Future(test_entrypoint.main);"
    else:
        test_imports = "\n".join([
            "import '%s' as _t%d;" % (_escape_dart_string(entry.import_uri), i)
            for i, entry in enumerate(entries)
        ])
        test_helpers = _RUN_TEST_GROUP_HELPER
        test_run = "\n".join([
            "  await _runTestGroup('%s', _t%d.main);" % (_escape_dart_string(entry.name), i)
            for i, entry in enumerate(entries)
        ])

    binding = integration_test_binding_substitutions(has_integration_test)
    substitutions = {
        "{dart_version}": GENERATED_DART_VERSION,
        "{binding_import}": binding.import_stmt,
        "{binding_decl}": binding.decl,
        "{binding_init}": binding.init,
        "{test_imports}": test_imports,
        "{test_helpers}": test_helpers,
        "{test_run}": test_run,
    }
    if harness_url_prologue != None:
        substitutions["{harness_url_prologue}"] = harness_url_prologue
    return substitutions
