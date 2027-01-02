# count.py OB: what each test left on disk: files of its own, links not followed.
import collections,os,re,sys
ob=sys.argv[1]; B=ob+'/execroot/_main/bazel-out/k8-fastbuild/bin/modules'
kind=collections.Counter(); n=collections.Counter(); tests=set()
for d,ds,fs in os.walk(B):
    for f in fs+[x for x in ds if os.path.islink(d+'/'+x)]:
        p=os.path.join(d,f); r=os.path.relpath(p,B); m=re.match(r'(m\d+/t\d+_test)(.*)',r)
        if not m: k='modules: '+('shared parts' if '.part.' in r else 'the rest')
        else:
            tests.add(m[1]); x=m[2]
            k='tests: '+('assets folder' if x.startswith('_flutter_assets/') else 'program (.dill)' if x=='.dill' else 'link or copy of the part' if x=='.part' else 'runfiles' if x.startswith('.runfiles') else 'entry module' if 'entry.kmod' in x else 'whole program' if 'whole' in x else 'other')
        kind[k]+=os.lstat(p).st_size if not os.path.islink(p) else 0; n[k]+=1
T=max(1,len(tests)); print(f'{len(tests)} tests')
for k,v in kind.most_common(): print(f'{v/1e6:9.1f} MB {v/T/1e6:7.2f} per test {n[k]:7} files  {k}')
for name,p in (('temp folders of tests',ob+'/execroot/_main/_tmp'),('sandbox',ob+'/sandbox'),('test logs',ob+'/execroot/_main/bazel-out/k8-fastbuild/testlogs')):
    s=sum(os.lstat(os.path.join(d,f)).st_size for d,_,fs in os.walk(p) for f in fs if not os.path.islink(os.path.join(d,f))); print(f'{s/1e6:9.1f} MB  {name}')
sz=sorted(os.path.getsize(os.path.join(B,t+'.dill')) for t in tests if os.path.exists(os.path.join(B,t+'.dill')))
if sz: print('programs, MB: smallest %.1f median %.1f biggest %.1f'%(sz[0]/1e6,sz[len(sz)//2]/1e6,sz[-1]/1e6))
