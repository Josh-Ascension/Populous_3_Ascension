"""Step 5: texture on, and out as a rigged GLB for retarget_unit_clips.py."""
import bpy,sys
D=sys.argv[-1]; bpy.ops.wm.open_mainfile(filepath=D+'/low.blend')
for o in list(bpy.data.objects):
    if o.type not in('MESH','ARMATURE'): bpy.data.objects.remove(o)
for me in bpy.data.meshes:
    for a in list(me.color_attributes): me.color_attributes.remove(a)
o=next(o for o in bpy.data.objects if o.type=='MESH')
im=bpy.data.images.load(D+'/albedo.png'); mt=bpy.data.materials.new('warrior'); mt.use_nodes=True
b=next(n for n in mt.node_tree.nodes if n.type=='BSDF_PRINCIPLED'); t=mt.node_tree.nodes.new('ShaderNodeTexImage'); t.image=im
mt.node_tree.links.new(t.outputs[0],b.inputs['Base Color']); o.data.materials.clear(); o.data.materials.append(mt)
bpy.ops.export_scene.gltf(filepath=D+'/rigged.glb',export_format='GLB',export_yup=True)
