"""Mach-O files for the macOS exe lab: extract EXE SNAPSHOT | show EXE | rest A B (A and B equal outside the snapshot, __LINKEDIT and the moved offsets)."""
import struct, sys

NAMES = {0x19: "SEGMENT_64", 0x2: "SYMTAB", 0xb: "DYSYMTAB", 0x1d: "CODE_SIGNATURE", 0x26: "FUNCTION_STARTS", 0x29: "DATA_IN_CODE",
         0x31: "NOTE", 0x80000028: "MAIN", 0x80000033: "DYLD_EXPORTS_TRIE", 0x80000034: "DYLD_CHAINED_FIXUPS", 0xc: "LOAD_DYLIB",
         0xe: "LOAD_DYLINKER", 0x1b: "UUID", 0x32: "BUILD_VERSION", 0x2a: "SOURCE_VERSION", 0x22: "DYLD_INFO", 0x80000022: "DYLD_INFO_ONLY"}

def cmds(b):
    magic, _, _, _, n, size = struct.unpack_from("<IiiIII", b, 0); assert magic == 0xfeedfacf, "not a 64-bit Mach-O"
    at, out = 32, []
    for _ in range(n):
        c, s = struct.unpack_from("<II", b, at); out.append((at, c, s)); at += s
    return out, 32 + size

def name16(b, at): return b[at:at + 16].rstrip(b"\0").decode("latin1")

def note(b):
    for at, c, s in cmds(b)[0]:
        if c & 0x7fffffff == 0x31 and name16(b, at + 8) == "__dart_app_snap": return struct.unpack_from("<QQ", b, at + 24)
    raise SystemExit("no __dart_app_snap note")

def show(path):
    b = open(path, "rb").read(); cs, hs = cmds(b); print(f"{path}: {len(b)} B, headers {hs} B, {len(cs)} commands")
    for at, c, s in cs:
        n = NAMES.get(c, hex(c)); x = ""
        if c == 0x19:
            vm, vms, fo, fs = struct.unpack_from("<QQQQ", b, at + 24); x = f"{name16(b, at + 8)} vm {vm:#x}+{vms:#x} file {fo}+{fs}"
        elif c & 0x7fffffff == 0x31: x = f"{name16(b, at + 8)} file %d+%d" % struct.unpack_from("<QQ", b, at + 24)
        elif c in (0x1d, 0x26, 0x29, 0x80000033, 0x80000034): x = "data %d+%d" % struct.unpack_from("<II", b, at + 8)
        elif c == 0x2: x = "symoff %d nsyms %d stroff %d strsize %d" % struct.unpack_from("<IIII", b, at + 8)
        print(f"  {n:22} {s:5} {x}")

cmd = sys.argv[1]
if cmd == "extract":
    b = open(sys.argv[2], "rb").read(); off, size = note(b); d = b[off:off + size]
    assert d[:4] == b"\xcf\xfa\xed\xfe", "the snapshot is not a Mach-O dylib"; open(sys.argv[3], "wb").write(d)
    print(f"snapshot note: {size} B at {off}, file {len(b)} B")
elif cmd == "show":
    show(sys.argv[2])
elif cmd == "rest":
    a = open(sys.argv[2], "rb").read(); b = open(sys.argv[3], "rb").read()
    (oa, sa), (ob, sb) = note(a), note(b); assert oa == ob, f"snapshot offsets {oa} {ob}"
    # the runtime's text and data up to the snapshot are copied as they are; the headers differ only in the moved offsets
    ca, ha = cmds(a); cb, hb = cmds(b); assert ha == hb and [(x[1], x[2]) for x in ca] == [(x[1], x[2]) for x in cb], "different load commands"
    if a[hb:oa] != b[hb:ob]: raise SystemExit("the runtime's sections differ")
    print(f"same load commands ({len(ca)}), runtime sections identical ({oa - hb} B); snapshot A {sa} B, B {sb} B; files {len(a)} / {len(b)} B")
