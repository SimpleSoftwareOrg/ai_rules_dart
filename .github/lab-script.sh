#!/usr/bin/env bash
set -euo pipefail

export JAVA_HOME="${JAVA_HOME_21_X64:-$JAVA_HOME}"
[ -d rules_flutter ] && cd rules_flutter
ROOT="$(pwd)"
APP="$ROOT/e2e/android_agp8"
RED="$ROOT/e2e/android_model_red"

make_jar() {
  python3 - "$1" "$2" "$3" <<'PY'
import sys, zipfile, os
path, entry, content = sys.argv[1], sys.argv[2], sys.argv[3]
os.makedirs(os.path.dirname(path), exist_ok=True)
with zipfile.ZipFile(path, 'w') as z:
    z.writestr(entry, content)
PY
}

show_model() {
  python3 - "$APP/android_model.json" <<'PY'
import json, sys
m = json.load(open(sys.argv[1]))
print("jar_dirs:", json.dumps(m.get("jar_dirs"), indent=2))
print("workspace_jar_dirs:", json.dumps(m.get("workspace_jar_dirs"), indent=2))
print("file inputs:", sorted(k for k in m.get("inputs", {}) if any(x in k for x in ("more/", "filt_", "union_", "lazy_dir", "eqdir", "qdir", "vendor", "README", "mixed", "gen"))))
print("file artifacts:", sorted(k for k in m.get("artifacts", {}) if k.startswith("file/")))
def expand(cp):
    x = m["classpaths"][cp]
    if isinstance(x, list): return x
    b = expand(x["base"]); out = []; d = 0
    for at, drop, put in x["edits"]:
        out.extend(b[d:at]); out.extend(put); d = at + drop
    out.extend(b[d:]); return out
for pname in sorted(m.get("projects", {})):
    for vn, vj in m["projects"][pname].get("variants", {}).items():
        if vn not in ("debug", "release"): continue
        for w in ("runtime", "compile"):
            fs = [e for e in expand(vj[w]) if e.startswith("file:")]
            if fs: print(f"REFUSED {pname}@{vn} {w}:", fs)
PY
}

backup_dir="$(mktemp -d)"
cp -a "$APP/android" "$backup_dir/android"
cp -a "$APP/android_model.json" "$backup_dir/android_model.json"
restore_app() {
  rm -rf "$APP/android"
  cp -a "$backup_dir/android" "$APP/android"
  cp -a "$backup_dir/android_model.json" "$APP/android_model.json"
}

