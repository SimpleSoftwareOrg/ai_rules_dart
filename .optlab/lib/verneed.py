import struct, sys
def info(p):
    b=open(p,"rb").read(); c64=b[4]==2; e="<"
    if c64: shoff,=struct.unpack_from(e+"Q",b,0x28); shentsize,shnum,shstrndx=struct.unpack_from(e+"HHH",b,0x3A)
    else: shoff,=struct.unpack_from(e+"I",b,0x20); shentsize,shnum,shstrndx=struct.unpack_from(e+"HHH",b,0x2E)
    secs=[]
    for i in range(shnum):
        o=shoff+i*shentsize
        f=e+("IIQQQQIIQQ" if c64 else "IIIIIIIIII")
        secs.append(struct.unpack_from(f,b,o))
    nm=lambda off,base: b[base+off:b.index(0,base+off)].decode()
    names={nm(s[0],secs[shstrndx][4]):s for s in secs}
    vr=names[".gnu.version_r"]; strtab=secs[vr[6]][4]
    off=vr[4]; vers={}
    while True:
        ver,cnt,fileo,auxo,nexto=struct.unpack_from("<HHIII",b,off); lib=nm(fileo,strtab); a=off+auxo
        for _ in range(cnt):
            h,fl,other,nameo,anext=struct.unpack_from("<IHHII",b,a); vers[other]=(lib,nm(nameo,strtab)); a+=anext
        if not nexto: break
        off+=nexto
    # symbols needing each version
    ds=names[".dynsym"]; dstr=secs[ds[6]][4]; gv=names[".gnu.version"]
    need={}
    n=ds[5]//ds[9]
    for i in range(n):
        o=ds[4]+i*ds[9]
        if c64: nmo,inf,oth,shndx,val,size=struct.unpack_from("<IBBHQQ",b,o)
        else: nmo,val,size,inf,oth,shndx=struct.unpack_from("<IIIBBH",b,o)
        v=struct.unpack_from("<H",b,gv[4]+2*i)[0]&0x7fff
        if shndx==0 and v in vers: need.setdefault(vers[v][1],[]).append(nm(nmo,dstr))
    return need
for p in sys.argv[1:]:
    n=info(p); print(p, {k:(len(v), sorted(v)[:8]) for k,v in sorted(n.items())})
