"""p20.py: the iOS app with ~20 real plugins, made from e2e/ios_spm_model (swiftpm_model mode).

p20.py setup WS HEAD     MODULE paths absolute, model attribute and use_repo of the old model dropped; pubspec with the
                         plugins; two local `path:` plugins (Swift, Objective-C); main.dart importing every plugin; BUILD deps
p20.py model WS          after `swiftpm_pin`: the hub gets `swiftpm_model` and the LIBRARY_NAME/LIBRARY_VERSION defines that
                         a FlutterFire plugin's own target declares (the hub does not read them, see the e2e README)
p20.py edit WS KIND N    dart | swift | swift_sig | objc: one edit, a new value each time
p20.py add WS NAME       one more plugin: pubspec and BUILD deps (pub get and pin are the caller's)
"""
import json, os, re, sys

PLUGINS = [  # (pub name, constraint, Dart import)
    ("path_provider", "^2.1.6", "path_provider/path_provider.dart"),
    ("shared_preferences", "^2.5.6", "shared_preferences/shared_preferences.dart"),
    ("webview_flutter", "^4.14.1", "webview_flutter/webview_flutter.dart"),
    ("url_launcher", "^6.3.3", "url_launcher/url_launcher.dart"),
    ("camera", "^0.12.2", "camera/camera.dart"),
    ("flutter_local_notifications", "22.3.3", "flutter_local_notifications/flutter_local_notifications.dart"),
    ("google_maps_flutter", "^2.19.0", "google_maps_flutter/google_maps_flutter.dart"),
    ("firebase_core", "^5.2.0", "firebase_core/firebase_core.dart"),
    ("firebase_messaging", "^17.1.0", "firebase_messaging/firebase_messaging.dart"),
    ("firebase_analytics", "^13.2.0", "firebase_analytics/firebase_analytics.dart"),
    ("image_picker", "^1.2.4", "image_picker/image_picker.dart"),
    ("video_player", "^2.14.1", "video_player/video_player.dart"),
    ("connectivity_plus", "^7.3.2", "connectivity_plus/connectivity_plus.dart"),
    ("device_info_plus", "^13.3.0", "device_info_plus/device_info_plus.dart"),
    ("package_info_plus", "^10.2.2", "package_info_plus/package_info_plus.dart"),
    ("sqflite", "^2.4.7", "sqflite/sqflite.dart"),
    ("geolocator", "^14.0.1", "geolocator/geolocator.dart"),
    ("share_plus", "^13.3.1", "share_plus/share_plus.dart"),
    ("permission_handler", "^13.0.2", "permission_handler/permission_handler.dart"),
    ("google_sign_in", "^7.2.0", "google_sign_in/google_sign_in.dart"),
]
DROP = [p for p in os.environ.get("P20_DROP", "").split(",") if p]
ONLY = [p for p in os.environ.get("P20_ONLY", "").split(",") if p]  # e.g. the eight plugins of e2e/ios_pods
LOCAL = [] if os.environ.get("P20_NOLOCAL") else ["lab_swift", "lab_objc"]

