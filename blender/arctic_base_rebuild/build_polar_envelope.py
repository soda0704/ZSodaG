"""Build the polar station as a continuous, open-bottom envelope in Blender.
Run in the project directory (or pass the project Path as ROOT via Blender MCP).
"""
import json
import math
from pathlib import Path
import bpy
import bmesh
from mathutils import Vector
from mathutils.bvhtree import BVHTree

ROOT = Path(globals().get("ROOT", Path.cwd()))
OUT = ROOT / "assets/models/architecture/arctic_base_rebuild"
SOURCE = ROOT / "blender/arctic_base_rebuild/arctic_base_rebuild.blend"
ref = json.loads((ROOT / "blender/arctic_base_exterior_shell/reference_measurements.json").read_text())
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene
scene.unit_settings.system = 'METRIC'
# These fitted attachments belong to the doors and radio system.
fixtures = ["Antenna_CentralLattice", "Antenna_Footings", "Antenna_ScienceMast",
            "Entry_Identification"]
with bpy.data.libraries.load(str(SOURCE)) as (src, dst):
    dst.objects = fixtures[:]
for obj in dst.objects:
    scene.collection.objects.link(obj)
    obj.hide_set(False)
    obj.hide_render = False

def material(name, color, metallic, roughness, glow=0):
    m = bpy.data.materials.new(name)
    m.diffuse_color = (*color, 1)
    m.use_nodes = True
    p = m.node_tree.nodes.get("Principled BSDF")
    for key, value in [("Base Color", (*color, 1)), ("Metallic", metallic),
                       ("Roughness", roughness), ("Emission Color", (*color, 1)), ("Emission Strength", glow)]:
        p.inputs[key].default_value = value
    return m

mats = [material("Polar enamel", (.60,.66,.68), .26,.55),
        material("Standing seam graphite", (.075,.105,.135), .62,.43),
        material("Folded zinc", (.32,.38,.40), .68,.43),
        material("Plinth and gaskets", (.047,.058,.068), .38,.68),
        material("Amber insulated glazing", (.85,.35,.08), .35,.23,.55),
        material("Oxide orange", (.63,.17,.045), .3,.62)]
def coord(p):
    x,y,z = p
    return Vector((x,-z,y))

class Surface:
    def __init__(self):
        self.vertices, self.faces, self.indices, self.lookup = [], [], [], {}
    def face(self, points, slot, normal):
        pts = [coord(p) for p in points]
        if (pts[1]-pts[0]).cross(pts[2]-pts[0]).dot(coord(normal)) < 0:
            pts.reverse()
        indices = []
        for p in pts:
            key = tuple(round(v,5) for v in p)
            if key not in self.lookup:
                self.lookup[key] = len(self.vertices)
                self.vertices.append(key)
            indices.append(self.lookup[key])
        self.faces.append(indices)
        self.indices.append(slot)
    def mesh(self, name):
        mesh = bpy.data.meshes.new(name)
        mesh.from_pydata(self.vertices, [], self.faces)
        mesh.update()
        obj = bpy.data.objects.new(name,mesh)
        scene.collection.objects.link(obj)
        for m in mats: mesh.materials.append(m)
        for f,slot in zip(mesh.polygons,self.indices): f.material_index = slot
        return obj

skin = Surface()
trim = Surface()
half, shoulder, eave = 10.6, 4.4, 6.4
base_y = -.34
rows = [base_y,.55,2.1,3.15,3.70,4.8,eave]
openings = [(-5.31,.31,3.70),(2.08,3.92,3.15)]
across = sorted({round(half*i/64,6) for i in range(-64,65)} |
                {v for a,b,h in openings for v in (a,b,-a,-b)})
def arch(t):
    return eave + 1.75*(1-(t/half)**2)
def prism(surface, points, offset, slot):
    pts = list(map(Vector,points))
    n = Vector(offset)
    surface.face(pts,slot,-n)
    surface.face([p+n for p in pts],slot,n)
    for i,a in enumerate(pts):
        b = pts[(i+1)%len(pts)]
        outward = (a+b)/2-sum(pts,Vector())/len(pts)
        surface.face([a,b,b+n,a+n],slot,outward)

