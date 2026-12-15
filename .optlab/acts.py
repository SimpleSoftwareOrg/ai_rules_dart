"""acts.py PROFILE.json.gz MNEMONIC...: prints `name=seconds` of the named actions (by progress message prefix)."""
import gzip, json, sys
e = json.load(gzip.open(sys.argv[1]))["traceEvents"]
want = {"FlutterAotMacho": "AOT compiling", "FlutterKernelCompile": "Compiling Flutter kernel", "FlutterAssets": "Bundling the assets"}
out = []
for m in sys.argv[2:]:
    d = [x["dur"] / 1e6 for x in e if x.get("ph") == "X" and x.get("cat") == "action processing" and x.get("name", "").startswith(want[m])]
    out.append("%s=%.2f" % (m, d[0] if d else -1))
print(" ".join(out))
