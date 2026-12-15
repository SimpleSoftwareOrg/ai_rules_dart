"""det.py AQUERY_JSON EXECROOT OUTDIR LABEL...: saves the DartCompile argv of each label as OUTDIR/<name>.json with -o pointed
into OUTDIR (runc.py runs it)."""
import json, os, sys
aq, execroot, out = sys.argv[1:4]
d = json.load(open(aq)); targets = {t["id"]: t["label"] for t in d.get("targets", [])}
for a in d.get("actions", []):
    if a["mnemonic"] != "DartCompile": continue
    lab = targets.get(a["targetId"], "?"); name = lab.split(":")[-1]
    argv = list(a["arguments"]); i = argv.index("-o"); argv[i + 1] = os.path.join(out, name + ".OUT")
    env = {e["key"]: e["value"] for e in a.get("environmentVariables", [])}
    json.dump({"argv": argv, "cwd": execroot, "env": env}, open(os.path.join(out, name + ".json"), "w"))
    print(name, " ".join(argv)[:800])
