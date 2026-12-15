"""Which repositories a command fetched again: marker files before and after, grouped by kind. Usage: kinds.py NAME SECONDS BEFORE AFTER"""
import collections, json, re, sys
def kind(r):
    for k, p in (("host SDK", r"flutter_(linux|darwin|windows)-(x64|arm64)$"), ("host side repos", r"flutter_(patched_sdk_product|material_fonts|font_subset_|host_tools_release_)"),
                 ("Flutter SDK packages", r"deps__(flutter|flutter_test|flutter_driver|flutter_localizations|flutter_web_plugins|integration_test|sky_engine|flutter_goldens|fuchsia_remote_debug_protocol)$|flutter_sdk_source"),
                 ("pub packages", r"flutter\+deps__|pub_scc"), ("maven", r"android_model\+"), ("pub hub", r"flutter\+deps$|flutter_pub_hubs"),
                 ("Dart SDK", r"dart_(linux|macos|windows)-"), ("rules_dart tools", r"ai_rules_dart\+")):
        if re.search(p, r): return k
    return "other: " + re.sub(r"^.*\+", "", r)
name, secs, a, b = sys.argv[1:5]
before, after = json.load(open(a)), json.load(open(b))
ch = [k for k, v in after.items() if before.get(k, [0])[0] != v[0]]
c = collections.Counter(kind(k) for k in ch)
print(f"| {name} | {secs} | {len(ch)} | " + ", ".join(f"{k} {n}" for k, n in c.most_common()) + " |")
