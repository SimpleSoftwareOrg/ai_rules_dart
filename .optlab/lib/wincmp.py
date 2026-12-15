"""Windows bundle parity (runs on the Windows runner; needs pefile).

  wincmp.py tree NAME_A=DIR NAME_B=DIR        files of both bundles: only-in, same bytes, differing (size, sha256)
  wincmp.py pe NAME_A=FILE NAME_B=FILE [..]   PE properties side by side (one column per file)
  wincmp.py run NAME=EXE [...] --rounds N --out DIR
      starts each exe in its folder (alternating, N rounds), waits for its visible top-level window, then 8 s more:
      time to the window, alive, window class/title/size, icons, DPI awareness of the process, working set; the app
      may write a JSON report to %PARITY_OUT% (printed)
"""
import ctypes, hashlib, json, os, re, subprocess, sys, time


def files(d):
    out = {}
    for root, _, fs in os.walk(d):
        for f in fs:
            p = os.path.join(root, f)
            rel = os.path.relpath(p, d).replace("\\", "/")
            h = hashlib.sha256(open(p, "rb").read()).hexdigest()[:16]
            out[rel] = (os.path.getsize(p), h)
    return out


def tree(args):
    (na, da), (nb, db) = [a.split("=", 1) for a in args]
    fa, fb = files(da), files(db)
    same = [k for k in fa if k in fb and fa[k][1] == fb[k][1]]
    print(f"## tree {na} ({len(fa)} files, {sum(v[0] for v in fa.values())} B) vs {nb} ({len(fb)} files, {sum(v[0] for v in fb.values())} B)")
    print(f"same bytes: {len(same)}")
    for k in sorted(set(fa) | set(fb)):
        if k in fa and k in fb:
            if fa[k][1] != fb[k][1]:
                print(f"| differs | {k} | {fa[k][0]} | {fb[k][0]} |")
        elif k in fa:
            print(f"| only {na} | {k} | {fa[k][0]} | - |")
        else:
            print(f"| only {nb} | {k} | - | {fb[k][0]} |")


DLLCH = {0x20: "HIGH_ENTROPY_VA", 0x40: "DYNAMIC_BASE(ASLR)", 0x80: "FORCE_INTEGRITY", 0x100: "NX_COMPAT(DEP)", 0x200: "NO_ISOLATION",
         0x400: "NO_SEH", 0x800: "NO_BIND", 0x1000: "APPCONTAINER", 0x4000: "GUARD_CF", 0x8000: "TERMINAL_SERVER_AWARE"}
DBG = {1: "COFF", 2: "CODEVIEW", 4: "MISC", 9: "BORLAND", 12: "VC_FEATURE", 13: "POGO", 14: "ILTCG", 16: "REPRO", 20: "EX_DLLCHARACTERISTICS"}
PATHS = re.compile(rb"(?:[A-Za-z]:[\\/]|/)[^\x00\n\"<>|]{0,200}?(?:bazel-out|execroot|_bazel|[\\/]a[\\/]_temp|[\\/]_temp[\\/]|[\\/]s[\\/]p|runneradmin)[^\x00\n\"<>|]{0,120}")


