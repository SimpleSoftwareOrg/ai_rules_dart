# rep.py DIR...: what the replays in out/DIR came to. Both-compiler logs: faults, libraries, reasons. Alone logs: instructions.
import sys,glob,json,re,collections
def load(d):
    r=[];n=[]
    for f in sorted(([d] if d.endswith('.txt') else glob.glob(d+'/*.txt'))):
        for l in open(f):
            if l.startswith('{'):
                j=json.loads(l); j['f']=f.split('/')[-1][:-4]; r.append(j)
            elif l.strip(): n.append((f,l.strip()[:200]))
    return r,n
def why(w):
    if not w: return None
    w=re.sub(r'package:\S+|\bin \S+$','',w); return ' '.join(w.split()[:6])
def q(v,p): v=sorted(v); return v[min(len(v)-1,int(p*len(v)))] if v else 0
if __name__=='__main__':
  for d in sys.argv[1:]:
    r,n=load(d); S=[j for j in r if 'errors' in j and ('step' in j or j.get('kind')=='undo of an error')]
    print('==',d,len(S),'steps,',len({j.get('commit') for j in S}),'commits; jumps',sum('jump' in j for j in r),'broken',sum('broken' in j for j in r),'stock faults',sum('stockFault' in j for j in r),'FAULTS',sum('fault' in j for j in r),'told',sum('told' in j for j in r))
    for x in n[:5]: print('   ',x)
    for j in r:
        if 'start' in j: print('   start',j['f'],j['files'],j['own'],str(j['errors'])[:160])
        if 'fault' in j or 'stockFault' in j: print('   !!',j['f'],j.get('commit'),j.get('step'),str(j.get('fault') or j['stockFault'])[:500])
    k='stock' if S and 'stock' in S[0] else 'libraries'
    good=[j for j in S if not j['errors'] and j.get(k)]
    print('   with errors',sum(j['errors']>0 for j in S),' nothing compiled',sum(not j['errors'] and not j.get(k) for j in S),' compiled',len(good))
    for g,t in (('wide',lambda j:j['wide']),('narrow',lambda j:not j['wide'])):
        x=[j for j in good if t(j)]
        if x and k=='stock': print('   %s %d: stock libraries %d reload %d; median %d/%d'%(g,len(x),sum(j['stock'] for j in x),sum(j['reload'] for j in x),q([j['stock'] for j in x],.5),q([j['reload'] for j in x],.5)))
    print('   reasons, good steps  ',collections.Counter(why(j['wide']) for j in good if j['wide']).most_common(14))
    print('   reasons, with errors ',collections.Counter(why(j['wide']) for j in S if j['errors']).most_common(8))
    if k!='stock':
        v=[j['instructions']/1e9 for j in S]; print('   instructions: sum %.1f G median %.3f p90 %.3f max %.2f; bytes sum %.1f M'%(sum(v),q(v,.5),q(v,.9),max(v or [0]),sum(j['bytes'] for j in S)/1e6))
