"""拡張命令で作られた共用の関数が、普通の部分から呼ばれないことを確かめる。使い方: python isacheck.py ビルドのフォルダー"""
import glob,re,subprocess,sys
b=sys.argv[1];T='x86_64-w64-mingw32-'
def out(*a):return subprocess.run(a,stdout=subprocess.PIPE,text=True,check=True).stdout
fn='';vex=set()
for l in out(T+'objdump','-d','--no-show-raw-insn',b+'/voice_engine.exe').splitlines():
    m=re.match(r'[0-9a-f]+ <(.*)>:$',l)
    if m:fn=m[1]
    elif re.match(r'\s*[0-9a-f]+:\tv[a-z]',l):vex.add(fn)
base=set()
for o in glob.glob(b+'/CMakeFiles/base.dir/**/*.obj',recursive=True):
    for l in out(T+'nm',o).splitlines():
        p=l.split()
        if p[-2] in 'TtWwU' and not p[-1].startswith('.'):base.add((p[-2],p[-1]))
shared={n for k,n in base if k!='t'}&vex
hits=[n for n in shared if not re.search(r'(avx2|avx512\w*|avx_vnni)_kernels',n)]
print('問題のある関数:',len(hits),*hits,sep='\n');sys.exit(bool(hits))
