"""Step 4: his texture. Colour from the nearest points of the original, with the muscles and folds the light model
no longer has painted in as light and shade; the sword from its own vertex colours."""
import numpy as np,sys,os
from PIL import Image
from scipy.spatial import cKDTree
from scipy.ndimage import distance_transform_edt
os.chdir(sys.argv[1]); SZ=1024
h=np.load('high.npz');hv,hn,hc=h['v'],h['n'],h['c'].astype('f4'); L=np.load('low.npz')
cen, nn = np.array([0.6191200, -0.0560248, 0.9892793]), np.array([0.7298237, -0.5069976, 0.4585965])   # the shield's centre and face, fitted to its rim
m=np.load('mid.npz'); mt=cKDTree(m['v'])
def rad(p): w=(p-cen)@nn; q=p-cen-w[:,None]*nn; return w,np.linalg.norm(q,axis=1)
w,r=rad(hv); skin=(hc[:,0]>1.75*hc[:,2])&(hc[:,0]>1.45*hc[:,1])
sh=(r<.255)&(((r>.188)&(w>-.04)&~(skin&(w<0)&(r<.2)))|((r<=.188)&(w>.017-.13*r)))&(hv[:,0]>.38)
print('high',len(hv),'shield',sh.sum())
# raster
pos=np.zeros((SZ,SZ,3),'f4');nor=np.zeros((SZ,SZ,3),'f4');col=np.zeros((SZ,SZ,3),'f4');part=np.full((SZ,SZ),-1,'i1')
for t,uv,n,p,c in zip(L['t'],L['uv'],L['n'],L['part'],L['col']):
    a=np.stack([uv[:,0]*SZ-.5,(1-uv[:,1])*SZ-.5],1); x0,y0=np.floor(a.min(0)).astype(int)-1; x1,y1=np.ceil(a.max(0)).astype(int)+2
    x0=max(x0,0);y0=max(y0,0);x1=min(x1,SZ);y1=min(y1,SZ); X,Y=np.meshgrid(np.arange(x0,x1),np.arange(y0,y1))
    d=(a[1,0]-a[0,0])*(a[2,1]-a[0,1])-(a[2,0]-a[0,0])*(a[1,1]-a[0,1])
    if abs(d)<1e-6: continue
    b1=((X-a[0,0])*(a[2,1]-a[0,1])-(a[2,0]-a[0,0])*(Y-a[0,1]))/d; b2=((a[1,0]-a[0,0])*(Y-a[0,1])-(X-a[0,0])*(a[1,1]-a[0,1]))/d; b0=1-b1-b2
    ed=np.sqrt(abs(d))+1e-6; e=-.6/ed; k=(b0>=e)&(b1>=e)&(b2>=e); k&=(part[y0:y1,x0:x1]<0)|((b0>=0)&(b1>=0)&(b2>=0))
    B=np.stack([b0[k],b1[k],b2[k]],1).clip(0); B/=B.sum(1,keepdims=True); yy,xx=Y[k],X[k]
    pos[yy,xx]=B@L['v'][t]; nor[yy,xx]=B@n; col[yy,xx]=B@c; part[yy,xx]=p
nor/=np.maximum(np.linalg.norm(nor,axis=2,keepdims=True),1e-6); out=np.zeros((SZ,SZ,3),'f4'); print('fill',(part>=0).mean())
def look(P,N,tree,V,Nn,C,k=12):
    d,i=tree.query(P,k=k); ok=(Nn[i]*N[:,None]).sum(2)>.15; W=np.where(ok,1,1e-4)/(d+4e-4)**3; W/=W.sum(1,keepdims=True)
    return (C[i]*W[...,None]).sum(1),(Nn[i]*W[...,None]).sum(1)
def _cav(R):   # per point of the 80k mesh: >0 in hollows, <0 on ridges
    V,N=m['v'],m['n']; d,i=mt.query(V,k=64,distance_upper_bound=R); g=np.isfinite(d); q=V[np.minimum(i,len(V)-1)]-V[:,None]
    return ((q*N[:,None]).sum(2)*g).sum(1)/np.maximum(g.sum(1),1)/R
CAV=_cav(.035)
def cavity(P,N,R):
    d,i=mt.query(P,k=8); W=np.where((m['n'][i]*N[:,None]).sum(2)>.15,1,1e-4)/(d+.002)**2; return (CAV[i]*W).sum(1)/W.sum(1)
LT=np.array([-.25,-.62,.74]);LT/=np.linalg.norm(LT)
def paint(c,Nh,N,cav,a=.42,b=1.5):
    Nh=Nh/np.maximum(np.linalg.norm(Nh,axis=1,keepdims=True),1e-6)
    return c*np.clip(1+a*((Nh-N)@LT)-b*np.maximum(cav,0)+.5*np.maximum(-cav,0),.5,1.25)[:,None]
k=part==0; T=cKDTree(hv[~sh]); c,N=look(pos[k],nor[k],T,hv[~sh],hn[~sh],hc[~sh]); out[k]=paint(c,N,nor[k],cavity(pos[k],nor[k],.03))
# shield: matched in (angle, radius) on its own side of the plate
k=part==1; e1=np.cross(nn,[0,0,1]);e1/=np.linalg.norm(e1);e2=np.cross(nn,e1)
P,NN=pos[k],nor[k]; T=cKDTree(hv[sh]); c,N=look(P,NN,T,hv[sh],hn[sh],hc[sh]); w,r=rad(P); boss=(r<.066)&(w>.03)
wh,rh=rad(hv[sh]); C=hc[sh]
for lo in np.arange(0,.066,.006):
    z=boss&(r>=lo)&(r<lo+.006); q=(rh>=lo)&(rh<lo+.006)&(wh>.04)
    if z.any(): c[z]=np.median(C[q],0)
back=(NN@nn<-.5)&(r<.19); c[back]=np.median(C[(rh>.12)&(rh<.185)&(hn[sh]@nn<-.5)],0)
Nn=N.copy(); Nn[boss|back]=NN[boss|back]; out[k]=paint(c,Nn,NN,0*w)*np.where(boss,.80+.28*np.clip((NN@LT),0,1),1)[:,None]
k=part==2; c=col[k]*255; c[:,2]=np.minimum(c[:,2],c[:,:2].max(1)+4); out[k]=c   # steel under the baker's blueness floor (6), or it takes the tribe's colour
cl=part>=0; i=distance_transform_edt(~cl,return_distances=False,return_indices=True); out=out[i[0],i[1]]
Image.fromarray(np.clip(out+.5,0,255).astype('u1')).save('albedo.png')
print('sword col',col[part==2].min(0),col[part==2].max(0),col[part==2].mean(0))
