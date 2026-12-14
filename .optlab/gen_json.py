"""gen_json.py RESOLVED N > BUILD.bazel: calls the three readers N times on realistic input and puts their results into a genrule."""
import hashlib, json, sys
text = open(sys.argv[1]).read(); n = int(sys.argv[2])
pins = json.loads(text)["pins"]
sums = json.dumps({p["identity"]: hashlib.sha256(p["identity"].encode()).hexdigest() for p in pins}, indent=2, sort_keys=True) + "\n"
deps = json.dumps({"version": 1, "swift_package_product_deps": {"%s:%s" % (p["identity"], p["identity"].title()): "@@rules_flutter++flutter+swiftpm__%s//:%s" % (p["identity"], p["identity"]) for p in pins}}, indent=2) + "\n"
bad = ["", " ", "{not json", '{"pins": [}, "version": 3}', '{"pins": []}, trailing', '{"a": 1,}', "[1,]", '{"a" 1}', '{"a": tru}', '{"a": "x', '{"a": "\\x"}', '{"a": "\\u12"}', '{"a": -}', '{"a": 1.}', '{"a": 1e}', "{", "}", "]", '{"a": 01}', '{"a": +1}', "{'a': 1}", '{"a": "b" "c"}', '{"a": 1 "b": 2}', "// c\n{}", text[:-3], text[:700]]
print('load("//flutter/private:swiftpm_resolved.bzl", "read_ios_native_deps", "read_swiftpm_checksums", "read_swiftpm_pins")')
print("R = " + json.dumps(text)); print("S = " + json.dumps(sums)); print("D = " + json.dumps(deps)); print("BAD = " + json.dumps(bad))
print("OK = [(read_swiftpm_pins(R, \"//ios:Package.resolved\"), read_swiftpm_checksums(S, \"//:s.json\"), read_ios_native_deps(D, \"//:d.json\", \"deps\")) for _ in range(%d)][%s]" % (n, "-1" if n else "0:0"))
print('NO = [(read_swiftpm_pins(b, "//ios:Package.resolved").ok, read_swiftpm_checksums(b, "//:s.json").ok, read_ios_native_deps(b, "//:d.json", "deps").ok) for b in BAD]')
print('MSG = read_swiftpm_pins("{not json", "//ios:Package.resolved").error')
print('genrule(name = "ok", outs = ["ok.txt"], cmd = "true", tags = [str(OK)])')
print('genrule(name = "bad", outs = ["bad.txt"], cmd = "true", tags = [str(NO)])')
print('genrule(name = "msg", outs = ["msg.txt"], cmd = "true", tags = [MSG])')
