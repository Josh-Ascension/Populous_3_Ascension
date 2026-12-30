"""Step 2: the original as points (place, normal, colour), what the texture is painted from, and the
80,000-triangle copy's colours.   high.py original.glb workdir"""
import sys,json,struct,io,numpy as np
from scipy.spatial import cKDTree
from PIL import Image
f=open(sys.argv[1],'rb'); f.read(12); n,_=struct.unpack('<II',f.read(8)); g=json.loads(f.read(n)); f.read(8); base=f.tell()
def bv(i):
    b=g['bufferViews'][i]; f.seek(base+b.get('byteOffset',0)); return f.read(b['byteLength'])
def acc(i,k):
    a=g['accessors'][i]; return np.frombuffer(bv(a['bufferView']),'<f4',offset=a.get('byteOffset',0),count=a['count']*k).reshape(-1,k)
A=g['meshes'][0]['primitives'][0]['attributes']
P=acc(A['POSITION'],3);N=acc(A['NORMAL'],3);U=acc(A['TEXCOORD_0'],2)
T=np.asarray(Image.open(io.BytesIO(bv(g['images'][0]['bufferView']))).convert('RGB')).astype('f4')
h,w=T.shape[:2]; x=np.clip(U[:,0]*w-.5,0,w-1.001);y=np.clip(U[:,1]*h-.5,0,h-1.001);i=x.astype(int);j=y.astype(int);a=(x-i)[:,None];b=(y-j)[:,None]
C=(T[j,i]*(1-a)+T[j,i+1]*a)*(1-b)+(T[j+1,i]*(1-a)+T[j+1,i+1]*a)*b
s=1.7/np.ptp(P[:,1]); lo=P[:,1].min()
V=np.stack([P[:,0]*s,-P[:,2]*s,(P[:,1]-lo)*s],1); N=np.stack([N[:,0],-N[:,2],N[:,1]],1)
_,k=np.unique(np.round(V*2e5).astype('i4'),axis=0,return_index=True)
np.savez(sys.argv[2]+'/high.npz',v=V[k].astype('f4'),n=N[k].astype('f4'),c=C[k].round().astype('u1')); print(len(k),V.min(0),V.max(0))
_,i=cKDTree(V[k]).query(np.load(sys.argv[2]+'/mid.npz')['v'],k=5); np.save(sys.argv[2]+'/midcol.npy',C[k][i].mean(1).astype('f4'))
