"""Step 3: the game model. Cuts the shield off the arm (Meshy made one piece) and puts a clean turned one in its
place, on the section measured from the original but with a whole boss; builds the Mixamo-named skeleton; heat
weights, then hair, loincloth, bracers and fists by rule; cuts the body to 2,690 triangles; seats the sword in the
right fist; unwraps. Weights matter to the baker's --stow: only the shield is 100% LeftForeArm and only the sword
100% RightHand. Frame: Blender, +Z up, facing -Y, his left +X, 1.7 high."""
import bpy,bmesh,sys,math,numpy as np
from mathutils import Vector,Matrix
D=sys.argv[-1]
bpy.ops.wm.open_mainfile(filepath=D+'/mid.blend')
body=next(o for o in bpy.data.objects if o.type=='MESH'); body.name='body'; me=body.data
v=np.empty(len(me.vertices)*3,'f4'); me.vertices.foreach_get('co',v); v=v.reshape(-1,3); c=np.load(D+'/midcol.npy')
cen, nn = np.array([0.6191200, -0.0560248, 0.9892793]), np.array([0.7298237, -0.5069976, 0.4585965])   # the shield's centre and face, fitted to its rim
# ---- cut the shield plate off (it is one piece with the arm); a clean lathe replaces it
w=(v-cen)@nn; r=np.linalg.norm(v-cen-w[:,None]*nn,axis=1)
skin=(c[:,0]>1.75*c[:,2])&(c[:,0]>1.45*c[:,1])
plate=(r<.255)&(((r>.188)&(w>-.04)&~(skin&(w<-.0)&(r<.2)))|((r<=.188)&(w>.017-.13*r)))&(v[:,0]>.38)
bm=bmesh.new(); bm.from_mesh(me); bm.verts.ensure_lookup_table()
cl=bm.verts.layers.float_vector.new('col')
for i,x in enumerate(bm.verts): x[cl]=c[i]
bmesh.ops.delete(bm,geom=[bm.verts[i] for i in np.nonzero(plate)[0]],context='VERTS')
# keep the biggest island, fill the holes
seen=set();isl=[]
for x in bm.verts:
    if x in seen: continue
    st=[x];seen.add(x);g=[]
    while st:
        y=st.pop();g.append(y)
        for e in y.link_edges:
            z=e.other_vert(y)
            if z not in seen: seen.add(z);st.append(z)
    isl.append(g)
isl.sort(key=len,reverse=True); print('B islands',[len(g) for g in isl][:8])
bmesh.ops.delete(bm,geom=[x for g in isl[1:] for x in g],context='VERTS')
bd=[e for e in bm.edges if e.is_boundary]; print('B boundary edges',len(bd))
f=bmesh.ops.holes_fill(bm,edges=bd,sides=0)['faces']; bmesh.ops.triangulate(bm,faces=f)
print('B left open',sum(e.is_boundary for e in bm.edges),'filled',len(f))
bm.to_mesh(me); bm.free()
# ---- skeleton (Mixamo names; +Z up, facing -Y, his left = +X)
J={'Hips':(0,.012,.90),'Spine':(0,.012,1.0),'Spine1':(0,.014,1.10),'Spine2':(0,.022,1.21),'Neck':(0,.045,1.375),'Head':(0,.02,1.455),'HeadTop_End':(0,.005,1.70)}
L={'Shoulder':(.045,.04,1.335),'Arm':(.205,.045,1.305),'ForeArm':(.43,.058,1.115),'Hand':(.672,-.072,.942),'HandEnd':(.745,-.112,.852),
   'UpLeg':(.105,.012,.87),'Leg':(.180,.012,.475),'Foot':(.236,.075,.115),'ToeBase':(.246,-.085,.03),'Toe_End':(.246,-.2,.03)}
ad=bpy.data.armatures.new('Armature'); arm=bpy.data.objects.new('Armature',ad); bpy.context.scene.collection.objects.link(arm)
bpy.context.view_layer.objects.active=arm; bpy.ops.object.mode_set(mode='EDIT')
def bone(n,h,t,p=None):
    b=ad.edit_bones.new('mixamorig:'+n); b.head=h; b.tail=t
    if p: b.parent=ad.edit_bones['mixamorig:'+p]
    return b
ch=['Hips','Spine','Spine1','Spine2','Neck','Head','HeadTop_End']
for i,n in enumerate(ch): bone(n,J[n],J[ch[i+1]] if i<6 else (0,.005,1.76),ch[i-1] if i else None)
for sd,q in (('Left',1),('Right',-1)):
    P=lambda k:(L[k][0]*q,L[k][1],L[k][2])
    for n,e,p in (('Shoulder','Arm','Spine2'),('Arm','ForeArm',sd+'Shoulder'),('ForeArm','Hand',sd+'Arm'),('Hand','HandEnd',sd+'ForeArm'),
                  ('UpLeg','Leg','Hips'),('Leg','Foot',sd+'UpLeg'),('Foot','ToeBase',sd+'Leg'),('ToeBase','Toe_End',sd+'Foot')): bone(sd+n,P(n),P(e),p)