SWIFT_PUBSPEC = """name: {n}
description: A local plugin of the optlab app.
version: 0.0.1
publish_to: none
environment:
  sdk: ^3.13.5
  flutter: ">=3.3.0"
dependencies:
  flutter:
    sdk: flutter
flutter:
  plugin:
    platforms:
      ios:
        pluginClass: {cls}
"""
PKG = """// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "{n}",
    platforms: [.iOS("13.0")],
    products: [.library(name: "{dash}", targets: ["{n}"])],
    dependencies: [.package(name: "FlutterFramework", path: "../FlutterFramework")],
    targets: [
        .target(
            name: "{n}",
            dependencies: [.product(name: "FlutterFramework", package: "FlutterFramework")]
        )
    ]
)
"""
SWIFT_MAIN = """import Flutter
import UIKit

public class LabSwiftPlugin: NSObject, FlutterPlugin {
    public static func register(with registrar: FlutterPluginRegistrar) {
        let channel = FlutterMethodChannel(name: "lab_swift", binaryMessenger: registrar.messenger())
        registrar.addMethodCallDelegate(LabSwiftPlugin(), channel: channel)
    }

    public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "getPlatformVersion":
            result("iOS " + UIDevice.current.systemVersion + LabHelpers.suffix())
        default:
            result(FlutterMethodNotImplemented)
        }
    }
}
"""
SWIFT_HELP = """import Foundation

public enum LabHelpers {
    public static func suffix() -> String { return " lab" }
    public static func answer() -> Int { return 42 }
}
"""
OBJC_H = """#import <Flutter/Flutter.h>

@interface LabObjcPlugin : NSObject <FlutterPlugin>
@end
"""
OBJC_M = """#import "./include/lab_objc/LabObjcPlugin.h"

@implementation LabObjcPlugin
+ (void)registerWithRegistrar:(NSObject<FlutterPluginRegistrar> *)registrar {
  FlutterMethodChannel *channel = [FlutterMethodChannel methodChannelWithName:@"lab_objc" binaryMessenger:[registrar messenger]];
  [registrar addMethodCallDelegate:[[LabObjcPlugin alloc] init] channel:channel];
}

- (void)handleMethodCall:(FlutterMethodCall *)call result:(FlutterResult)result {
  if ([@"getPlatformVersion" isEqualToString:call.method]) {
    result([@"iOS " stringByAppendingString:[[UIDevice currentDevice] systemVersion]]);
  } else {
    result(FlutterMethodNotImplemented);
  }
}
@end
"""
DART_LOCAL = """import 'package:flutter/services.dart';

class {cls} {{
  static const MethodChannel _channel = MethodChannel('{n}');
  static Future<String?> platformVersion() => _channel.invokeMethod<String>('getPlatformVersion');
}}
"""


def w(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "w").write(text)


def sub(path, a, b, count=1):
    t = open(path).read()
    assert a in t, (path, a)
    open(path, "w").write(t.replace(a, b, count))


def plugins():
    return [p for p in PLUGINS if p[0] not in DROP and (not ONLY or p[0] in ONLY)]


def setup(ws, head):
    m = os.path.join(ws, "MODULE.bazel")
    t = open(m).read()
    t = t.replace('path = "../../../rules_dart"', 'path = "%s/rules_dart"' % head).replace('path = "../.."', 'path = "%s/rules_flutter"' % head)
    t = re.sub(r"    # The `cSettings` defines.*?\n    \},\n", "", t, flags=re.S)
    t = re.sub(r"    # The hub reads the model.*?\n    swiftpm_model = \"//:swiftpm_model.json\",\n", "", t, flags=re.S)
    t = re.sub(r'    "(deps__|swift_)[^"]*",\n', "", t)
    assert "swiftpm_model =" not in t and "ios_plugin_defines" not in t and "swift_firebase" not in t, t
    open(m, "w").write(t)
    os.remove(os.path.join(ws, "swiftpm_model.json"))
    # pubspec
    p = os.path.join(ws, "pubspec.yaml")
    t = open(p).read()
    deps = "".join("  %s: %s\n" % (n, v) for n, v, _ in plugins()) + "".join("  %s:\n    path: packages/%s\n" % (n, n) for n in LOCAL)
    t = re.sub(r"  firebase_core: [^\n]*\n  firebase_messaging: [^\n]*\n", deps, t)
    assert "path_provider" in t or ONLY, t
    open(p, "w").write(t)
    b = os.path.join(ws, "BUILD.bazel")
    lines = "".join('        "@deps//:%s",\n' % n for n in sorted([n for n, _, _ in plugins()] + LOCAL + ["flutter"]))
    sub(b, '        "@deps//:firebase_core",\n        "@deps//:firebase_messaging",\n        "@deps//:flutter",\n', lines)
    if not LOCAL:
        return
    # local plugins
    base = os.path.join(ws, "packages")
    w(f"{base}/lab_swift/pubspec.yaml", SWIFT_PUBSPEC.format(n="lab_swift", cls="LabSwiftPlugin"))
    w(f"{base}/lab_swift/lib/lab_swift.dart", DART_LOCAL.format(n="lab_swift", cls="LabSwift"))
    w(f"{base}/lab_swift/ios/lab_swift/Package.swift", PKG.format(n="lab_swift", dash="lab-swift"))
    w(f"{base}/lab_swift/ios/lab_swift/Sources/lab_swift/LabSwiftPlugin.swift", SWIFT_MAIN)
    w(f"{base}/lab_swift/ios/lab_swift/Sources/lab_swift/LabHelpers.swift", SWIFT_HELP)
    w(f"{base}/lab_objc/pubspec.yaml", SWIFT_PUBSPEC.format(n="lab_objc", cls="LabObjcPlugin"))
    w(f"{base}/lab_objc/lib/lab_objc.dart", DART_LOCAL.format(n="lab_objc", cls="LabObjc"))
    w(f"{base}/lab_objc/ios/lab_objc/Package.swift", PKG.format(n="lab_objc", dash="lab-objc"))
    w(f"{base}/lab_objc/ios/lab_objc/Sources/lab_objc/include/lab_objc/LabObjcPlugin.h", OBJC_H)
    w(f"{base}/lab_objc/ios/lab_objc/Sources/lab_objc/LabObjcPlugin.m", OBJC_M)
    # main.dart: every plugin imported, the local ones called
    imps = "".join("// ignore: unused_import\nimport 'package:%s';\n" % imp for _, _, imp in plugins())
    main = os.path.join(ws, "lib/main.dart")
    w(main, imps + """import 'package:flutter/widgets.dart';
import 'package:lab_objc/lab_objc.dart';
import 'package:lab_swift/lab_swift.dart';

// ignore: unused_element
Future<void> _unused() async {
  await LabSwift.platformVersion();
  await LabObjc.platformVersion();
}

void main() {
  runApp(
    const Directionality(
      textDirection: TextDirection.ltr,
      child: Text('ios_p20 0'),
    ),
  );
}
""")


