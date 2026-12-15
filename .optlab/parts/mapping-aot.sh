# Does an AOT program find its code asset when the mapping in its kernel also names other targets? ffi_example on Linux, -c opt: as it is, with a second target in the kernel's mapping, and with an empty mapping (must fail if the mapping in the kernel is what counts).
sudo apt-get update -qq >/dev/null 2>&1 || true; sudo apt-get install -y -qq xvfb libegl1 libgles2 libgl1 libgtk-3-0 >/dev/null 2>&1 || echo "apt failed"
F="$HEAD/rules_flutter/flutter/private/flutter_application.bzl"; cp "$F" /tmp/app.bzl; cd "$HEAD/rules_flutter/e2e/ffi_example"; bad=0
for v in plain two-targets empty; do cp /tmp/app.bzl "$F"; V=$v python3 - "$F" <<'P'
import os, sys
v = os.environ["V"]; p = sys.argv[1]; s = open(p).read(); a = "            native_assets_manifest = assets.manifest_file,\n            native_assets = assets.native_assets,"
assert a in s
if v != "plain":
    s = s.replace(a, a.replace("assets.manifest_file", "_lab_mapping(ctx, assets.manifest_file)"))
    cmd = """sed 's|"native-assets":{|"native-assets":{"android_arm64":{"package:none/none.dart":["relative","none.so"]},|' "$1" > "$2"; cat "$2" """ if v == "two-targets" else """printf '{"format-version":[1,0,0],"native-assets":{}}' > "$2" """
    s = s.replace("def _compile_application_kernel(", f'def _lab_mapping(ctx, f):\n    o = ctx.actions.declare_file(ctx.label.name + ".lab_mapping.json")\n    ctx.actions.run_shell(command = {cmd!r}, arguments = [f.path, o.path], inputs = [f], outputs = [o])\n    return o\n\ndef _compile_application_kernel(', 1)
open(p, "w").write(s)
P
  x=PASS; LIBGL_ALWAYS_SOFTWARE=1 xvfb-run -a bazel test -c opt --aspects= --output_groups= --spawn_strategy=local --strategy=TestRunner=standalone --test_tag_filters= --test_output=all --test_env=DISPLAY --test_env=XAUTHORITY --test_env=LIBGL_ALWAYS_SOFTWARE //:verify_linux_runtime_test >/tmp/t.log 2>&1 || x=FAIL; cp /tmp/t.log "$O/mapping-$v.log"
  echo "ffi_example, Linux, -c opt, mapping $v: $x | $(grep -E "ffi_example_result|native-assets|ERROR|rror:|asset" /tmp/t.log | cut -c1-300 | head -5 | tr '\n' ' ')" | sum; find -L bazel-bin/ -maxdepth 4 -name "*lab_mapping.json" 2>/dev/null | head -2 | xargs -r head -c 500; [ "$x" = PASS ] || tail -40 /tmp/t.log | cut -c1-300; [ "$v" = empty ] || [ "$x" = PASS ] || bad=1; done
cp /tmp/app.bzl "$F"; bazel shutdown; exit $bad
