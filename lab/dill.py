# dill.py FILE...: what a linked kernel program holds, section by section, and how much of its text repeats between its pieces.
import struct,sys,collections
def uint(b,p):
    x=b[p]
    if x<0x80: return x,p+1
    if x<0xC0: return ((x&0x3f)<<8)|b[p+1],p+2
    return ((x&0x3f)<<24)|(b[p+1]<<16)|(b[p+2]<<8)|b[p+3],p+4
def strings(b,p):
    n,p=uint(b,p); ends=[]
    for _ in range(n): e,p=uint(b,p); ends.append(e)
    out=[];s=0
    for e in ends: out.append(b[p+s:p+e]); s=e
    return out,p+(ends[-1] if ends else 0)
NAMES=['source index','constants','constant index','canonical names','metadata','metadata map','strings']
def pieces(b):
    end=len(b)
    while end>0:
        size=struct.unpack_from('>I',b,end-4)[0]; st=end-size
        assert struct.unpack_from('>I',b,st)[0]==0x90ABCDEF,(st,end,size)
        yield st,end; end=st
def split(b,st,end):
    libs=struct.unpack_from('>I',b,end-8)[0]; p=end-8-4*(libs+1)-4*9
    o=list(struct.unpack_from('>9I',b,p)); idx=o[7]
    marks=dict(zip(NAMES,o[:7])); s=sorted([(v,k) for k,v in marks.items()]+[(idx,'piece index')])
    r={'library code':s[0][0]}
    for (v,k),(w,_) in zip(s,s[1:]+[(end-st,'')]): r[k]=w-v
    return libs,marks,r
def report(f):
    b=open(f,'rb').read(); tot=collections.Counter(); n=libs=0; cnt=collections.Counter()
    for st,end in pieces(b):
        l,m,r=split(b,st,end); n+=1; libs+=l; tot.update(r); ss,_=strings(b,st+m['strings']); cnt.update(ss)
    print(f'{f[-90:]}\n  {len(b)/1e6:.1f} MB, {n} pieces, {libs} libraries')
    for k,v in tot.most_common(): print(f'  {100*v/len(b):5.1f} %  {v/1e6:7.2f} MB  {k}')
    a=sum(len(s)*c for s,c in cnt.items()); u=sum(len(s) for s in cnt)
    print(f'  texts: {sum(cnt.values())} entries, {a/1e6:.2f} MB; different ones {len(cnt)}, {u/1e6:.2f} MB = {100*u/max(1,a):.0f} %')
if __name__=='__main__':
    for f in sys.argv[1:]: report(f)