for axis,sgn,length in [('x',-1,38.55),('x',1,35.95),('z',-1,27.95),('z',1,27.95)]:
    def p(r,t,y):
        return Vector((sgn*r,y,t) if axis=='x' else (t,y,sgn*r))
    up = Vector((0,1,0))
    def ring(t,r,y):
        # Flatten square corners progressively into the eight facets of the cap.
        u,v = r,r*t/half
        scale = (1 + abs(t/half)**12)**(-1/12)
        return p(u*scale,v*scale,y)
    for a,b in zip(across,across[1:]):
        levels = [[p(half,t,arch(t)) for t in (a,b)]]
        for r,y in [(9.75,8.85),(9.75,9.12),(7.7,10.25)]:
            levels.append([ring(t,r,y) for t in (a,b)])
        for k,(lo,hi) in enumerate(zip(levels,levels[1:])):
            skin.face([*lo,*reversed(hi)], 0 if k==1 else 1, p(1,0,1))
        skin.face([*levels[-1],Vector((0,10.25,0))],1,up)
        for start,end in [(half,half+shoulder),(half+shoulder,length)]:
            skin.face([p(start,a,arch(a)),p(end,a,arch(a)),p(end,b,arch(b)),p(start,b,arch(b))],1,up)
        heights = rows + [None]
        for y,Y in zip(heights,heights[1:]):
            if Y is None and (a==-half or b==half):
                points = [p(length,a,y),p(length,b,y),p(length,b,arch(b)),p(length,a,arch(a))]
                points=list(dict.fromkeys(tuple(v) for v in points))
            else:
                points=[p(length,a,y),p(length,b,y),p(length,b,arch(b) if Y is None else Y),p(length,a,arch(a) if Y is None else Y)]
            if axis=='x' and sgn==-1 and any(lo<(a+b)/2<hi and y<h for lo,hi,h in openings): continue
            skin.face(points,3 if y==base_y else 0,p(1,0,0))
    # Shallow standing seams and wider ribs terminate flush with the exterior wall.
    count = max(3,round((length-half)/2))
    for j in range(1,count+1):
        radius=half+(length-half)*j/count-.14
        major = j==count or j%4==0
        w=.20 if major else .037
        rise=.105 if major else .045
        for a,b in zip(across,across[1:]):
            trim.face([p(radius-w,a,arch(a)+rise),p(radius+w,a,arch(a)+rise),p(radius+w,b,arch(b)+rise),p(radius-w,b,arch(b)+rise)],2 if major else 1,up)
            for offset in (-w,w):
                trim.face([p(radius+offset,a,arch(a)),p(radius+offset,b,arch(b)),p(radius+offset,b,arch(b)+rise),p(radius+offset,a,arch(a)+rise)],2 if major else 1,p(1 if offset>0 else -1,0,0))
        if major and radius>half+shoulder:
            for side in (-1,1):
                prism(trim,[p(radius-w,side*half,.02),p(radius+w,side*half,.02),p(radius+w,side*half,eave+.105),p(radius-w,side*half,eave+.105)],p(0,side*.11,0),2)
    # Wind hood with a louvred inlet on a flashed curb at the ridge.
    station = (length+half)/2 + (3 if axis=='z' and sgn<0 else 0)
    def box(r,R,t,T,y,Y,slot):
        prism(trim,[p(r,t,y),p(R,t,y),p(R,T,y),p(r,T,y)],up*(Y-y),slot)
    box(station-1.10,station+1.10,-.82,.82,8.13,8.28,2)
    box(station-.98,station+.98,-.70,.70,8.28,8.82,3)
    for j in range(3):
        box(station-.98,station+.98,-.74,.74,8.34+j*.15,8.39+j*.15,2)
    box(station-1.1,station+1.1,-.82,.82,8.80,8.90,1)
    for side in (-1,1):
        for y,Y in zip(rows,rows[1:]):
            skin.face([p(half+shoulder,side*half,y),p(length,side*half,y),p(length,side*half,Y),p(half+shoulder,side*half,Y)],3 if y==base_y else 0,p(0,side,0))
        # Thin horizontal folded panel joints on the exposed side walls.
        for y in (.55,2.1,4.8):
            prism(trim,[p(half+shoulder,side*half,y),p(length,side*half,y),p(length,side*half,y+.035),p(half+shoulder,side*half,y+.035)],p(0,side*.028,0),2)
        for row,(y,Y) in enumerate([(.59,2.07),(2.14,4.76),(4.85,6.37)]):
            t=half+shoulder+(.9 if row%2 else 2.8)
            while t<length-.2:
                prism(trim,[p(t,side*half,y),p(t+.032,side*half,y),p(t+.032,side*half,Y),p(t,side*half,Y)],p(0,side*.018,0),2)
                t+=3.8