echo "=== WARM FLUTTER ==="
(cd "$APP" && bazel run @rules_flutter//flutter:flutter -- --version)

echo "=== PROBE A1: twin release jar replaced -> build //:android_release_apk ==="
make_jar "$APP/android/app/sdk/release/vendor.jar" "dev/rdf/vendor/version.txt" "NEW RELEASE VENDOR"
set +e
(cd "$APP" && bazel build //:android_release_apk) 2>&1 | tail -n 30
echo "RC_A1=${PIPESTATUS[0]}"
set -e

echo "=== PROBE A2: twin release jar deleted -> build //:android_release_apk ==="
rm -f "$APP/android/app/sdk/release/vendor.jar"
set +e
(cd "$APP" && bazel build //:android_release_apk) 2>&1 | tail -n 30
echo "RC_A2=${PIPESTATUS[0]}"
set -e

restore_app

echo "=== PROBE B: fileTree edge cases, nested dirs, bin dir, Filtered/Union/Closure, eq char, app root ==="
make_jar "$APP/android/app/more/a.jar" "p/A.txt" "a"
make_jar "$APP/android/app/more/deep/b.jar" "p/B.txt" "b"
make_jar "$APP/android/app/more/bin/c.jar" "p/C.txt" "c"
mkdir -p "$APP/android/app/filt_empty"
make_jar "$APP/android/app/filt_sub/sub/d.jar" "p/D.txt" "d"
mkdir -p "$APP/android/app/union_empty"
make_jar "$APP/android/app/union_nonempty/e.jar" "p/E.txt" "e"
make_jar "$APP/android/app/lazy_dir/f.jar" "p/F.txt" "f"
make_jar "$APP/android/app/eqdir/a=b.jar" "p/Eq.txt" "eq"
cat >> "$APP/android/app/build.gradle.kts" <<'EOF'

dependencies {
    implementation(fileTree("more") { include("*.jar") })
    implementation(fileTree("more/deep") { include("*.jar") })
    implementation(fileTree("more") { include("**/*.jar") })
    implementation(fileTree(".") { include("more/*.jar") })
    implementation(fileTree("filt_empty").matching { include("*.jar") })
    implementation(fileTree("filt_sub").matching { include("**/*.jar") })
    implementation(fileTree("union_empty").plus(fileTree("union_nonempty")))
    implementation(files(java.util.concurrent.Callable { fileTree("lazy_dir") }))
    implementation(files("eqdir/a=b.jar"))
    implementation(fileTree("../..") { include("none/*.jar") })
}
EOF

set +e
(cd "$APP" && bazel run //:android_pin) 2>&1 | tail -n 40
echo "RC_B_PIN=${PIPESTATUS[0]}"
set -e
show_model

echo "--- Probe B1: pin_check immediately after pin ---"
set +e
(cd "$APP" && bazel build //:android_pin_check) 2>&1 | tail -n 30
echo "RC_B1=${PIPESTATUS[0]}"
set -e

echo "--- Probe B2: add more/bin/added.jar ---"
make_jar "$APP/android/app/more/bin/added.jar" "p/Add.txt" "add"
set +e
(cd "$APP" && bazel build //:android_pin_check) 2>&1 | tail -n 25
echo "RC_B2=${PIPESTATUS[0]}"
set -e
rm -f "$APP/android/app/more/bin/added.jar"

echo "--- Probe B3: add filt_empty/new.jar ---"
make_jar "$APP/android/app/filt_empty/new.jar" "p/N.txt" "n"
set +e
(cd "$APP" && bazel build //:android_pin_check) 2>&1 | tail -n 20
echo "RC_B3=${PIPESTATUS[0]}"
set -e
rm -f "$APP/android/app/filt_empty/new.jar"

echo "--- Probe B4: add filt_sub/new.jar ---"
make_jar "$APP/android/app/filt_sub/new.jar" "p/N.txt" "n"
set +e
(cd "$APP" && bazel build //:android_pin_check) 2>&1 | tail -n 20
echo "RC_B4=${PIPESTATUS[0]}"
set -e
rm -f "$APP/android/app/filt_sub/new.jar"

echo "--- Probe B5: add union_empty/new.jar ---"
make_jar "$APP/android/app/union_empty/new.jar" "p/N.txt" "n"
set +e
(cd "$APP" && bazel build //:android_pin_check) 2>&1 | tail -n 20
echo "RC_B5=${PIPESTATUS[0]}"
set -e
rm -f "$APP/android/app/union_empty/new.jar"

echo "--- Probe B6: add lazy_dir/new.jar ---"
make_jar "$APP/android/app/lazy_dir/new.jar" "p/N.txt" "n"
set +e
(cd "$APP" && bazel build //:android_pin_check) 2>&1 | tail -n 20
echo "RC_B6=${PIPESTATUS[0]}"
set -e
rm -f "$APP/android/app/lazy_dir/new.jar"

restore_app

echo "=== PROBE C1: quote in jar filename ==="
make_jar "$APP/android/app/qdir/a\"b.jar" "p/Q.txt" "q"
cat >> "$APP/android/app/build.gradle.kts" <<'EOF'

dependencies {
    implementation(files("qdir/a\"b.jar"))
}
EOF
set +e
(cd "$APP" && bazel run //:android_pin) 2>&1 | tail -n 20
echo "RC_C1_PIN=${PIPESTATUS[0]}"
set -e
show_model
set +e
(cd "$APP" && bazel build //:android_apk) 2>&1 | tail -n 30
echo "RC_C1_BUILD=${PIPESTATUS[0]}"
set -e

restore_app

echo "=== PROBE C2: README.txt in notes/libs + mixed files(static, task) + task-made aar in fallback ==="
echo "readme" > "$APP/android/notes/libs/README.txt"
make_jar "$APP/android/app/mixed/static.jar" "p/S.txt" "s"
make_jar "$APP/android/notes/gen_src.aar" "AndroidManifest.xml" '<manifest package="dev.rdf.gen"/>'
cat >> "$APP/android/app/build.gradle.kts" <<'EOF'

val makeJar = tasks.register<Copy>("makeJar") {
    from("mixed/static.jar")
    into(layout.buildDirectory.dir("made"))
    rename { "made.jar" }
}
dependencies {
    implementation(files("mixed/static.jar", makeJar.map { it.destinationDir.resolve("made.jar") }))
}
EOF
cat >> "$APP/android/notes/build.gradle.kts" <<'EOF'

val makeAar = tasks.register<Copy>("makeAar") {
    from("gen_src.aar")
    into(layout.buildDirectory.dir("made_aar"))
    rename { "made.aar" }
}
dependencies {
    implementation(files(makeAar.map { it.destinationDir.resolve("made.aar") }))
}
EOF
set +e
(cd "$APP" && bazel run //:android_pin -- --fallback=:notes) 2>&1 | tail -n 30
echo "RC_C2_PIN=${PIPESTATUS[0]}"
set -e
show_model
set +e
(cd "$APP" && bazel build --nobuild //:android) 2>&1 | tail -n 30
echo "RC_C2_BUILD=${PIPESTATUS[0]}"
set -e

echo "=== PROBE D: non-ASCII Bazel output_user_root with local_file ==="
set +e
(cd "$RED" && bazel --output_user_root=/tmp/rdf_ä_out build --repository_cache= @am_file_182590ef9d476abe_ok//:jar) 2>&1 | tail -n 25
echo "RC_D=${PIPESTATUS[0]}"
set -e

echo "=== PROBE E: gradle_fallback README.txt ignored vs non-fallback README.txt refused ==="
restore_app
echo "readme" > "$APP/android/notes/libs/README.txt"
set +e
(cd "$APP" && bazel run //:android_pin) 2>&1 | tail -n 20
echo "RC_E_PIN=${PIPESTATUS[0]}"
set -e
show_model
set +e
(cd "$APP" && bazel build --nobuild //:android) 2>&1 | tail -n 25
echo "RC_E_BUILD=${PIPESTATUS[0]}"
set -e

restore_app
echo "=== DONE ==="