def pe_props(path):
    import pefile
    pe = pefile.PE(path)
    oh, fh = pe.OPTIONAL_HEADER, pe.FILE_HEADER
    r = {}
    r["file size"] = os.path.getsize(path)
    r["machine"] = hex(fh.Machine)
    r["timestamp"] = fh.TimeDateStamp
    r["linker"] = f"{oh.MajorLinkerVersion}.{oh.MinorLinkerVersion}"
    r["subsystem"] = f"{oh.Subsystem} ({pefile.SUBSYSTEM_TYPE.get(oh.Subsystem)}) {oh.MajorSubsystemVersion}.{oh.MinorSubsystemVersion}"
    r["OS version"] = f"{oh.MajorOperatingSystemVersion}.{oh.MinorOperatingSystemVersion}"
    r["DllCharacteristics"] = " ".join(v for k, v in DLLCH.items() if oh.DllCharacteristics & k) or "-"
    r["image base"] = hex(oh.ImageBase)
    r["stack reserve/commit"] = f"{oh.SizeOfStackReserve}/{oh.SizeOfStackCommit}"
    r["checksum"] = hex(oh.CheckSum)
    r["sections"] = " ".join("%s:%d" % (s.Name.rstrip(b"\0").decode(errors="replace"), s.SizeOfRawData) for s in pe.sections)
    imps = []
    for e in getattr(pe, "DIRECTORY_ENTRY_IMPORT", []):
        imps.append(f"{e.dll.decode()}({len(e.imports)})")
    r["imports"] = " ".join(sorted(imps, key=str.lower)) or "-"
    r["delay imports"] = " ".join(e.dll.decode() for e in getattr(pe, "DIRECTORY_ENTRY_DELAY_IMPORT", [])) or "-"
    r["exports"] = len(pe.DIRECTORY_ENTRY_EXPORT.symbols) if hasattr(pe, "DIRECTORY_ENTRY_EXPORT") else 0
    dbg = []
    for d in getattr(pe, "DIRECTORY_ENTRY_DEBUG", []):
        t = DBG.get(d.struct.Type, d.struct.Type)
        if d.struct.Type == 2 and d.entry is not None and hasattr(d.entry, "PdbFileName"):
            t += "=" + d.entry.PdbFileName.rstrip(b"\0").decode(errors="replace")
        dbg.append(str(t))
    r["debug dir"] = " ".join(dbg) or "-"
    lc = getattr(pe, "DIRECTORY_ENTRY_LOAD_CONFIG", None)
    r["load config"] = f"GuardFlags={hex(lc.struct.GuardFlags)} cookie={'yes' if lc.struct.SecurityCookie else 'no'}" if lc and hasattr(lc.struct, "GuardFlags") else ("yes" if lc else "-")
    r["TLS"] = "yes" if hasattr(pe, "DIRECTORY_ENTRY_TLS") else "-"
    r["signature"] = "yes" if oh.DATA_DIRECTORY[4].Size else "-"
    res = []
    manifest = "-"
    if hasattr(pe, "DIRECTORY_ENTRY_RESOURCE"):
        for t in pe.DIRECTORY_ENTRY_RESOURCE.entries:
            name = pefile.RESOURCE_TYPE.get(t.id, str(t.name or t.id))
            n = sum(len(e.directory.entries) if hasattr(e, "directory") else 1 for e in t.directory.entries)
            res.append(f"{name}({n})")
            if t.id == 24:
                e = t.directory.entries[0].directory.entries[0]
                manifest = pe.get_data(e.data.struct.OffsetToData, e.data.struct.Size).decode("utf-8", "replace")
                manifest = re.sub(r"\s+", " ", manifest)
    r["resources"] = " ".join(res) or "-"
    ver = {}
    for fi in getattr(pe, "FileInfo", []) or []:
        for e in fi:
            if getattr(e, "Key", b"") == b"StringFileInfo":
                for st in e.StringTable:
                    for k, v in st.entries.items():
                        ver[k.decode()] = v.decode()
    if hasattr(pe, "VS_FIXEDFILEINFO"):
        f = pe.VS_FIXEDFILEINFO[0]
        ver["(fixed FileVersion)"] = f"{f.FileVersionMS >> 16}.{f.FileVersionMS & 0xffff}.{f.FileVersionLS >> 16}.{f.FileVersionLS & 0xffff}"
    r["version info"] = json.dumps(ver, sort_keys=True) if ver else "-"
    r["manifest"] = manifest
    data = open(path, "rb").read()
    hits = sorted(set(m.group(0).decode(errors="replace") for m in PATHS.finditer(data)))
    u16 = data.decode("utf-16-le", "ignore").encode("ascii", "ignore")
    hits16 = sorted(set(m.group(0).decode(errors="replace") for m in PATHS.finditer(u16)))
    r["build paths in file"] = f"{len(hits)}+{len(hits16)} (utf16): " + " ; ".join((hits + hits16)[:6]) if hits or hits16 else "0"
    return r


def pe(args):
    cols = [a.split("=", 1) for a in args]
    props = []
    for n, p in cols:
        try:
            props.append(pe_props(p))
        except Exception as e:  # noqa
            props.append({"error": repr(e)})
    keys = []
    for pr in props:
        for k in pr:
            if k not in keys:
                keys.append(k)
    print("| property | " + " | ".join(n for n, _ in cols) + " |")
    print("|---|" + "---|" * len(cols))
    for k in keys:
        vals = [str(pr.get(k, "")) for pr in props]
        mark = "" if len(set(vals)) == 1 else " **"
        print(f"| {k}{mark} | " + " | ".join(v.replace("|", "/") for v in vals) + " |")