for sx in (-1,1):
    for sz in (-1,1):
        a,b = Vector((sx*(half+shoulder),0,sz*half)),Vector((sx*half,0,sz*(half+shoulder)))
        corner=Vector((sx*half,0,sz*half))
        n=Vector((sx,0,sz)).normalized()
        def at(t,y,offset=0):
            return a.lerp(b,t)+Vector((0,y,0))+n*offset
        skin.face([at(0,eave),at(1,eave),corner+Vector((0,eave,0))],1,(0,1,0))
        for y,Y in zip(rows,rows[1:]):
            skin.face([at(0,y),at(1,y),at(1,Y),at(0,Y)],3 if y==base_y else 0,n)
        def inset(lo,hi,y,Y,offset,depth,slot):
            prism(trim,[at(lo,y,offset),at(hi,y,offset),at(hi,Y,offset),at(lo,Y,offset)],n*depth,slot)
        inset(.11,.89,4.0,5.08,0,.085,3)
        for j in range(3):
            lo=.13+j*.25
            inset(lo,lo+.233,4.11,4.97,.085,.014,4)
        inset(.60,.84,.42,2.13,0,.065,2)
        inset(.62,.82,.48,2.07,.065,.025,1)

# Formed U-shaped portals. Each station is a rounded rectangle in the YZ plane.
# Sweeping the aperture to the actual catalog frame hides the raw wall opening.
portals = Surface()
hood = Surface()
def arch_path(cx, lo, hi, top, radius, foot):
    path=[Vector((cx,foot,lo))]
    for center,angles in [(lo+radius,range(180,89,-3)),(hi-radius,range(90,-1,-3))]:
        for deg in angles:
            angle=math.radians(deg)
            path.append(Vector((cx,top-radius+radius*math.sin(angle),center+radius*math.cos(angle))))
    path.append(Vector((cx,foot,hi)))
    return path

def band(surface,a,b,slot):
    for i in range(len(a)-1):
        pts=[a[i],a[i+1],b[i+1],b[i]]
        # All stations follow the same ordered U. Preserve its winding at rolled edges.
        normal=(pts[1]-pts[0]).cross(pts[2]-pts[0])
        if normal.length_squared>1e-12: surface.face(pts,slot,normal)

for lo,hi,top,front,radius in [(-5.31,.31,3.70,-39.50,.50),(2.08,3.92,3.15,-39.80,.36)]:
    # Front lip rolls through a graphite gasket, orange band, brushed rim and pale outer return.
    # Wider exterior mouth and tapered cheeks keep the hardware and handles accessible.
    profiles=[(-38.16,-.015,.00,.035,3),(-38.35,-.015,.00,.045,3),
              (-38.64,.015,.05,.16,2),(front+.08,.09,.13,radius,1),
              (front,.12,.16,radius+.03,3),(front-.04,.16,.20,radius+.07,5),
              (front-.055,.30,.34,radius+.21,5),(front+.015,.37,.41,radius+.28,2),
              (front+.15,.42,.46,radius+.33,0),(-38.50,.43,.47,.12,0)]
    paths=[arch_path(x,lo-spread,hi+spread,top+lift,r,-.28) for x,spread,lift,r,slot in profiles]
    for i in range(len(paths)-1):
        # reverse the surface order for the public (outer) face
        band(portals,paths[i],paths[i+1],profiles[i+1][-1])
    # End caps are buried below the entrance grade.
    for end in (0,-1):
        pts=[path[end] for path in paths]
        portals.face(pts,3,(0,-1,0))
    # A thin dark backing collar tightly laps both the fitted frame and the wall.
    back=arch_path(-38.18,lo-.42,hi+.42,top+.46,.12,-.28)
    band(portals,back,paths[0],3)
    band(portals,paths[-1],back,0)