for b in ad.edit_bones: b.use_deform=b.name!='mixamorig:HeadTop_End'
bpy.ops.object.mode_set(mode='OBJECT')
for o in bpy.data.objects: o.select_set(o in (body,arm))
bpy.context.view_layer.objects.active=arm
bpy.ops.object.parent_set(type='ARMATURE_AUTO')
# ---- weights by hand where heat cannot know: hair, loincloth, bracer, fists
names=[g.name for g in body.vertex_groups]; ix={n[10:]:i for i,n in enumerate(names)}
N=len(me.vertices); A=np.zeros((N,len(names)))
for i,x in enumerate(me.vertices):
    for g in x.groups: A[i,g.group]=g.weight
v=np.array([x.co[:] for x in me.vertices]); c=np.array([a.vector[:] for a in me.attributes['col'].data])
print('B unweighted',(A.sum(1)<.01).sum())
def ss(x,a,b): t=np.clip((x-a)/(b-a),0,1); return t*t*(3-2*t)
z=v[:,2]
def mix(k,t,W):   # blend rows k towards the dict W by t
    B=np.zeros((k.sum(),len(names)))
    for n,x in W.items(): B[:,ix[n]]=x[k] if isinstance(x,np.ndarray) else x
    t=t[k][:,None] if isinstance(t,np.ndarray) else t
    A[k]=A[k]/np.maximum(A[k].sum(1,keepdims=True),1e-6)*(1-t)+B*t
A/=np.maximum(A.sum(1,keepdims=True),1e-6)
dark=c.max(1)<88; green=(c[:,1]>c[:,2]*1.12)&(c[:,1]>c[:,0]*.93); blue=c[:,2]>1.3*np.maximum(c[:,0],c[:,1])
hair=((dark|green)&(z>1.1)&(np.abs(v[:,0])<.2)&((v[:,1]>.09)|(z>1.27)))
low=ss(z,1.12,1.42); mix(hair,1.0,{'Head':.45+.55*low,'Neck':.25*(1-low),'Spine2':.30*(1-low)})
mix(z>1.50,1.0,{'Head':1.0})
cloth=blue&(z<.915); t=ss(-z,-.89,-.62)*.75; lr=ss(v[:,0],-.09,.09)
mix(cloth,1.0,{'Hips':1-t,'LeftUpLeg':t*lr,'RightUpLeg':t*(1-lr)})
for sd,q in (('Left',1),('Right',-1)):
    a=np.array(L['ForeArm'])*[q,1,1]; b=np.array(L['Hand'])*[q,1,1]; e=b-a; u=(v-a)@e/(e@e); far=(v[:,0]*q>.36)&(z>.75)
    k=far&(u>.12); f=ss(u,.12,.30); h=ss(u,.86,1.02); hs=.5 if sd=='Left' else 1.0   # the strapped fist follows half the wrist
    mix(k,f,{sd+'ForeArm':np.clip(1-h*hs,.02,.985),sd+'Hand':np.minimum(h*hs,.98),sd+'Arm':np.where(h*hs<.01,.015,0.)})
A[A<.004]=0
top=np.sort(A,axis=1)[:,-4][:,None]; A[A<top]=0; A/=A.sum(1,keepdims=True)
body.vertex_groups.clear()
for n in names: body.vertex_groups.new(name=n)
for j in range(len(names)):
    q=np.round(A[:,j],3)
    for val in np.unique(q[q>0]): body.vertex_groups[j].add(np.nonzero(q==val)[0].tolist(),float(val),'REPLACE')
# ---- light version: more triangles kept on the head and hands
imp=body.vertex_groups.new(name='imp')
fine=np.maximum(ss(z,1.40,1.46)*(~hair)*1.0,(np.abs(v[:,0])>.68)*(z<1.03)*.55)
for val in (.55,1.0): imp.add(np.nonzero(np.round(fine,2)>=val)[0].tolist(),val,'REPLACE')
m=body.modifiers.new('d','DECIMATE'); m.ratio=2690/len(me.polygons); m.vertex_group='imp'; m.invert_vertex_group=True; m.vertex_group_factor=.45
bpy.context.view_layer.objects.active=body
while body.modifiers[0]!=m: bpy.ops.object.modifier_move_up(modifier='d')
bpy.ops.object.modifier_apply(modifier='d'); body.vertex_groups.remove(body.vertex_groups['imp']); me=body.data
print('B body tris',len(me.polygons))
# ---- the shield: a lathe on the measured section
def rigid(o,g):
    vg=o.vertex_groups.new(name='mixamorig:'+g); vg.add(range(len(o.data.vertices)),1.0,'REPLACE')
