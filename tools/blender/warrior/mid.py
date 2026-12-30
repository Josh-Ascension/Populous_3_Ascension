"""Step 1 of build_warrior.sh: the Meshy original (1.85 million triangles) welded, stood on the ground at
1.7 high and cut to 80,000 triangles, the working copy the rig and the weights are made on."""
import bpy,sys,time,numpy as np
src,out=sys.argv[-2:]; t=time.time()
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=src,merge_vertices=True)
o=next(o for o in bpy.data.objects if o.type=='MESH'); me=o.data
for u in list(me.uv_layers): me.uv_layers.remove(u)
me.materials.clear()
if me.has_custom_normals: 
    bpy.context.view_layer.objects.active=o; bpy.ops.mesh.customdata_custom_splitnormals_clear()
o.data.transform(o.matrix_world); o.matrix_world.identity()
co=np.empty(len(me.vertices)*3,'f4'); me.vertices.foreach_get('co',co); co=co.reshape(-1,3)
s=1.7/np.ptp(co[:,2]); co=(co-[0,0,co[:,2].min()])*s; me.vertices.foreach_set('co',co.ravel().astype('f4')); me.update()
print('MID in',len(me.vertices),len(me.polygons),co.min(0),co.max(0),'scale',s)
m=o.modifiers.new('d','DECIMATE'); m.ratio=80000/len(me.polygons)
bpy.context.view_layer.objects.active=o; bpy.ops.object.modifier_apply(modifier='d')
for im in list(bpy.data.images): bpy.data.images.remove(im)
bpy.ops.outliner.orphans_purge(do_recursive=True)
print('MID out',len(me.vertices),len(me.polygons),time.time()-t)
bpy.ops.wm.save_as_mainfile(filepath=out+'/mid.blend',compress=True)
co=np.empty(len(me.vertices)*3,'f4'); me.vertices.foreach_get('co',co)
no=np.empty(len(me.vertices)*3,'f4'); me.vertices.foreach_get('normal',no)
np.savez(out+'/mid.npz',v=co.reshape(-1,3),n=no.reshape(-1,3))