# Cantilevered curved rain shield above the pedestrian door, with a folded drip edge.
def canopy_point(x,t,depth):
    return Vector((x,3.98+(.49-depth)*math.sin(t)+.10*(x+40.13),3-(1.48-depth)*math.cos(t)))
for x,X,depth,slot in [(-40.16,-40.06,.09,1),(-40.06,-38.48,.055,2)]:
    for j in range(72):
        a,b=math.pi*j/72,math.pi*(j+1)/72
        out=(0,math.sin((a+b)/2),-math.cos((a+b)/2))
        for d,normal in [(0,out),(depth,-Vector(out))]:
            hood.face([canopy_point(x,a,d),canopy_point(X,a,d),canopy_point(X,b,d),canopy_point(x,b,d)],slot,normal)
        for end,d0,d1,normal in [(x,0 if x< -40.10 else depth,depth,(-1,0,0)),(X,.055 if X< -40 else 0,depth,(1,0,0))]:
            if abs(d1-d0)>.001:
                hood.face([canopy_point(end,a,d0),canopy_point(end,b,d0),canopy_point(end,b,d1),canopy_point(end,a,d1)],slot,normal)
    for t in (0,math.pi):
        hood.face([canopy_point(x,t,0),canopy_point(X,t,0),canopy_point(X,t,depth),canopy_point(x,t,depth)],slot,(0,-1,0))

# Each distal facade corresponds to the functions of the rooms behind it.
def panel(surface,origin,horizontal,normal,u,U,y,Y,offset,depth,slot):
    def corner(t,h):
        return origin+horizontal*t+Vector((0,h,0))+normal*offset
    prism(surface,[corner(u,y),corner(U,y),corner(U,Y),corner(u,Y)],normal*depth,slot)

for direction,length in [('east',35.95),('north',27.95),('south',27.95)]:
    n={'east':Vector((1,0,0)),'north':Vector((0,0,-1)),'south':Vector((0,0,1))}[direction]
    h=Vector((-n.z,0,n.x))
    def plate(u,U,y,Y,offset,depth,slot):
        panel(trim,n*length,h,n,u,U,y,Y,offset,depth,slot)
    if direction=='east':
        # Recessed ribbon of warm insulated glazing with a deep weather visor.
        plate(-6.1,4.7,2.4,4.05,0,.13,3)
        for j in range(6):
            u=-5.95+1.76*j
            plate(u,u+1.62,2.55,3.88,.13,.025,4)
        plate(-6.3,4.9,4.05,4.17,0,.58,2)
    elif direction=='south':
        # Two separate replaceable air-handling cassettes on the generator wing.
        for center in (-4.2,2.5):
            plate(center-2.15,center+2.15,1.1,4.65,0,.22,2)
            plate(center-2.02,center+2.02,1.25,4.50,.22,.04,3)
            for j in range(10):
                height=1.38+j*.31
                plate(center-1.95,center+1.95,height,height+.09,.26,.18,2)
    else:
        # Bank of individual instrument cabinets, with different-width service covers.
        for u,w in [(-5.8,2.2),(-2.95,3.5),(1.2,1.55)]:
            plate(u,u+w,1.65,4.3,0,.17,3)
            plate(u+.08,u+w-.08,1.74,4.2,.17,.12,2)
            plate(u+.22,u+.31,2.5,3.03,.29,.08,1)
        plate(-6.15,3.12,4.32,4.47,0,.63,1)
