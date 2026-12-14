# Profile mode of an Android integration test on the emulator: main (A) and the app as a flutter_application (B). Which spellings work, and the rebuild time.
sudo chmod 666 /dev/kvm; A="$BASE/rules_flutter/e2e/android_template" B="$HEAD/rules_flutter/e2e/android_template"; bad=0
for s in A B; do cd "${!s}"; mkdir -p integration_test
cat > integration_test/app_test.dart <<'D'
import 'package:android_template/main.dart' as app;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('mode: debug=$kDebugMode profile=$kProfileMode release=$kReleaseMode', (tester) async {
    await tester.pumpWidget(const app.MyApp());
    await tester.tap(find.byTooltip('Increment'));
    await tester.pump();
    expect(find.text('1'), findsOneWidget);
  });
}
D
sed -i 's/"flutter_library", "flutter_test")/"flutter_integration_test", "flutter_library", "flutter_test")/' BUILD.bazel
python3 - <<'P'
deps = '["@deps//:cupertino_icons", "@deps//:flutter", "@deps//:flutter_test", "@deps//:material_ui"]'
with open("BUILD.bazel", "a") as f:
    for n, extra in (("it_debug", ""), ("it_attr", "profile = True,"), ("it_attr_variant", 'profile = True, android_variant = "profile",'), ("it_variant", 'android_variant = "profile",')):
        f.write(f'\nflutter_integration_test(name = "{n}", package_name = "android_template", size = "large", tags = ["manual"], srcs = ["integration_test/app_test.dart"], app_srcs = glob(["lib/**/*.dart"]), android_app = flutter_android_app, platform = "android", pubspec = "pubspec.yaml", {extra} deps = {deps})\n')
P
for t in it_debug it_attr it_attr_variant it_variant; do x=PASS; timeout 400 bazel test --test_timeout=240 --test_output=all //:$t >/tmp/t.log 2>&1 || x=FAIL; cp /tmp/t.log "$O/profile-$s-$t.log"
  echo "$s $t: $x | $(grep -E "mode: debug|ERROR|rror:|FATAL|F/|premature|No target-compatible|no variant" /tmp/t.log | cut -c1-260 | head -5 | tr '\n' ' ')" | sum; for f in bazel-bin/__${t}_android_apk.apk; do [ -e "$f" ] && echo "   $(unzip -l "$f" | grep -oE "[^ ]*(libapp.so|kernel_blob.bin)$" | tr '\n' ' ')" | sum; done
  [ $x = PASS ] || { tail -45 /tmp/t.log | cut -c1-400; [ $s = A ] || bad=1; }; done; bazel shutdown; done
export VARIANTS="A=$A B=$B"
python3 "$L/blocks.py" "Android integration test in profile mode, build after an edit of the app" 6 1 'echo "String edit$RANDOM$RANDOM() => \"$RANDOM\";" >> lib/main.dart' "bazel build --disk_cache= //:it_attr_variant"
exit $bad
