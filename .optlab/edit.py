"""edit.py ROOT KIND: one edit of e2e/hello_world, a new value each time."""
import pathlib, random, sys
w = pathlib.Path(sys.argv[1]); k = sys.argv[2]; n = random.randrange(10**9)
def sub(p, a, b):
    p = w / p; o = pathlib.Path(str(p) + ".orig~"); o.exists() or o.write_text(p.read_text()); t = o.read_text(); assert t.count(a) >= 1, (p, a); p.write_text(t.replace(a, b, 1))
def app(p, t):
    p = w / p; o = pathlib.Path(str(p) + ".orig~"); o.exists() or o.write_text(p.read_text()); p.write_text(o.read_text() + t)
if k == "dart": sub("lib/common_widgets.dart", "      text,\n", "      '$text %d',\n" % n)
elif k == "asset": app("assets/stage_clean.txt", "%d\n" % n)
elif k == "swift_ios": app("ios/Runner/AppDelegate.swift", "\nfunc optlab%d() -> Int { return %d }\n" % (n, n))
elif k == "swift_ios_class": app("ios/Runner/AppDelegate.swift", "\n@objc(OptlabMarker%d) final class OptlabMarker%d: NSObject { @objc static let value = \"%d\" }\n" % (n, n, n))
elif k == "swift_ios_comment": app("ios/Runner/AppDelegate.swift", "\n// %d\n" % n)
elif k == "swift_macos": app("macos/Runner/AppDelegate.swift", "\nfunc optlab%d() -> Int { return %d }\n" % (n, n))
elif k == "plist_ios": sub("ios/Runner/Info.plist", "<string>Hello World</string>", "<string>Hello %d</string>" % n)
elif k == "plist_macos": sub("macos/Runner/Info.plist", "</dict>\n</plist>", "<key>Optlab</key><string>%d</string></dict>\n</plist>" % n)
elif k == "none": pass
else: sys.exit("unknown edit " + k)