def model(ws):
    deps = json.load(open(os.path.join(ws, ".flutter-plugins-dependencies")))
    defines = {}
    for pl in deps["plugins"]["ios"]:
        d = pl["path"]
        for pk in ("ios/%s/Package.swift" % pl["name"], "darwin/%s/Package.swift" % pl["name"]):
            f = os.path.join(d, pk)
            if not os.path.exists(f): continue
            s = open(f).read()
            nm = re.search(r'\.define\(\s*"LIBRARY_NAME",\s*to:\s*"\\"([^"\\]+)\\""', s)
            if nm and "LIBRARY_VERSION" in s:
                ver = re.search(r"/([^/]+)-([0-9][^/]*)$", d.rstrip("/"))
                defines[pl["name"]] = ['LIBRARY_VERSION=\\"%s\\"' % ver.group(2), 'LIBRARY_NAME=\\"%s\\"' % nm.group(1)]
    print("defines:", json.dumps(defines))
    m = os.path.join(ws, "MODULE.bazel")
    ent = "".join('        "%s": [%s],\n' % (k, ", ".join('"%s"' % x for x in v)) for k, v in sorted(defines.items()))
    add = '    swiftpm_model = "//:swiftpm_model.json",\n' + ('    ios_plugin_defines = {\n%s    },\n' % ent if ent else "")
    sub(m, '    lock = "//:pubspec.lock",\n', '    lock = "//:pubspec.lock",\n' + add)


def unmodel(ws):
    """Takes the model attribute and the defines out of MODULE.bazel (a pin after a pubspec change needs that)."""
    m = os.path.join(ws, "MODULE.bazel"); t = open(m).read()
    t2 = re.sub(r'    swiftpm_model = "//:swiftpm_model.json",\n(    ios_plugin_defines = \{\n.*?\n    \},\n)?', "", t, count=1, flags=re.S)
    assert t2 != t; open(m, "w").write(t2)