def run(args):
    rounds, out = 3, "."
    exes = []
    i = 0
    while i < len(args):
        if args[i] == "--rounds":
            rounds = int(args[i + 1]); i += 2
        elif args[i] == "--out":
            out = args[i + 1]; i += 2
        else:
            exes.append(args[i].split("=", 1)); i += 1
    from ctypes import wintypes as W
    u32, k32 = ctypes.windll.user32, ctypes.windll.kernel32
    try:
        u32.SetProcessDpiAwarenessContext(ctypes.c_void_p(-4))  # this probe itself per-monitor v2, so it reads true sizes
    except Exception:
        pass
    shcore = ctypes.windll.shcore
    psapi = ctypes.windll.psapi

    class PMC(ctypes.Structure):
        _fields_ = [("cb", W.DWORD), ("PageFaultCount", W.DWORD), ("PeakWorkingSetSize", ctypes.c_size_t), ("WorkingSetSize", ctypes.c_size_t),
                    ("a", ctypes.c_size_t), ("b", ctypes.c_size_t), ("c", ctypes.c_size_t), ("d", ctypes.c_size_t), ("PagefileUsage", ctypes.c_size_t), ("PeakPagefileUsage", ctypes.c_size_t)]

    def windows_of(pid):
        found = []
        CB = ctypes.WINFUNCTYPE(W.BOOL, W.HWND, W.LPARAM)

        def cb(h, _):
            p = W.DWORD()
            u32.GetWindowThreadProcessId(h, ctypes.byref(p))
            if p.value == pid and u32.IsWindowVisible(h):
                found.append(h)
            return True
        u32.EnumWindows(CB(cb), 0)
        return found

    rows = []
    for r in range(rounds):
        order = exes if r % 2 == 0 else list(reversed(exes))
        for name, exe in order:
            rep = os.path.join(out, f"report-{name}-{r}.json")
            if os.path.exists(rep):
                os.remove(rep)
            env = dict(os.environ, PARITY_OUT=os.path.abspath(rep))
            log = open(os.path.join(out, f"run-{name}-{r}.log"), "w")
            t0 = time.perf_counter()
            p = subprocess.Popen([os.path.abspath(exe)], cwd=os.path.dirname(os.path.abspath(exe)), stdout=log, stderr=subprocess.STDOUT, env=env)
            t_win, hw = None, None
            while time.perf_counter() - t0 < 30 and p.poll() is None:
                ws = windows_of(p.pid)
                if ws:
                    t_win, hw = time.perf_counter() - t0, ws[0]
                    break
                time.sleep(0.02)
            time.sleep(8)
            row = {"app": name, "round": r, "window_s": round(t_win, 3) if t_win else None, "alive_after": p.poll() is None, "exit": p.poll()}
            if hw:
                buf = ctypes.create_unicode_buffer(256)
                u32.GetClassNameW(hw, buf, 256); row["class"] = buf.value
                u32.GetWindowTextW(hw, buf, 256); row["title"] = buf.value
                rc = W.RECT(); u32.GetWindowRect(hw, ctypes.byref(rc)); row["rect"] = f"{rc.right - rc.left}x{rc.bottom - rc.top}"
                try:
                    row["window_dpi"] = u32.GetDpiForWindow(hw)
                    ctx = u32.GetWindowDpiAwarenessContext(hw)
                    row["window_awareness"] = u32.GetAwarenessFromDpiAwarenessContext(ctx)
                except Exception as e:
                    row["window_dpi"] = repr(e)
                u32.SendMessageW.restype = ctypes.c_void_p
                u32.GetClassLongPtrW.restype = ctypes.c_void_p
                row["icon_big"] = bool(u32.SendMessageW(hw, 0x7F, 1, 0)) or bool(u32.GetClassLongPtrW(hw, -14))
                row["icon_small"] = bool(u32.SendMessageW(hw, 0x7F, 0, 0)) or bool(u32.GetClassLongPtrW(hw, -34))
            h = k32.OpenProcess(0x1000 | 0x0400 | 0x0010, False, p.pid)
            if h:
                aw = ctypes.c_int(-1)
                shcore.GetProcessDpiAwareness(h, ctypes.byref(aw)); row["process_dpi_awareness"] = aw.value  # 0 unaware, 1 system, 2 per-monitor
                pmc = PMC(); pmc.cb = ctypes.sizeof(PMC)
                if psapi.GetProcessMemoryInfo(h, ctypes.byref(pmc), pmc.cb):
                    row["ws_MB"] = round(pmc.WorkingSetSize / 1048576, 1); row["private_MB"] = round(pmc.PagefileUsage / 1048576, 1)
                k32.CloseHandle(h)
            p.kill(); p.wait(); log.close()
            if os.path.exists(rep):
                row["report"] = json.load(open(rep))
            rows.append(row)
            print(json.dumps(row), flush=True)
    for name, _ in exes:
        ts = sorted(x["window_s"] for x in rows if x["app"] == name and x["window_s"])
        print(f"{name}: window after {ts} s, median {ts[len(ts) // 2] if ts else None}")


if __name__ == "__main__":
    {"tree": tree, "pe": pe, "run": run}[sys.argv[1]](sys.argv[2:])
