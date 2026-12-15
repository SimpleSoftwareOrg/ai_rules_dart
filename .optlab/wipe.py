import os, shutil, stat, sys
# wipe.py OUTPUT_PATH: one process: deletes modules, outlines, digests, closures, unused lists of the target configurations
def ro(f, p, e): os.chmod(p, stat.S_IWRITE); f(p)
n = 0
for c in os.listdir(sys.argv[1]):
    b = os.path.join(sys.argv[1], c, "bin")
    if "-exec" in c or not os.path.isdir(b): continue
    for d, ds, fs in os.walk(b):
        for x in list(ds) + fs:
            if x.endswith((".kmod", ".koutline", ".koutline.raw", ".klib", ".closure", ".unused_inputs")):
                p = os.path.join(d, x)
                if os.path.isdir(p) and not os.path.islink(p): shutil.rmtree(p, onerror=ro)
                else: os.chmod(p, stat.S_IWRITE); os.remove(p)
                n += 1
                if x in ds: ds.remove(x)
if not n: sys.exit("wipe.py: nothing deleted")