def edit(ws, kind, n):
    if kind == "dart":
        f = os.path.join(ws, "lib/main.dart"); t = open(f).read()
        t2 = re.sub(r"'ios_p20 [0-9]+'", "'ios_p20 %s'" % n, t); assert t2 != t; open(f, "w").write(t2)
    elif kind == "swift":  # a body of the local Swift plugin
        f = os.path.join(ws, "packages/lab_swift/ios/lab_swift/Sources/lab_swift/LabHelpers.swift"); t = open(f).read()
        t2 = re.sub(r'return " lab[0-9]*"', 'return " lab%s"' % n, t); assert t2 != t; open(f, "w").write(t2)
    elif kind == "swift_sig":  # its public interface
        f = os.path.join(ws, "packages/lab_swift/ios/lab_swift/Sources/lab_swift/LabHelpers.swift"); t = open(f).read()
        t2 = re.sub(r"func answer[0-9]*\(\)", "func answer%s()" % n, t); assert t2 != t; open(f, "w").write(t2)
    elif kind == "objc":
        f = os.path.join(ws, "packages/lab_objc/ios/lab_objc/Sources/lab_objc/LabObjcPlugin.m"); t = open(f).read()
        t2 = re.sub(r'@"iOS [0-9]* ?"', '@"iOS %s "' % n, t); assert t2 != t; open(f, "w").write(t2)
    else:
        sys.exit("unknown edit " + kind)


DEVICE = """
# The app for a device in release, as e2e/ios_pods has it: an empty stand-in profile, nothing signed.
write_file(
    name = "placeholder_profile",
    out = "placeholder.mobileprovision",
    content = [],
)

flutter_ios_app(
    name = "app_device",
    application = ":app_flutter",
    bundle_id = "dev.rdf.iosSpmModel",
    features = ["disable_legacy_signing"],
    provisioning_profile = ":placeholder.mobileprovision",
    resources = ["ios/Flutter/AppFrameworkInfo.plist"],
)
"""


def device(ws):
    b = os.path.join(ws, "BUILD.bazel")
    t = open(b).read()
    open(b, "w").write('load("@bazel_skylib//rules:write_file.bzl", "write_file")\n' + t + DEVICE)


def drop(ws, names):
    """Takes app-facing plugins out of BUILD deps and main.dart (they stay in the lock and the model)."""
    b = os.path.join(ws, "BUILD.bazel"); m = os.path.join(ws, "lib/main.dart")
    for n in names:
        sub(b, '        "@deps//:%s",\n' % n, "")
        imp = [i for nn, _, i in PLUGINS if nn == n][0]
        sub(m, "// ignore: unused_import\nimport 'package:%s';\n" % imp, "")


def refused(ws, log):
    """The app-facing plugins whose iOS side a keep-going analysis refused (log of `build --nobuild --keep_going`)."""
    text = "\n".join(l for l in open(log, errors="replace") if "ERROR" in l or "cannot be built" in l)
    impl = set(re.findall(r"deps__([a-z0-9_]+)//", text))
    names = [n for n, _, _ in plugins()]
    out = set()
    for i in impl:
        cands = [n for n in names if i == n or i.startswith(n + "_")]
        if cands: out.add(max(cands, key=len))
    print(",".join(sorted(out)))


def add(ws, name, ver):
    p = os.path.join(ws, "pubspec.yaml")
    sub(p, "  lab_swift:\n", "  %s: %s\n  lab_swift:\n" % (name, ver))
    sub(os.path.join(ws, "BUILD.bazel"), '        "@deps//:flutter",\n', '        "@deps//:flutter",\n        "@deps//:%s",\n' % name)


if __name__ == "__main__":
    c = sys.argv[1]
    if c == "setup": setup(sys.argv[2], sys.argv[3])
    elif c == "model": model(sys.argv[2])
    elif c == "unmodel": unmodel(sys.argv[2])
    elif c == "edit": edit(sys.argv[2], sys.argv[3], sys.argv[4])
    elif c == "add": add(sys.argv[2], sys.argv[3], sys.argv[4])
    elif c == "device": device(sys.argv[2])
    elif c == "drop": drop(sys.argv[2], [n for n in sys.argv[3].split(",") if n])
    elif c == "refused": refused(sys.argv[2], sys.argv[3])
    else: sys.exit(__doc__)
