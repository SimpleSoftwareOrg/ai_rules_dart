"""fwcmd.py AQUERY.json OUT.sh TOOL: writes a shell script that reruns the FlutterMacOSFramework action of the aquery with TOOL
in place of its macho_edit (run it in the execution root)."""
import json, shlex, sys
q = json.load(open(sys.argv[1])); acts = [a for a in q.get("actions", []) if a.get("mnemonic") == "FlutterMacOSFramework"]
assert len(acts) == 1, [a.get("mnemonic") for a in q.get("actions", [])]
args = acts[0]["arguments"]; args = [sys.argv[3]] + args[1:]
z = args[args.index("--output-zip") + 1]
open(sys.argv[2], "w").write("set -e\nrm -f " + shlex.quote(z) + "\n" + " ".join(shlex.quote(a) for a in args) + "\n")
print(" ".join(args)[:600])