prof=[(0,.1),(.040,.091),(.066,.060),(.125,.047),(.190,.016),(.205,.018),(.238,.004),(.228,-.030),(.196,-.012),(0,.018)]
SEG=20; e1=np.cross(nn,[0,0,1]);e1/=np.linalg.norm(e1);e2=np.cross(nn,e1); V=[];F=[];ring=[]
for (rr,ww) in prof:
    if rr==0: ring.append([len(V)]);V.append(cen+nn*ww)
    else:
        ring.append(list(range(len(V),len(V)+SEG)))
        for k in range(SEG): a=2*math.pi*k/SEG; V.append(cen+nn*ww+rr*(e1*math.cos(a)+e2*math.sin(a)))
for a,b in zip(ring,ring[1:]):
    for k in range(SEG):
        k2=(k+1)%SEG
        if len(a)==1: F.append((a[0],b[k],b[k2]))
        elif len(b)==1: F.append((a[k],b[0],a[k2]))
        else: F+=[(a[k],b[k],b[k2]),(a[k],b[k2],a[k2])]
sm=bpy.data.meshes.new('shield'); sm.from_pydata([tuple(x) for x in V],[],F); sh=bpy.data.objects.new('shield',sm); bpy.context.scene.collection.objects.link(sh)
bm=bmesh.new();bm.from_mesh(sm);bmesh.ops.recalc_face_normals(bm,faces=bm.faces);bm.to_mesh(sm);bm.free(); rigid(sh,'LeftForeArm')
# ---- the sword in the right fist
b4=set(bpy.data.objects); bpy.ops.import_scene.gltf(filepath=D+'/sword.glb',merge_vertices=True); sw=next(o for o in bpy.data.objects if o not in b4 and o.type=='MESH'); sw.name='sword'
bpy.context.view_layer.update(); sw.data.transform(sw.matrix_world); sw.matrix_world.identity(); sw.parent=None
ax=Vector((.144,-.935,.324)).normalized(); fo=Vector(L['Hand'])-Vector(L['ForeArm']); fo.x*=-1; X=(fo-ax*fo.dot(ax)).normalized(); Y=ax.cross(X)
turn=Matrix.Rotation(math.radians(-15),3,Y); ax=turn@ax; X=turn@X   # raised a little in the fist: 100 degrees to the forearm
print('B grip to forearm',math.degrees(ax.angle(fo)))
M=Matrix((X,Y,ax)).transposed().to_4x4(); M.translation=Vector((-.716,-.107,.850)); sw.data.transform(M@Matrix.Scale(1.7,4)); rigid(sw,'RightHand')
print('B sword tris',len(sw.data.polygons),[tuple(round(x,3) for x in sw.data.vertices[0].co)], [a.name for a in sw.data.color_attributes])
for o,k in ((body,0),(sh,1),(sw,2)):
    a=o.data.attributes.new('part','INT','FACE')
    for q in a.data: q.value=k
    o.data.materials.clear()
    for n in ('col',):
        if n in o.data.attributes: o.data.attributes.remove(o.data.attributes[n])
    for p in o.data.polygons: p.use_smooth=True
for o in bpy.data.objects: o.select_set(o in (body,sh,sw))
bpy.context.view_layer.objects.active=body; bpy.ops.object.join(); me=body.data
print('B joined',len(me.vertices),len(me.polygons),[g.name for g in body.vertex_groups][-3:])
# ---- uv
for u in list(me.uv_layers): me.uv_layers.remove(u)
me.uv_layers.new(name='UVMap')
bpy.ops.object.mode_set(mode='EDIT'); bpy.ops.mesh.select_all(action='SELECT'); bpy.ops.uv.smart_project(angle_limit=math.radians(62),island_margin=.004,area_weight=.3,correct_aspect=True); bpy.ops.uv.select_all(action='SELECT'); bpy.ops.uv.pack_islands(rotate=True,margin=.0025,shape_method='CONCAVE')
bpy.ops.object.mode_set(mode='OBJECT')
me.calc_loop_triangles(); T=me.loop_triangles
tv=np.array([t.vertices[:] for t in T]);tl=np.array([t.loops[:] for t in T]);uv=np.array([u.uv[:] for u in me.uv_layers[0].data])
cn=np.array([x.vector[:] for x in me.corner_normals]); pt=np.array([me.attributes['part'].data[t.polygon_index].value for t in T])
ca=me.color_attributes[0]; col=np.array([x.color_srgb[:3] for x in ca.data]); dom=ca.domain; print('B col',ca.name,dom)
np.savez(D+'/low.npz',v=np.array([x.co[:] for x in me.vertices]),t=tv,uv=uv[tl],n=cn[tl],part=pt,col=col[tv if dom=='POINT' else tl])
bpy.ops.wm.save_as_mainfile(filepath=D+'/low.blend',compress=True)
