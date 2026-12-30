# cmp.py OUR_DIR STOCK... : per pair, what differs: entries (crc), classes in dex, resource names, manifest
import sys,zipfile,struct,subprocess,os,glob
def dexclasses(b):
    ssz,soff,tsz,toff=struct.unpack_from('<IIII',b,0x38); csz,coff=struct.unpack_from('<II',b,0x60)
    def st(i):
        o=struct.unpack_from('<I',b,soff+4*i)[0]
        while b[o]&0x80:o+=1
        o+=1; return b[o:b.index(0,o)].decode('utf-8','replace')
    return {st(struct.unpack_from('<I',b,toff+4*struct.unpack_from('<I',b,coff+32*k)[0])[0]) for k in range(csz)}
def read(p):
    z=zipfile.ZipFile(p); e={}; c=set()
    for i in z.infolist():
        n=i.filename
        if n.endswith('.dex'): c|=dexclasses(z.read(n)); continue
        if n.startswith('META-INF/') and n.rsplit('.')[-1] in('SF','RSA','MF'): continue
        e[n]=(i.compress_type,i.file_size,i.CRC)
    return e,c
def aapt(p,*a):
    t=sorted(glob.glob(os.environ['ANDROID_HOME']+'/build-tools/*/aapt2'))[-1]
    return subprocess.run([t,'dump',*a,p],capture_output=True,text=True).stdout.splitlines()
def show(what,a,b):
    a,b=set(a),set(b); print('  %s: ours %d stock %d, only ours %d, only stock %d'%(what,len(a),len(b),len(a-b),len(b-a)))
    for s,x in(('ours ',a-b),('stock',b-a)):
        for l in sorted(x)[:25]: print('    only',s,l)
def order(p):
    return [l for l in aapt(p,'xmltree','--file','AndroidManifest.xml')]
pairs=sys.argv[1:]
for o,s in zip(pairs[::2],pairs[1::2]):
    print('==',o.rsplit('/')[-1],s.rsplit('/')[-1]); (eo,co),(es,cs)=read(o),read(s)
    show('entries',eo,es)
    d=[n for n in eo if n in es and eo[n]!=es[n]]; print('  same name, other content:',len(d)); [print('     ',n,eo[n],es[n]) for n in sorted(d)[:25]]
    show('classes',co,cs)
    for c in sorted(co): 
        if c.startswith('Ldev/rdf/'): print('    class',c)
    if o.endswith('.apk'):
        import re
        f=lambda p:[re.sub(r'0x[0-9a-f]+ ?','',l).strip() for l in aapt(p,'resources') if 'resource ' in l]
        show('resources',f(o),f(s)); show('manifest',[re.sub(r'\(line=\d+\)','',l) for l in order(o)],[re.sub(r'\(line=\d+\)','',l) for l in order(s)])
