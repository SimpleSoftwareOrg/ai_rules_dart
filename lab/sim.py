# sim.py OB [WS]: what each way of sharing test programs would store, from the real module indexes of a build.
import glob,json,os,sys,collections
B=sys.argv[1]+'/execroot/_main/bazel-out/k8-fastbuild/bin'
mods={}; K={}; owner={}
for idx in glob.glob(B+'/**/*.kmod/index.json',recursive=True):
    d=os.path.dirname(idx)
    if '.flavour/' in d or 'flutter_entry' in d: continue
    mods[d]=json.load(open(idx))['sccs']
def ln(d,s): return s['length'] if 'length' in s else os.path.getsize(d+'/'+s['dill'])
def add(d,sccs):
    for s in sccs:
        k=(d,s['dill']); K[k]=(ln(d,s),s['imports'],s['defines'])
        for u in s['defines']: owner.setdefault(u,k)
for d,s in mods.items(): add(d,s)
basekeys=set(); 
for f in glob.glob(B+'/external/*flutter_test/*.flutter_base.keys'):
    basekeys|=set(open(f).read().split('\n'))
basemods={k.rsplit(':',1)[0] for k in basekeys if ':' in k}
def rel(d): return d[d.index('bazel-out/'):]
inbase=lambda k: rel(k[0]) in basemods
def reach(starts):
    seen=set(); st=list(starts)
    while st:
        k=st.pop()
        if k in seen or inbase(k): continue
        seen.add(k); st+= [owner[u] for u in K[k][1] if u in owner]
    return seen
size=lambda ks: sum(K[k][0] for k in ks)
tests={}
for idx in glob.glob(B+'/**/*.flutter_entry.kmod/index.json',recursive=True):
    sc=json.load(open(idx))['sccs']; n=os.path.dirname(idx)
    im=[u for s in sc for u in s['imports']]
    tests[n]=(sum(ln(n,s) for s in sc),reach([owner[u] for u in im if u in owner]))
print(len(mods),'modules',len(tests),'tests; framework base',sum(os.path.getsize(f) for f in glob.glob(B+'/external/*flutter_test/*.flutter_base.dill'))/1e6,'MB')
mb=lambda x: round(x/1e6,1)
ent=sum(e for e,_ in tests.values()); print('entries',mb(ent),'| everything a test reaches beyond the framework, mean',mb(sum(size(r) for _,r in tests.values())/max(1,len(tests))),'max',mb(max((size(r) for _,r in tests.values()),default=0)))
real=[f for f in glob.glob(B+'/**/*_test.dill',recursive=True)]; print('on disk today: test dills',mb(sum(map(os.path.getsize,real))),'parts',mb(sum(os.path.getsize(f) for f in glob.glob(B+'/**/*.part.dill',recursive=True))),'tests with a part',sum(os.path.getsize(f)>0 for f in glob.glob(B+'/**/*_test.part',recursive=True)))
print('no sharing',mb(ent+sum(size(r) for _,r in tests.values())))
# one piece per module: what its best single root reaches inside the module; a test links it when it reaches the root
used=collections.Counter(k for _,r in tests.values() for k in r)
bym=collections.defaultdict(list)
for k in K: bym[k[0]].append(k)
def own_reach(k):
    seen=set(); st=[k]
    while st:
        x=st.pop()
        if x in seen: continue
        seen.add(x); st+=[owner[u] for u in K[x][1] if u in owner and owner[u][0]==k[0]]
    return seen
def pieces(n):
    P=[]
    for d,ks in bym.items():
        if inbase(ks[0]): continue
        left=set(ks); got=0
        R={k:own_reach(k) for k in ks}
        # roots are chosen without knowing the tests: by size times how many files of the module reach them
        while left and got<n:
            cnt=collections.Counter(j for k in ks for j in R[k])
            best=max(left,key=lambda k:(cnt[k]-1)*size(R[k]&left) if size(R[k]&left)>20000 else 0)
            if (cnt[best]-1)*size(R[best]&left)<=0 or size(R[best]&left)<=20000: break
            P.append((best,frozenset(R[best]&left))); left-=R[best]; got+=1
    return P
for n in (1,2,4,8,16):
    P=pieces(n); stored=set(); tot=ent; links=0
    for e,r in tests.values():
        rest=set(r)
        for i,(root,ks) in enumerate(P):
            if root in r: rest-=ks; stored.add(i); links+=1
        tot+=size(rest)
    print(f'{n} pieces per module: in tests {mb(tot)} + pieces {mb(sum(size(P[i][1]) for i in stored))}; per test {round(tot/len(tests)/1e6,2)} MB, {round(links/len(tests))} links')
print('list only (modules read at run time)',mb(ent))
