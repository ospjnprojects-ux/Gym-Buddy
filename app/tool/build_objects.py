# Builds assets/vault/objects.json from objects_src*.txt (curated "emoji word" pairs).
# Drops: emoji newer than Unicode 12, duplicate emoji, duplicate words, words closer than
# edit distance 2 to an earlier word. No flags (regional indicators). Keeps at most the first 1024 (currently fewer exist). Run: python tool/build_objects.py
import glob, json, re, sys, unicodedata
def lev(a,b):
    p=list(range(len(b)+1))
    for i,ca in enumerate(a,1):
        c=[i]
        for j,cb in enumerate(b,1):
            c.append(min(p[j]+1,c[j-1]+1,p[j-1]+(ca!=cb)))
        p=c
    return p[-1]
def too_new(e):
    for ch in e:
        o=ord(ch)
        if 0x1FA83<=o<=0x1FA8F or o>=0x1FA96 or o in (0x1F9CB,0x1F9A3,0x1F9A4,0x1F9AB,0x1F9AC,0x1F9AD,0x1F6D6,0x1F6D7,0x1F6DD,0x1F6DE,0x1F6DF,0x1F6FB,0x1F6FC,0x1F90C,0x1F978,0x1F972,0x1F979,0x1F7F0,0x1F9CC,0x1F6D7):
            return True
    return False
tok=[]
for f in sorted(glob.glob('objects_src*.txt')):
    tok+=open(f,encoding='utf-8').read().split()
assert len(tok)%2==0, 'odd tokens'
out=[];emojis=set();words=[];drops=[]
for i in range(0,len(tok),2):
    e,w=tok[i],tok[i+1]
    e=e.replace('️','')
    if not re.fullmatch(r'[a-z]{3,14}',w): drops.append((w,'badword'));continue
    if 0x1F1E6<=ord(e[0])<=0x1F1FF: drops.append((w,'flag'));continue
    if too_new(e): drops.append((w,'new'));continue
    if e in emojis: drops.append((w,'dupemoji'));continue
    c=[x for x in words if lev(x,w)<2]
    if c: drops.append((w,'close to '+c[0]));continue
    emojis.add(e);words.append(w);out.append({'word':w,'emoji':e})
print(len(out),'kept;',len(drops),'dropped',file=sys.stderr)
for d in drops: print(d,file=sys.stderr)
if '--write' in sys.argv:
    out=out[:1024]
    json.dump(out,open('../assets/vault/objects.json','w',encoding='utf-8'),ensure_ascii=False,indent=0)
    print('wrote',len(out))
