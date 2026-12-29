import urllib.request as u,urllib.parse as p,urllib.error,json,re,time,sys,wave,io
B=sys.argv[1];o=u.build_opener(u.ProxyHandler({}))
def go(m,path,body=None,h={}):
    try:
        r=o.open(u.Request(B+path,data=body,method=m,headers=h),timeout=60);return r.status,r.read()
    except urllib.error.HTTPError as e:return e.code,e.read()
print(go('GET','/version'));sp=json.loads(go('GET','/speakers')[1]);print([(s['name'],s['styles']) for s in sp])
ids=[x['id'] for x in sp[0]['styles']]
print('init',go('POST',f'/initialize_speaker?speaker={ids[0]}')[0])
T=open(sys.argv[2],encoding='utf-8').read().split()
def syn(t,i,**k):
    q=go('POST','/audio_query?text='+p.quote(t)+f'&speaker={i}',b'')[1].decode()
    assert json.loads(q)['kana']==t
    for a,b in {'outputSamplingRate':'44100','outputStereo':'false',**k}.items():q=re.sub('"'+a+r'"\s*:\s*[^,}]+','"%s":%s'%(a,b),q,count=1)
    a=time.time();s,w=go('POST',f'/synthesis?speaker={i}',q.encode());d=time.time()-a;assert s==200,w
    f=wave.open(io.BytesIO(w));return f,f.getnframes()/f.getframerate(),d,w
for i in ids[:2]:
    for t in T:f,l,d,w=syn(t,i);print(i,f.getframerate(),f.getnchannels(),'%.1f秒を%.2f秒'%(l,d))
print('速度1.5 %.1f秒'%syn(T[2],ids[0],speedScale='1.5')[1],'普通 %.1f秒'%syn(T[2],ids[0])[1],'ステレオ',syn(T[0],ids[0],outputStereo='true')[0].getnchannels())
print('絵文字と引用符',round(syn('「はい」"テスト"😀です。',ids[0])[1],1))
print('同じ文は同じ音',syn(T[0],ids[0])[3]==syn(T[0],ids[0])[3])
print('空',go('POST',f'/synthesis?speaker={ids[0]}',b'{"kana":"","accent_phrases":[{"moras":["}"]}]}')[0],'壊れたJSON',go('POST',f'/synthesis?speaker={ids[0]}',b'{"kana":')[0],'ない声',go('POST','/synthesis?speaker=999',b'{}')[0],'ない道',go('GET','/x')[0],'ブラウザー',go('GET','/version',h={'Origin':'http://a.example'})[0])
from concurrent.futures import ThreadPoolExecutor as E
with E(4) as e:print('同時4件',[round(x[1],1) for x in e.map(lambda t:syn(t,ids[0]),T[:4])])
open(sys.argv[3],'wb').write(syn(T[3],ids[0])[3])
