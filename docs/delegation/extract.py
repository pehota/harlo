import os,glob,json,re,collections,sys
root=os.path.expanduser('~/.claude/projects'); out=sys.argv[1]
SKIP=re.compile(r'^(<system-reminder>|<local-command|<command-name>|Caveat:|\[Request interrupted)')
def text(c):
    if isinstance(c,str): return c
    return '\n'.join(b.get('text','') for b in c if isinstance(b,dict) and b.get('type')=='text')
rows=[]
for f in glob.glob(root+'/*/*.jsonl'):
    proj=f.split('/')[-2].replace('-Users-localadmin-','~/').replace('-','/')
    msgs=[];tools=collections.Counter();skills=collections.Counter();t0=t1=None;cmds=[];hcn=0
    try:
        for line in open(f,errors='ignore'):
            try:d=json.loads(line)
            except:continue
            ts=d.get('timestamp');
            if ts: t0=t0 or ts; t1=ts
            m=d.get('message') or {}
            if d.get('type')=='user' and not d.get('isMeta') and not d.get('isSidechain'):
                c=m.get('content'); t=text(c).strip()
                if isinstance(c,list) and any(isinstance(b,dict) and b.get('type')=='tool_result' for b in c): continue
                cm=re.search(r'<command-name>(.*?)</command-name>.*?(?:<command-args>(.*?)</command-args>)?',t,re.S)
                if cm: cmds.append((cm.group(1)+' '+(cm.group(2) or '')).strip()[:200]); continue
                if t and not SKIP.match(t): msgs.append(t[:1500])
            if d.get('type')=='assistant':
                for b in m.get('content') or []:
                    if isinstance(b,dict) and b.get('type')=='tool_use':
                        n=b['name']; tools[n]+=1; i=b.get('input',{})
                        if n=='Skill': skills[i.get('skill')]+=1
                        if n=='Bash' and re.search(r'\bhc\s',i.get('command','')): hcn+=1
    except Exception as e: continue
    if not msgs and not cmds: continue
    first=(msgs[0] if msgs else '')
    drv='harness' if ('ship-worktrees' in f or 'scratchpad' in f or 'var-folders' in f or '-private-tmp' in f) else ('child-agent' if first.startswith('<hc from') else 'human')
    rows.append(dict(drv=drv,id=os.path.basename(f)[:8],proj=proj,t0=t0,t1=t1,n=len(msgs),cmds=cmds,msgs=msgs,tools=dict(tools.most_common(12)),skills=dict(skills),hc=hcn))
rows.sort(key=lambda r:r['t0'] or '')
import pickle;pickle.dump(rows,open('rows.pkl','wb'))
SH=int(sys.argv[2]); per=-(-len(rows)//SH)
for k in range(SH):
    with open(f'{out}/shard{k:02d}.md','w') as o:
        for r in rows[k*per:(k+1)*per]:
            o.write(f"\n## session {r['id']} | {r['proj']} | {r['t0']} → {r['t1']} | driver={r['drv']} | user_msgs={r['n']} hc_cmds={r['hc']}\ntools: {r['tools']}\nskills: {r['skills']}\nslash: {r['cmds']}\n")
            for i,mm in enumerate(r['msgs']): o.write(f"- U{i}: {mm}\n")
print(len(rows),'sessions', per,'per shard')
