"""cmds.py AQUERY_JSON EXECROOT STOCK_LOG OUTDIR: writes one JSON per command (argv, cwd, env) to OUTDIR, outputs redirected to OUTDIR:
rules_aot, rules_kernel (as Bazel runs it, through kernel_filter), rules_kernel_direct (the frontend server itself, without
kernel_filter and --print-incremental-dependencies), stock_aot, stock_kernel (from `flutter build -v`), and cross variants."""
import json, os, re, shlex, sys
aq, execroot, log, out = sys.argv[1:]
d = json.load(open(aq)); acts = {a["mnemonic"]: a for a in d.get("actions", [])}
def env_of(a): return {e["key"]: e["value"] for e in a.get("environmentVariables", [])}
def save(name, argv, cwd, env=None):
    json.dump({"argv": argv, "cwd": cwd, "env": env or {}}, open(os.path.join(out, name + ".json"), "w")); print(name + ": " + " ".join(argv)[:3000])
a = acts["FlutterAotMacho"]; argv = [x if not x.startswith("--macho=") else "--macho=" + out + "/rules.App" for x in a["arguments"]]
save("rules_aot", argv, execroot, env_of(a))
rules_dill = os.path.join(execroot, argv[-1])
save("rules_aot_nostrip", [x for x in argv if x != "--strip"], execroot, env_of(a))
k = acts["FlutterKernelCompile"]; kv = list(k["arguments"])
for i, x in enumerate(kv):
    if x == "--output-dill": kv[i + 1] = out + "/rules.dill"
    if x == "--recorded-uses": kv[i + 1] = out + "/rules.recorded_uses.json"
    if x.startswith("--recorded-uses="): kv[i] = "--recorded-uses=" + out + "/rules.recorded_uses.json"
save("rules_kernel", kv, execroot, env_of(k))
# the frontend server's own argv: from the dartaotruntime argument on, without the dependency report
i = next(i for i, x in enumerate(kv) if x.endswith("dartaotruntime"))
direct = [x for x in kv[i:] if x not in ("--print-incremental-dependencies",)]
save("rules_kernel_direct", direct, execroot, env_of(k))
text = open(log, errors="replace").read()
fs = [l for l in text.splitlines() if "frontend_server_aot.dart.snapshot" in l and "--output-dill" in l][-1]
fs = shlex.split(fs[fs.index("/"):])
for i, x in enumerate(fs):
    if x == "--output-dill": stock_dill = fs[i + 1]; fs[i + 1] = out + "/stock.dill"
    if x == "--depfile": fs[i + 1] = out + "/stock.d"
    if x.startswith("--recorded-uses="): fs[i] = "--recorded-uses=" + out + "/stock.recorded_uses.json"
save("stock_kernel", fs, os.path.dirname(stock_dill))
gs = [l for l in text.splitlines() if "gen_snapshot_arm64" in l and "executing:" in l][-1]
gs = shlex.split(gs[gs.index("executing:") + len("executing:"):])
gs = [("--macho=" + out + "/stock.App") if x.startswith("--macho=") else ("--macho-object=" + out + "/stock.o") if x.startswith("--macho-object=") else x for x in gs]
save("stock_aot", gs, out)
save("stock_aot_on_rules_dill", gs[:-1] + [rules_dill], out)
save("rules_aot_on_stock_dill", argv[:-1] + [stock_dill], execroot, env_of(a))
for n, p in (("rules dill", rules_dill), ("stock dill", stock_dill)): print(f"{n}: {p} {os.path.getsize(p)} bytes")
