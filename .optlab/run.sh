#!/usr/bin/env bash
# What each edit of a debug app runs again, and which of it had the same result. No variant: main only.
set -euo pipefail
sed -i '/output_base/d' ~/.bazelrc # setup-bazel names one output base, which two workspaces would share
export T="$RUNNER_TEMP" L="$HEAD/.optlab" S="$GITHUB_STEP_SUMMARY"
. "$L/sections.sh"
check() {
  for v in linux web tests; do python3 "$L/loop_ws.py" "$T/$v" "$BASE"; done
  cd "$T/linux"; last 2 bazel build --nobuild -c dbg //:app_linux
  cd "$T/tests"; last 2 bazel build --nobuild //:widget_test //:project_files_test //packages/...
}
linux() { python3 "$L/edits.py" "$T/linux" "$BASE" "Linux desktop, debug" "bazel build -c dbg //:app_linux"; cd "$T/linux"; bazel shutdown; }
tests() {
  python3 "$L/edits.py" "$T/tests" "$BASE" "tests" "bazel test //:widget_test //:project_files_test //packages/counter_lib:counter_lib_test" nothing touch "BUILD comment" "library Dart: body" \
    "library Dart: comment at the end" "library Dart: new public function" "asset: content" "shader: comment" "l10n: text of a message" "pubspec: comment" "pubspec: version" "library pubspec: description" "plugin added"
  cd "$T/tests"; bazel shutdown
}
web() {
  python3 "$L/edits.py" "$T/web" "$BASE" "web, debug" "bazel build -c dbg //:web" nothing "app Dart: comment" "app Dart: body" "library Dart: comment at the end" "asset: content" "font: content" "shader: comment" "shader: code" \
    "l10n: description only" "l10n: text of a message" "pubspec: comment" "web/index.html" "plugin added"
}
smoke check
section linux linux
section tests tests
section web web
finish