hull=skin.mesh("Polar_Envelope")
# The only free edges before thickening must belong to the lower hem or a real doorway.
bm=bmesh.new()
bm.from_mesh(hull.data)
for e in bm.edges:
    if e.is_manifold: continue
    (x,y,z),(X,Y,Z)=[v.co for v in e.verts]
    hem=max(z,Z)<base_y+.001
    door=abs(x+38.55)<.001 and abs(X+38.55)<.001 and any(
        lo-.001<=-y<=hi+.001 and lo-.001<=-Y<=hi+.001 and max(z,Z)<=h+.001 for lo,hi,h in openings)
    assert e.is_boundary and (hem or door), [tuple(v.co) for v in e.verts]
bm.free()
bpy.context.view_layer.objects.active=hull
mod=hull.modifiers.new("Insulated skin 120 mm","SOLIDIFY")
mod.thickness=.12
mod.offset=-1
mod.use_even_offset=True
bpy.context.view_layer.update()
evaluated=hull.evaluated_get(bpy.context.evaluated_depsgraph_get())
thick=bpy.data.meshes.new_from_object(evaluated)
hull.modifiers.clear()
hull.data=thick
bm=bmesh.new()
bm.from_mesh(hull.data)
assert all(e.is_manifold and e.is_contiguous for e in bm.edges), "non-manifold skin or winding"
bm.free()
details=trim.mesh("Ribs_Flashings_and_Bays")
portal_obj=portals.mesh("Fitted_Entrance_Reveals")
hood_obj=hood.mesh("Entrance_Weather_Hood")
for obj in [hull,details,portal_obj,hood_obj]:
    mesh=obj.data
    uv=mesh.uv_layers.new(name="Metre projection")
    for face in mesh.polygons:
        axes=sorted(range(3),key=lambda i:abs(face.normal[i]))[:2]
        for i in face.loop_indices:
            co=mesh.vertices[mesh.loops[i].vertex_index].co
            uv.data[i].uv=[co[k]*.35 for k in sorted(axes)]
    tree=BVHTree.FromObject(obj,bpy.context.evaluated_depsgraph_get())
    for bounds in list(ref['modules'].values())+ref['connectors']+list(ref['visual_art_bounds'].values()):
        lo,hi=bounds['min'],bounds['max']
        corners=[coord([hi[k] if mask&(1<<k) else lo[k] for k in range(3)]) for mask in range(8)]
        box=BVHTree.FromPolygons(corners,[(0,1,3,2),(4,6,7,5),(0,4,5,1),(2,3,7,6),(0,2,6,4),(1,5,7,3)])
        assert not tree.overlap(box), (obj.name,bounds)
        for v in mesh.vertices:
            x,z,y=v.co
            assert not all(a < c < b for a,c,b in zip(lo,(x,y,-z),hi)), (obj.name,bounds)
# Godot's concave collision follows the very same triangulated thin wall.
mesh=hull.data
mesh.calc_loop_triangles()
bpy.context.preferences.filepaths.save_version=0
# Preserve the independent animated shutter source without exporting it as shell geometry.
with bpy.data.libraries.load(str(SOURCE)) as (src,dst):
    dst.objects=[name for name in src.objects if name=="Garage_Insulated_Shutter"]
for gate in dst.objects:
    gate.use_fake_user=True
bpy.data.orphans_purge(do_recursive=True)
for image in bpy.data.images:
    image.name = "_".join(image.name.lower().split())
staging = SOURCE.with_name("polar_envelope.build.blend")
bpy.ops.wm.save_as_mainfile(filepath=str(staging), copy=True)
staging.replace(SOURCE)
with bpy.context.temp_override(window=bpy.context.window_manager.windows[0]):
    bpy.ops.export_scene.gltf(filepath=str(OUT/'arctic_base_rebuild.glb'),export_format='GLB',use_active_scene=True,export_yup=True)
print("Verified continuous joints, manifold thickness, clear module and connector volumes.",len(mesh.loop_triangles),"collision triangles.")
