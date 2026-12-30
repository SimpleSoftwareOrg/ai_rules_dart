#!/usr/bin/env bash
set -euo pipefail

[ -d rules_flutter ] && cd rules_flutter
ROOT="$(pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"; [ -n "${SRV_PID:-}" ] && kill "$SRV_PID" 2>/dev/null || true' EXIT

# Make two pub-archive tarballs (pay-1.0.0 and pay-2.0.0) holding the same vendor.jar bytes.
python3 - "$TMP" <<'PY'
import hashlib, io, json, os, sys, tarfile, zipfile
tmp = sys.argv[1]
jar_buf = io.BytesIO()
with zipfile.ZipFile(jar_buf, 'w') as z:
    z.writestr('p/Pay.txt', 'same jar bytes')
jar_bytes = jar_buf.getvalue()
jar_sha = hashlib.sha256(jar_bytes).hexdigest()

srv = os.path.join(tmp, 'srv', 'api', 'archives')
os.makedirs(srv, exist_ok=True)
meta = {}
for v in ('1.0.0', '2.0.0'):
    tgz = os.path.join(srv, f'pay-{v}.tar.gz')
    with tarfile.open(tgz, 'w:gz') as tf:
        for name, data in (
            (f'android/libs/pay.jar', jar_bytes),
            ('android/AndroidManifest.xml', b'<manifest package="dev.rdf.pay"/>'),
            ('pubspec.yaml', f'name: pay\nversion: {v}\n'.encode()),
        ):
            ti = tarfile.TarInfo(name)
            ti.size = len(data)
            tf.addfile(ti, io.BytesIO(data))
    meta[v] = hashlib.sha256(open(tgz, 'rb').read()).hexdigest()

open(os.path.join(tmp, 'meta.json'), 'w').write(json.dumps({'jar_sha': jar_sha, 'jar_len': len(jar_bytes), 'tgz': meta}))
PY

PORT="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1]); s.close()')"
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$TMP/srv" >/dev/null 2>&1 &
SRV_PID=$!
sleep 0.5

WS="$TMP/ws"
mkdir -p "$WS/app1" "$WS/app2"
python3 - "$WS" "$TMP/meta.json" "$PORT" <<'PY'
import json, os, sys
ws, meta_path, port = sys.argv[1], sys.argv[2], sys.argv[3]
meta = json.load(open(meta_path))
jar_sha, jar_len = meta['jar_sha'], meta['jar_len']
key = f'file/{jar_sha[:16]}/pay.jar'
for idx, v in ((1, '1.0.0'), (2, '2.0.0')):
    host_dir = f'http:%47%47127.0.0.1:{port}'
    model = {
        'schema': 4,
        'artifacts': {
            key: {
                'coordinate': f'hosted/{host_dir}/pay-{v}/android/libs/pay.jar',
                'sha256': jar_sha,
                'size': jar_len,
                'urls': [f'pub:hosted/{host_dir}/pay-{v}/android/libs/pay.jar'],
            }
        },
        'classpaths': {},
        'inputs': {},
        'projects': {
            ':pay': {
                'dir': f'pub:hosted/{host_dir}/pay-{v}/android',
                'type': 'library',
                'build_features': {},
                'gradle_plugins': ['com.android.build.gradle.LibraryPlugin'],
                'java': {'source': '17', 'target': '17', 'core_library_desugaring': False},
                'namespace': 'dev.rdf.pay',
                'compile_sdk': 'android-34',
                'build_tools': '34.0.0',
                'ndk_version': '28.2.13676358',
                'variants': {
                    'debug': {
                        'build_type': 'debug',
                        'debuggable': True,
                        'sources': {'manifests': [f'pub:hosted/{host_dir}/pay-{v}/android/AndroidManifest.xml'], 'java': [], 'kotlin': [], 'res': [], 'assets': [], 'jni_libs': []},
                        'packaging': {},
                    }
                },
            }
        },
        'pub_packages': {
            f'pay-{v}': {
                'host': f'http://127.0.0.1:{port}',
                'sha256': meta['tgz'][v],
            }
        },
        'tool_classpaths': {},
        'tools': {'gradle': '8.14', 'agp': '8.11.1'},
    }
    app_dir = os.path.join(ws, f'app{idx}')
    open(os.path.join(app_dir, 'android_model.json'), 'w').write(json.dumps(model, indent=2))
    open(os.path.join(app_dir, 'BUILD.bazel'), 'w').write('exports_files(["android_model.json"])\n')

open(os.path.join(ws, 'BUILD.bazel'), 'w').write('')
open(os.path.join(ws, 'MODULE.bazel'), 'w').write(f'''module(name = "twopin")
bazel_dep(name = "ai_rules_flutter", version = "0.0.0", repo_name = "rules_flutter")
bazel_dep(name = "ai_rules_dart", version = "0.0.0", repo_name = "rules_dart")
bazel_dep(name = "rules_kotlin", version = "2.4.20")
local_path_override(module_name = "ai_rules_flutter", path = "{os.getcwd()}")
local_path_override(module_name = "ai_rules_dart", path = "{os.path.join(os.path.dirname(os.getcwd()), 'rules_dart')}")
android_model = use_extension("@rules_flutter//flutter:android.bzl", "android_model")
android_model.pin(name = "hub1", model = "//app1:android_model.json")
android_model.pin(name = "hub2", model = "//app2:android_model.json")
use_repo(android_model, "hub1", "hub2", "am_file_{jar_sha[:16]}_pay")
''')
print('KEY=' + key)
print('REPO=am_file_' + jar_sha[:16] + '_pay')
PY

REPO="$(python3 -c 'import json; s=json.load(open("'"$TMP"'/meta.json"))["jar_sha"][:16]; print("am_file_" + s + "_pay")')"
cd "$WS"
bazel build --repository_cache= "@$REPO//:jar"
echo "TWOPIN_OK"
