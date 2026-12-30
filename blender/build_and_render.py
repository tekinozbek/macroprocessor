"""Build the Macroprocessor 3D model and render Factorio sprite layers.

Run headless:
  blender -b --factory-startup -P blender/build_and_render.py -- [--samples N] [--out DIR] [--no-render]

Units: 1 Blender unit = 1 Factorio tile. +X = east, +Y = north, +Z = up.
Camera: orthographic, looking north, tilted 45 degrees down (Factorio's projection).
Renders at SS x 64 px per tile; compose.py downsamples to 64 px/tile (hr, scale = 0.5).

Passes per direction (N, E, S, W):
  body    - the entity, screen off
  shadow  - shadow catcher only (entity invisible to camera but casting)
  glow    - lit screen and nixie tubes, everything else as holdout (draw_as_glow layer)
  led     - activity LED only, everything else holdout
Plus an icon render and blender/out/meta.json (post positions for wire connection points).
"""
import bpy, bmesh, math, json, os, sys
from mathutils import Vector, Matrix, Euler

argv = sys.argv[sys.argv.index("--") + 1:] if "--" in sys.argv else []
def arg(name, default):
    return argv[argv.index(name) + 1] if name in argv else default

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = arg("--out", os.path.join(HERE, "out"))
SAMPLES = int(arg("--samples", "256"))
RENDER = "--no-render" not in argv
SS = 2                      # supersampling factor
PX_PER_TILE = 64 * SS
FRAME_W, FRAME_H = 3.5, 3.0  # render frame, tiles
CAM_TARGET = Vector((0.1, 0.0, 0.35))
SUN_DIR = Vector((0.9, -0.40, -0.75)).normalized()  # direction light travels (from NW, high)
os.makedirs(OUT, exist_ok=True)

# ---------------------------------------------------------------- scene reset
bpy.ops.wm.read_factory_settings(use_empty=True)
scene = bpy.context.scene

# ---------------------------------------------------------------- materials
def mat_principled(name, color, metallic=0.0, rough=0.5, emission=None, strength=0.0):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    p = m.node_tree.nodes["Principled BSDF"]
    p.inputs["Base Color"].default_value = (*color, 1)
    p.inputs["Metallic"].default_value = metallic
    p.inputs["Roughness"].default_value = rough
    if emission:
        p.inputs["Emission Color"].default_value = (*emission, 1)
        p.inputs["Emission Strength"].default_value = strength
    return m

def mat_rusty(name, steel, rust, rust_amount=0.5, scale=9.0, metallic=0.75, rough=0.55,
              dirt=0.55, wear=0.8, bump=0.25):
    """Weathered steel: streaky rust, dark rust pits, dirt patches, crevice grime (AO),
    worn bright edges (Bevel node) and a fine surface bump."""
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    nt = m.node_tree
    N, L = nt.nodes, nt.links
    p = N["Principled BSDF"]
    tc = N.new("ShaderNodeTexCoord")

    def noise(sc, stretch=(1, 1, 1), detail=8.0, rough_=0.6):
        mp = N.new("ShaderNodeMapping"); mp.inputs["Scale"].default_value = stretch
        L.new(tc.outputs["Object"], mp.inputs["Vector"])
        n = N.new("ShaderNodeTexNoise")
        n.inputs["Scale"].default_value = sc
        n.inputs["Detail"].default_value = detail
        n.inputs["Roughness"].default_value = rough_
        L.new(mp.outputs["Vector"], n.inputs["Vector"])
        return n

    def ramp(src, lo, hi):
        r = N.new("ShaderNodeMapRange")
        r.inputs["From Min"].default_value = lo; r.inputs["From Max"].default_value = hi
        L.new(src, r.inputs["Value"])
        return r.outputs["Result"]

    def mix(a, b, fac, blend="MIX"):
        mx = N.new("ShaderNodeMix"); mx.data_type = "RGBA"; mx.blend_type = blend
        for inp, v in ((mx.inputs[6], a), (mx.inputs[7], b)):
            if isinstance(v, tuple): inp.default_value = (*v, 1)
            else: L.new(v, inp)
        if isinstance(fac, float): mx.inputs["Factor"].default_value = fac
        else: L.new(fac, mx.inputs["Factor"])
        return mx.outputs[2]

    def math(op, a, b):
        mt = N.new("ShaderNodeMath"); mt.operation = op
        for i, v in enumerate((a, b)):
            if isinstance(v, float): mt.inputs[i].default_value = v
            else: L.new(v, mt.inputs[i])
        return mt.outputs[0]

    # rust: vertical streaks + blotches
    streak = noise(scale, (1.0, 1.0, 0.15))
    blot = noise(scale * 0.6)
    rmask = math("MAXIMUM", ramp(streak.outputs["Fac"], 0.62 - 0.2 * rust_amount, 0.72 - 0.2 * rust_amount),
                 ramp(blot.outputs["Fac"], 0.66 - 0.2 * rust_amount, 0.74 - 0.2 * rust_amount))
    rust_var = noise(scale * 6)
    rust_col = mix(rust, (rust[0] * 0.45, rust[1] * 0.4, rust[2] * 0.4), rust_var.outputs["Fac"])
    col = mix(steel, rust_col, rmask)
    # mottled steel tone
    mott = noise(scale * 4)
    col = mix(col, mott.outputs["Color"], 0.4, "OVERLAY")
    # dirt patches
    dn = noise(scale * 0.35, detail=4.0)
    col = mix(col, (0.10, 0.085, 0.07), math("MULTIPLY", ramp(dn.outputs["Fac"], 0.45, 0.65), dirt), "MIX")
    # crevice grime
    ao = N.new("ShaderNodeAmbientOcclusion"); ao.samples = 12; ao.inputs["Distance"].default_value = 0.1
    col = mix(col, (0.06, 0.05, 0.04), math("MULTIPLY", math("SUBTRACT", 1.0, ao.outputs["AO"]), 0.9))
    # worn edges: where the bevelled normal departs from the true normal
    bev = N.new("ShaderNodeBevel"); bev.inputs["Radius"].default_value = 0.012; bev.samples = 8
    geo = N.new("ShaderNodeNewGeometry")
    dot = N.new("ShaderNodeVectorMath"); dot.operation = "DOT_PRODUCT"
    L.new(bev.outputs["Normal"], dot.inputs[0]); L.new(geo.outputs["Normal"], dot.inputs[1])
    edge = ramp(math("SUBTRACT", 1.0, dot.outputs["Value"]), 0.01, 0.12)
    en = noise(scale * 8)
    edge = math("MULTIPLY", edge, ramp(en.outputs["Fac"], 0.35, 0.6))
    edge = math("MULTIPLY", edge, wear)
    col = mix(col, (min(1, steel[0] * 1.9 + 0.12), min(1, steel[1] * 1.9 + 0.12), min(1, steel[2] * 1.9 + 0.12)), edge)
    L.new(col, p.inputs["Base Color"])
    mm = N.new("ShaderNodeMapRange"); mm.inputs["To Min"].default_value = metallic; mm.inputs["To Max"].default_value = 0.05
    L.new(rmask, mm.inputs["Value"]); L.new(mm.outputs["Result"], p.inputs["Metallic"])
    rr = N.new("ShaderNodeMapRange"); rr.inputs["To Min"].default_value = rough; rr.inputs["To Max"].default_value = 0.9
    L.new(rmask, rr.inputs["Value"]); L.new(rr.outputs["Result"], p.inputs["Roughness"])
    # surface bump: pitting
    bn = noise(scale * 14, detail=10.0, rough_=0.7)
    bp_ = N.new("ShaderNodeBump"); bp_.inputs["Strength"].default_value = bump; bp_.inputs["Distance"].default_value = 0.004
    L.new(bn.outputs["Fac"], bp_.inputs["Height"])
    L.new(bev.outputs["Normal"], bp_.inputs["Normal"])
    L.new(bp_.outputs["Normal"], p.inputs["Normal"])
    return m

M = {
    "steel": mat_rusty("steel", (0.24, 0.25, 0.26), (0.24, 0.09, 0.03), 1.0, scale=12, dirt=0.85),
    "dark": mat_rusty("dark_steel", (0.08, 0.085, 0.09), (0.16, 0.07, 0.03), 0.55, metallic=0.6, wear=1.0),
    "panel": mat_rusty("panel", (0.33, 0.33, 0.32), (0.26, 0.10, 0.035), 0.8, scale=16, dirt=0.8),
    "pcb": mat_principled("pcb", (0.03, 0.20, 0.06), 0.0, 0.35),
    "chip": mat_principled("chip", (0.025, 0.025, 0.03), 0.0, 0.3),
    "gold": mat_principled("gold", (0.80, 0.60, 0.25), 1.0, 0.3),
    "copper": mat_rusty("copper", (0.62, 0.30, 0.15), (0.16, 0.30, 0.24), 0.35, scale=20, metallic=1.0, rough=0.4, dirt=0.4),
    "alu": mat_rusty("alu", (0.45, 0.46, 0.48), (0.22, 0.12, 0.06), 0.3, scale=18, metallic=0.9, rough=0.4, dirt=0.5),
    "glass": mat_principled("glass", (0.01, 0.035, 0.02), 0.0, 0.08),
    "ceramic": mat_rusty("ceramic", (0.70, 0.67, 0.60), (0.30, 0.20, 0.12), 0.2, scale=25, metallic=0.0, rough=0.3, wear=0.0, bump=0.05),
    "red": mat_principled("red", (0.6, 0.04, 0.03), 0.3, 0.4),
    "green": mat_principled("green", (0.06, 0.45, 0.06), 0.3, 0.4),
    "key": mat_principled("key", (0.07, 0.07, 0.075), 0.0, 0.45),
    "tube": mat_principled("tube_glass", (0.9, 0.8, 0.6), 0.0, 0.05),
    "led_off": mat_principled("led_off", (0.02, 0.12, 0.03), 0.0, 0.2),
    # glow-pass materials
    "screen_glow": mat_principled("screen_glow", (0, 0, 0), 0, 1, (0.015, 0.13, 0.05), 0.55),
    "text_glow": mat_principled("text_glow", (0, 0, 0), 0, 1, (0.30, 1.0, 0.42), 0.7),
    "nixie_glow": mat_principled("nixie_glow", (0, 0, 0), 0, 1, (1.0, 0.5, 0.15), 1.4),
    "led_glow": mat_principled("led_glow", (0, 0, 0), 0, 1, (0.25, 1.0, 0.25), 1.3),
    "led_orange": mat_principled("led_orange", (0, 0, 0), 0, 1, (1.0, 0.30, 0.06), 1.3),
    "text_dim": mat_principled("text_dim", (0, 0, 0), 0, 1, (0.08, 0.45, 0.16), 1.0),
    "rubber": mat_principled("rubber", (0.03, 0.03, 0.035), 0.0, 0.6),
    "paint": mat_rusty("paint", (0.78, 0.55, 0.06), (0.25, 0.10, 0.03), 0.35, scale=22, metallic=0.0, rough=0.6, dirt=0.35, wear=0.0, bump=0.05),
    "led_g_off": mat_principled("led_g_off", (0.06, 0.30, 0.06), 0.0, 0.08),
    "led_o_off": mat_principled("led_o_off", (0.35, 0.10, 0.02), 0.0, 0.08),
    "catcher": mat_principled("catcher", (0.5, 0.5, 0.5), 0, 1),
}

M["tube"].node_tree.nodes["Principled BSDF"].inputs["Transmission Weight"].default_value = 1.0

# ---------------------------------------------------------------- helpers
def link(obj, parent=None):
    scene.collection.objects.link(obj)
    if parent:
        obj.parent = parent
    return obj

def box(name, size, loc, mat, parent=None, bevel=0.012, rot=(0, 0, 0)):
    me = bpy.data.meshes.new(name)
    bm = bmesh.new()
    bmesh.ops.create_cube(bm, size=1.0)
    bmesh.ops.scale(bm, vec=Vector(size), verts=bm.verts)
    bm.to_mesh(me); bm.free()
    o = link(bpy.data.objects.new(name, me), parent)
    o.location = loc
    o.rotation_euler = rot
    o.data.materials.append(M[mat] if isinstance(mat, str) else mat)
    if bevel:
        b = o.modifiers.new("bevel", "BEVEL")
        b.width = bevel
        b.segments = 2
        b.limit_method = "ANGLE"
    return o

def cyl(name, r, h, loc, mat, parent=None, rot=(0, 0, 0), verts=24, bevel=0.0):
    me = bpy.data.meshes.new(name)
    bm = bmesh.new()
    bmesh.ops.create_cone(bm, cap_ends=True, segments=verts, radius1=r, radius2=r, depth=h)
    bm.to_mesh(me); bm.free()
    for f in me.polygons:
        f.use_smooth = True
    o = link(bpy.data.objects.new(name, me), parent)
    o.location = loc
    o.rotation_euler = rot
    o.data.materials.append(M[mat])
    if bevel:
        b = o.modifiers.new("bevel", "BEVEL"); b.width = bevel; b.segments = 2; b.limit_method = "ANGLE"
    return o

def cable(name, pts, r, mat, parent=None):
    cu = bpy.data.curves.new(name, "CURVE")
    cu.dimensions = "3D"
    cu.bevel_depth = r
    cu.bevel_resolution = 3
    sp = cu.splines.new("BEZIER")
    sp.bezier_points.add(len(pts) - 1)
    for bp, p in zip(sp.bezier_points, pts):
        bp.co = p
        bp.handle_left_type = bp.handle_right_type = "AUTO"
    o = link(bpy.data.objects.new(name, cu), parent)
    o.data.materials.append(M[mat])
    return o

def empty(name, parent=None):
    return link(bpy.data.objects.new(name, None), parent)

# ---------------------------------------------------------------- model
# Modelled on thumbnail.webp: one chunky, heavily rusted steel terminal whose front face is a
# slanted CRT showing green code lines, a centred keyboard housing with a vent
# grille, status LEDs right of the screen, a cluttered top (chips with gold legs,
# vented box, capacitors, two nixie tubes, gear, finned heatsink, copper pipe loops, red/green
# wires), heatsink + small PCB + gears on the right flank, a junction box on the left edge and
# copper pipes bent down from the front into floor flanges, all on a dark base plate.
#
# The terminal ("Monitor" empty) always faces south (the camera) so it reads in every direction.
# The 1x2 "Chassis" (base plate + wire-terminal pods at both ends) turns with the entity:
# input pod on the south end, output pod on the north end, as vanilla. Painted arrows mark them:
# input arrows point in towards the terminal, output arrows point out.
chassis = empty("Chassis")
fixed = empty("Monitor")

def poly(name, verts, faces, mat, parent=None, bevel=0.015):
    me = bpy.data.meshes.new(name)
    me.from_pydata(verts, [], faces)
    me.update()
    o = link(bpy.data.objects.new(name, me), parent)
    o.data.materials.append(M[mat])
    if bevel:
        b = o.modifiers.new("bevel", "BEVEL"); b.width = bevel; b.segments = 2; b.limit_method = "ANGLE"
    return o

def wedge(name, x0, x1, yb_front, yt_front, y_back, z0, z1, mat, parent, bevel=0.02):
    """Box whose front (-y) face leans back: front edge at yb_front on the bottom, yt_front on top."""
    v = [(x0, yb_front, z0), (x1, yb_front, z0), (x1, y_back, z0), (x0, y_back, z0),
         (x0, yt_front, z1), (x1, yt_front, z1), (x1, y_back, z1), (x0, y_back, z1)]
    f = [(0, 3, 2, 1), (4, 5, 6, 7), (0, 1, 5, 4), (1, 2, 6, 5), (2, 3, 7, 6), (3, 0, 4, 7)]
    return poly(name, v, f, mat, parent, bevel)

def gear(name, r, teeth, th, loc, rot, mat, parent):
    me = bpy.data.meshes.new(name)
    bm = bmesh.new()
    pts = []
    n = teeth * 4
    for i in range(n):
        a = 2 * math.pi * i / n
        rr = r if (i % 4) in (0, 1) else r * 0.78
        pts.append((rr * math.cos(a), rr * math.sin(a)))
    bot = [bm.verts.new((x, y, -th / 2)) for x, y in pts]
    top = [bm.verts.new((x, y, th / 2)) for x, y in pts]
    bm.faces.new(bot[::-1]); bm.faces.new(top)
    for i in range(n):
        bm.faces.new((bot[i], bot[(i + 1) % n], top[(i + 1) % n], top[i]))
    bm.to_mesh(me); bm.free()
    o = link(bpy.data.objects.new(name, me), parent)
    o.location = loc; o.rotation_euler = rot
    o.data.materials.append(M[mat])
    cyl(name + "_hub", r * 0.3, th * 1.6, loc, "dark", parent, rot=rot, verts=12)
    return o

def rivets(prefix, pts, parent, normal_rot=(0, 0, 0), r=0.011):
    for i, p in enumerate(pts):
        cyl(f"{prefix}{i}", r, 0.01, p, "dark", parent, rot=normal_rot, verts=8)

X90 = (math.pi / 2, 0, 0)
Y90 = (0, math.pi / 2, 0)

def elbow_mesh(name, S, T1, T2, R, r, mat, parent, seg=8, ring=14):
    """90-degree pipe bend starting at S heading T1, ending heading T2."""
    C = S + T2 * R
    U = T1.cross(T2).normalized()
    bm = bmesh.new()
    rows = []
    for i in range(seg + 1):
        a = (math.pi / 2) * i / seg
        rad = -T2 * math.cos(a) + T1 * math.sin(a)
        ctr = C + rad * R
        rows.append([bm.verts.new(ctr + (U * math.cos(b) + rad * math.sin(b)) * r)
                     for b in (2 * math.pi * j / ring for j in range(ring))])
    for i in range(seg):
        for j in range(ring):
            bm.faces.new((rows[i][j], rows[i][(j + 1) % ring], rows[i + 1][(j + 1) % ring], rows[i + 1][j]))
    me = bpy.data.meshes.new(name)
    bm.to_mesh(me); bm.free()
    for f in me.polygons:
        f.use_smooth = True
    o = link(bpy.data.objects.new(name, me), parent)
    o.data.materials.append(M[mat])
    return o

def pipe(name, pts, r, mat, parent, R=0.055, collar_at=()):
    """Pipe through axis-aligned points, with proper 90-degree elbows at the corners."""
    P = [Vector(p) for p in pts]
    start = P[0]
    segs = []
    for i in range(1, len(P) - 1):
        t1 = (P[i] - P[i - 1]).normalized(); t2 = (P[i + 1] - P[i]).normalized()
        a = P[i] - t1 * R
        segs.append((start, a))
        elbow_mesh(f"{name}_e{i}", a, t1, t2, R, r, mat, parent)
        start = P[i] + t2 * R
    segs.append((start, P[-1]))
    for k, (a, b) in enumerate(segs):
        d = b - a
        if d.length < 1e-4:
            continue
        o = cyl(f"{name}_s{k}", r, d.length, (a + b) / 2, mat, parent, verts=16)
        o.rotation_euler = d.to_track_quat("Z", "Y").to_euler()
    for k, (pt, axis) in enumerate(collar_at):
        c = cyl(f"{name}_col{k}", r * 1.35, 0.022, pt, "dark", parent, verts=16, bevel=0.004)
        c.rotation_euler = Vector(axis).to_track_quat("Z", "Y").to_euler()

def sphere(name, r, loc, mat, parent):
    me = bpy.data.meshes.new(name)
    bm = bmesh.new()
    bmesh.ops.create_uvsphere(bm, u_segments=16, v_segments=10, radius=r)
    bm.to_mesh(me); bm.free()
    for f in me.polygons:
        f.use_smooth = True
    o = link(bpy.data.objects.new(name, me), parent)
    o.location = loc
    o.data.materials.append(M[mat])
    return o

def arrow(name, center, d, parent, plane="xy", size=1.0, mat="paint"):
    """Flat painted arrow. plane 'xy': on a top surface pointing along d*y.
    plane 'xz': on a face (normal along y), pointing along d*z."""
    cx, cy, cz = center
    L, W, T = 0.10 * size, 0.035 * size, 0.006
    h = 0.055 * size
    if plane == "xy":
        box(f"{name}_shaft", (W, L, T), (cx, cy - d * 0.02 * size, cz), mat, parent, 0.002)
        tx, ty = cx, cy + d * 0.05 * size
        for side in (-1, 1):
            box(f"{name}_head{side}", (h * 1.45, W, T), (tx + side * h / 2, ty - d * h / 2, cz), mat, parent, 0.002,
                rot=(0, 0, -side * d * math.pi / 4))
    else:
        box(f"{name}_shaft", (W, T, L), (cx, cy, cz - d * 0.02 * size), mat, parent, 0.002)
        tx, tz = cx, cz + d * 0.05 * size
        for side in (-1, 1):
            box(f"{name}_head{side}", (h * 1.45, T, W), (tx + side * h / 2, cy, tz - d * h / 2), mat, parent, 0.002,
                rot=(0, side * d * math.pi / 4, 0))

# --- chassis: base plate and wire-terminal pods (turn with direction)
BASE_H = 0.05
box("base", (1.0, 1.84, BASE_H), (0, 0, BASE_H / 2), "dark", chassis, 0.012)
for sx in (1, -1):
    for sy in (1, -1):
        cyl(f"base_bolt{sx}{sy}", 0.022, 0.02, (sx * 0.44, sy * 0.86, BASE_H + 0.008), "alu", chassis, verts=6)

POST_TOP = {}
POST_OBJS = {}
POD_Y = 0.73
for end, s in (("output", 1), ("input", -1)):
    y = s * POD_Y
    box(f"pod_{end}", (0.80, 0.30, 0.11), (0, y, BASE_H + 0.055), "steel", chassis, 0.02)
    box(f"pod_{end}_lip", (0.84, 0.05, 0.04), (0, y + s * 0.13, BASE_H + 0.02), "dark", chassis, 0.008)
    rivets(f"pod_{end}_rv", [(x, y + s * 0.11, BASE_H + 0.112) for x in (-0.34, 0.34)], chassis)
    arrow(f"pod_{end}_arrow", (0, y, BASE_H + 0.112), s if end == "output" else -s, chassis, size=1.5)
    # two variants: "low" posts on the pod, and "tall" posts on steel masts with a sign, used when
    # this end is at the back (north) so the terminal does not hide them
    for variant, mast in (("low", 0.0), ("tall", 0.48)):
        objs = POST_OBJS.setdefault((end, variant), [])
        n0 = len(scene.objects)
        for color, x in (("red", -0.22), ("green", 0.22)):
            z0 = BASE_H + 0.11 + mast
            if mast:
                box(f"mast_{end}_{color}", (0.06, 0.06, mast), (x, y, BASE_H + 0.11 + mast / 2), "dark", chassis, 0.008)
                box(f"mast_{end}_{color}_plate", (0.11, 0.11, 0.02), (x, y, z0 - 0.01), "steel", chassis, 0.005)
            for k in range(3):
                cyl(f"post_{end}_{variant}_{color}_ins{k}", 0.05 - k * 0.006, 0.034, (x, y, z0 + 0.018 + k * 0.036), "ceramic", chassis, bevel=0.008)
            cyl(f"post_{end}_{variant}_{color}_cap", 0.055, 0.05, (x, y, z0 + 0.14), color, chassis, bevel=0.01)
            cyl(f"post_{end}_{variant}_{color}_pin", 0.015, 0.045, (x, y, z0 + 0.185), "alu", chassis, verts=8)
            POST_TOP[(end, variant, color)] = Vector((x, y, z0 + 0.195))
            cable(f"cable_{end}_{variant}_{color}", [(x + 0.04 * (1 if x > 0 else -1), y, z0 + 0.09),
                                                     (x * 1.15, y - s * 0.05, z0 - mast * 0.5 + 0.03),
                                                     (x * 0.85, y - s * 0.22, BASE_H + 0.12)], 0.012, color, chassis)
        if mast:
            zc = BASE_H + 0.11 + mast - 0.075
            box(f"sign_{end}", (0.32, 0.02, 0.15), (0, y, zc), "dark", chassis, 0.006)
            arrow(f"sign_{end}_arrow", (0, y - s * 0.013, zc), 1 if end == "output" else -1, chassis, "xz", 1.1)
        objs.extend(list(scene.objects)[n0:])
# copper feed pipe on the west flank of the chassis, with flanges
cyl("chassis_pipe", 0.03, 1.2, (-0.47, 0, BASE_H + 0.04), "copper", chassis, rot=X90)
for y in (-0.45, 0.0, 0.45):
    cyl(f"chassis_flange{y}", 0.042, 0.03, (-0.47, y, BASE_H + 0.04), "dark", chassis, rot=X90, verts=12)

# --- terminal body (fixed, faces south). Sizes in tiles.
TX0, TX1 = -0.44, 0.44
T_BACK = 0.42
T_Z0, T_Z1 = BASE_H, 0.60
YB, YT = -0.38, -0.12           # front face: bottom edge / top edge (leans back)
wedge("t_body", TX0, TX1, YB, YT, T_BACK, T_Z0, T_Z1, "steel", fixed, 0.025)
box("t_skirt", (0.92, 0.82, 0.07), (0, 0.03, T_Z0 + 0.035), "dark", fixed, 0.012)
box("t_lid", (0.90, 0.56, 0.025), (0, 0.15, T_Z1 + 0.0125), "steel", fixed, 0.01)
lean = (YT - YB) / (T_Z1 - T_Z0)
def front_y(z):  # y of the front face at height z
    return YB + (z - T_Z0) * lean
def face_pt(x, z, out=0.0):  # point on the front face, pushed `out` along its normal
    c = 1 / math.sqrt(1 + lean * lean)
    return (x, front_y(z) - out * c, z + out * lean * c)
TILT = -math.atan(lean)                      # boxes lying in the face plane
FACE_ROT = (math.pi / 2 + TILT, 0, 0)        # cylinder axis along the face normal
rivets("t_fr", [face_pt(x, z, 0.004) for x in (-0.41, 0.41) for z in (0.14, 0.30, 0.46, 0.57)], fixed, FACE_ROT)
rivets("t_ft", [face_pt(x, 0.585, 0.004) for x in (-0.25, -0.08, 0.08, 0.25)], fixed, FACE_ROT)

# CRT: bezel, recessed glass, all on the slanted face
SCR_W, SCR_H = 0.54, 0.34
SCR_X = 0.0
SCR_Z = 0.39
fy = front_y(SCR_Z)
face_y = fy
box("bezel_outer", (SCR_W + 0.07, 0.03, SCR_H + 0.07), (SCR_X, fy - 0.01, SCR_Z), "panel", fixed, 0.02, rot=(TILT, 0, 0))
box("bezel_inner", (SCR_W + 0.02, 0.03, SCR_H + 0.02), (SCR_X, fy - 0.02, SCR_Z), "dark", fixed, 0.012, rot=(TILT, 0, 0))
box("screen", (SCR_W, 0.02, SCR_H), (SCR_X, fy - 0.026, SCR_Z), "glass", fixed, 0.03, rot=(TILT, 0, 0))
# screen glow content: phosphor fill and a code listing (no prompt glyphs)
GROT = (TILT, 0, 0)
gy = fy - 0.04
glow_objs = [box("screen_glow", (SCR_W - 0.02, 0.002, SCR_H - 0.02), (SCR_X, gy, SCR_Z), "screen_glow", fixed, 0, rot=GROT)]
def on_face(dx, dz, dy=0.0):
    """Point in the screen plane, offset dx (right) / dz (up the face) from the screen centre."""
    c = 1 / math.sqrt(1 + lean * lean)
    return (SCR_X + dx, gy - dy + dz * lean * c, SCR_Z + dz * c)
CODE = ((0.00, 0.30), (0.04, 0.22), (0.04, 0.36), (0.08, 0.18), (0.08, 0.28), (0.04, 0.14), (0.00, 0.26), (0.00, 0.10))
for i, (ind, w) in enumerate(CODE):
    dz = SCR_H / 2 - 0.035 - i * 0.037
    dx = -SCR_W / 2 + 0.04 + ind + w / 2
    glow_objs.append(box(f"code{i}", (w, 0.003, 0.013), on_face(dx, dz, 0.001), "text_glow", fixed, 0, rot=GROT))

# status LEDs: domed bulbs in bezel rings on a small plate right of the screen, a knob below
LEDS_GLOW = []
LX = 0.375
box("led_plate", (0.08, 0.012, 0.25), face_pt(LX, 0.36, 0.004), "dark", fixed, 0.006, rot=(TILT, 0, 0))
for i, (z, off, on) in enumerate(((0.44, "led_g_off", "led_glow"), (0.38, "led_g_off", "led_glow"), (0.32, "led_o_off", "led_orange"))):
    cyl(f"led_ring{i}", 0.022, 0.014, face_pt(LX, z, 0.012), "alu", fixed, rot=FACE_ROT, verts=16, bevel=0.003)
    sphere(f"led_body{i}", 0.014, face_pt(LX, z, 0.018), off, fixed)
    g = sphere(f"led_glow{i}", 0.0145, face_pt(LX, z, 0.018), on, fixed)
    (LEDS_GLOW if i == 0 else glow_objs).append(g)
led = bpy.data.objects["led_body0"]
led_glow = LEDS_GLOW[0]
cyl("knob0", 0.024, 0.03, face_pt(LX, 0.26, 0.015), "dark", fixed, rot=FACE_ROT, verts=16, bevel=0.005)

# keyboard housing, centred under the screen: keys on a sloped top, grille on its front
KX0, KX1 = -0.27, 0.27
KY0, KY1 = -0.56, YB + 0.02
box("kb_block", (KX1 - KX0, KY1 - KY0, 0.16), ((KX0 + KX1) / 2, (KY0 + KY1) / 2, T_Z0 + 0.08), "steel", fixed, 0.015)
wedge("kb_top", KX0 + 0.01, KX1 - 0.01, KY0 + 0.01, KY0 + 0.05, KY1, T_Z0 + 0.16, T_Z0 + 0.20, "dark", fixed, 0.006)
for r in range(4):
    for c in range(10):
        if r == 0 and 2 < c < 7:
            continue
        box(f"key{r}{c}", (0.034, 0.03, 0.014), (KX0 + 0.072 + c * 0.044, KY0 + 0.07 + r * 0.036, T_Z0 + 0.205 + r * 0.007), "key", fixed, 0.004)
box("spacebar", (0.16, 0.03, 0.014), (0.0, KY0 + 0.07, T_Z0 + 0.205), "key", fixed, 0.004)
box("key_green", (0.034, 0.03, 0.014), (KX0 + 0.468, KY0 + 0.106, T_Z0 + 0.214), "green", fixed, 0.004)
box("kb_grille", (0.30, 0.01, 0.09), (0.0, KY0 - 0.004, T_Z0 + 0.07), "dark", fixed, 0.004)
for i in range(8):
    box(f"kb_slat{i}", (0.012, 0.012, 0.08), (-0.119 + i * 0.034, KY0 - 0.01, T_Z0 + 0.07), "steel", fixed, 0.002)
rivets("kb_rv", [(x, KY0 - 0.006, z) for x in (KX0 + 0.03, KX1 - 0.03) for z in (T_Z0 + 0.03, T_Z0 + 0.13)], fixed, X90)

# copper pipes: out of the face either side of the keyboard, a proper 90-degree bend, down into a floor flange
for i, x in enumerate((-0.36, 0.36)):
    zs = 0.15
    yf = front_y(zs)
    yd = KY0 + 0.02
    pipe(f"fpipe{i}", [(x, yf + 0.02, zs), (x, yd, zs), (x, yd, BASE_H)], 0.03, "copper", fixed,
         collar_at=[((x, yf - 0.006, zs), (0, 1, 0))])
    cyl(f"fpipe_fl{i}", 0.05, 0.025, (x, yd, BASE_H + 0.012), "dark", fixed, verts=16, bevel=0.005)
    rivets(f"fpipe_fl_rv{i}", [(x + dx, yd + dy, BASE_H + 0.026) for dx, dy in ((0.035, 0), (-0.035, 0), (0, 0.035), (0, -0.035))], fixed, r=0.007)

# junction box on the front-left edge with wires
box("jbox", (0.04, 0.12, 0.14), (TX0 - 0.02, front_y(0.42) + 0.06, 0.42), "panel", fixed, 0.01)
cable("jbox_red", [(TX0 - 0.03, front_y(0.42) + 0.06, 0.36), (TX0 - 0.06, front_y(0.3), 0.22), (TX0 - 0.03, front_y(0.15) + 0.1, 0.12)], 0.01, "red", fixed)
cable("jbox_green", [(TX0 - 0.03, front_y(0.42) + 0.07, 0.48), (TX0 - 0.03, 0.05, T_Z1 + 0.02), (0.0, 0.16, T_Z1 + 0.04)], 0.01, "green", fixed)
cable("hose", [(TX0 - 0.01, 0.30, 0.50), (TX0 - 0.06, 0.33, 0.30), (TX0 - 0.03, 0.36, 0.08)], 0.022, "rubber", fixed)

# --- top clutter
TOP = T_Z1 + 0.025
box("top_pcb", (0.50, 0.30, 0.012), (-0.06, 0.04, TOP + 0.006), "pcb", fixed, 0.003)
for i, (x, y, w, d) in enumerate(((-0.16, 0.05, 0.14, 0.12), (0.06, -0.02, 0.10, 0.09), (0.10, 0.12, 0.11, 0.07))):
    box(f"chip{i}", (w, d, 0.022), (x, y, TOP + 0.023), "chip", fixed, 0.004)
    n = 5
    for k in range(n):
        for s in (1, -1):
            box(f"leg{i}{k}{s}", (0.006, 0.03, 0.006), (x - w / 2 + (k + 0.5) * w / n, y + s * (d / 2 + 0.012), TOP + 0.016), "gold", fixed, 0)
# vented box at the back centre
box("vent_box", (0.30, 0.20, 0.17), (-0.02, 0.31, TOP + 0.085), "steel", fixed, 0.015)
for i in range(5):
    box(f"vent_slot{i}", (0.18, 0.016, 0.006), (-0.02, 0.265 + i * 0.024, TOP + 0.172), "dark", fixed, 0)
rivets("vb_rv", [(x, 0.31 + y, TOP + 0.172) for x in (-0.15, 0.11) for y in (-0.06, 0.06)], fixed)
# copper pipes from the vent box sides, out over the back corners and down to the floor
for sx in (-1, 1):
    pipe(f"tpipe{sx}", [(sx * 0.13, 0.36, TOP + 0.075), (sx * 0.50, 0.36, TOP + 0.075), (sx * 0.50, 0.36, BASE_H)],
         0.026, "copper", fixed, collar_at=[((sx * 0.14, 0.36, TOP + 0.075), (1, 0, 0))])
    cyl(f"tpipe_fl{sx}", 0.045, 0.025, (sx * 0.50, 0.36, BASE_H + 0.012), "dark", fixed, verts=16, bevel=0.005)
# capacitors / canisters
for i, (x, y) in enumerate(((-0.385, -0.05), (-0.385, 0.05))):
    cyl(f"cap{i}", 0.04, 0.07, (x, y, TOP + 0.035), "alu", fixed, bevel=0.006)
    cyl(f"cap_top{i}", 0.03, 0.01, (x, y, TOP + 0.073), "dark", fixed, verts=16)
# nixie tubes back-left
nixie_glow = []
for i, (x, y) in enumerate(((-0.355, 0.27), (-0.265, 0.27))):
    cyl(f"nixie_base{i}", 0.038, 0.03, (x, y, TOP + 0.015), "dark", fixed)
    cyl(f"nixie{i}", 0.03, 0.11, (x, y, TOP + 0.085), "tube", fixed)
    cyl(f"nixie_cap{i}", 0.031, 0.02, (x, y, TOP + 0.14), "tube", fixed)
    nixie_glow.append(cyl(f"nixie_glow{i}", 0.018, 0.08, (x, y, TOP + 0.085), "nixie_glow", fixed, verts=12))
glow_objs += nixie_glow
gear("top_gear", 0.05, 10, 0.02, (0.20, -0.08, TOP + 0.015), (0, 0, 0), "steel", fixed)
# finned heatsink top-right
box("hs_top_base", (0.26, 0.26, 0.03), (0.30, 0.10, TOP + 0.015), "alu", fixed, 0.004)
for i in range(9):
    box(f"hs_top_fin{i}", (0.24, 0.012, 0.09), (0.30, -0.01 + i * 0.028, TOP + 0.075), "alu", fixed, 0.002)
# red/green wires looping over the top
cable("top_w1", [(TX0 + 0.02, -0.05, TOP), (-0.2, -0.12, TOP + 0.07), (0.05, -0.12, TOP + 0.04), (0.26, -0.02, TOP + 0.07), (TX1, 0.0, TOP - 0.05)], 0.009, "red", fixed)
cable("top_w2", [(TX0 + 0.02, -0.02, TOP), (-0.15, -0.08, TOP + 0.05), (0.12, -0.06, TOP + 0.06), (TX1 + 0.01, -0.06, TOP - 0.1)], 0.009, "green", fixed)
cable("top_w3", [(-0.10, 0.20, TOP), (0.05, 0.22, TOP + 0.08), (0.22, 0.12, TOP + 0.03)], 0.008, "red", fixed)

# --- right flank: side heatsink, small PCB with LED, gears, pipe, rivets
RX = TX1
box("hs_side_base", (0.02, 0.30, 0.22), (RX + 0.01, 0.10, 0.40), "alu", fixed, 0.003)
for i in range(8):
    box(f"hs_side_fin{i}", (0.07, 0.012, 0.21), (RX + 0.045, -0.02 + i * 0.034, 0.40), "alu", fixed, 0.002)
box("side_pcb", (0.012, 0.13, 0.15), (RX + 0.006, -0.12, 0.36), "pcb", fixed, 0.002)
box("side_chip", (0.014, 0.06, 0.05), (RX + 0.014, -0.12, 0.38), "chip", fixed, 0.002)
glow_objs.append(cyl("side_led", 0.01, 0.01, (RX + 0.016, -0.08, 0.32), "led_orange", fixed, rot=Y90, verts=8))
gear("side_gear1", 0.085, 12, 0.02, (RX + 0.02, -0.02, 0.17), Y90, "steel", fixed)
gear("side_gear2", 0.06, 10, 0.02, (RX + 0.035, 0.17, 0.22), Y90, "dark", fixed)
cyl("side_pipe", 0.03, 0.40, (RX + 0.05, 0.12, 0.10), "copper", fixed, rot=X90)
cable("side_w", [(RX + 0.01, -0.18, 0.58), (RX + 0.06, -0.10, 0.48), (RX + 0.03, -0.04, 0.28), (RX + 0.06, 0.05, 0.12)], 0.009, "red", fixed)
rivets("side_rv", [(RX + 0.001, y, z) for y in (-0.30, 0.38) for z in (0.12, 0.34, 0.56)], fixed, Y90)

# ---------------------------------------------------------------- lights, world, camera
world = bpy.data.worlds.new("world")
scene.world = world
world.use_nodes = True
bg = world.node_tree.nodes["Background"]
bg.inputs["Color"].default_value = (0.55, 0.56, 0.6, 1)
bg.inputs["Strength"].default_value = 0.38

sun_data = bpy.data.lights.new("sun", "SUN")
sun_data.energy = 5.0
sun_data.angle = math.radians(2.0)
sun_data.color = (1.0, 0.96, 0.9)
sun = link(bpy.data.objects.new("sun", sun_data))
sun.rotation_euler = SUN_DIR.to_track_quat("-Z", "Y").to_euler()

# soft fill from the camera side so front faces don't go flat black
fill_data = bpy.data.lights.new("fill", "SUN")
fill_data.energy = 0.5
fill_data.angle = math.radians(30)
fill_data.use_shadow = False
fill = link(bpy.data.objects.new("fill", fill_data))
fill.rotation_euler = Vector((-0.4, 0.8, -0.5)).normalized().to_track_quat("-Z", "Y").to_euler()

cam_data = bpy.data.cameras.new("cam")
cam_data.type = "ORTHO"
cam_data.ortho_scale = FRAME_W
cam = link(bpy.data.objects.new("cam", cam_data))
view = Vector((0, math.sin(math.radians(45)), -math.cos(math.radians(45))))
cam.location = CAM_TARGET - view * 20
cam.rotation_euler = (math.radians(45), 0, 0)
cam_data.clip_end = 100
scene.camera = cam

catcher = box("catcher", (12, 12, 0.001), (0, 0, -0.0005), "catcher", None, 0)
catcher.is_shadow_catcher = True

# ---------------------------------------------------------------- render settings
r = scene.render
r.engine = "CYCLES"
r.resolution_x = int(FRAME_W * PX_PER_TILE)
r.resolution_y = int(FRAME_H * PX_PER_TILE)
r.resolution_percentage = 100
r.film_transparent = True
r.image_settings.file_format = "PNG"
r.image_settings.color_mode = "RGBA"
r.image_settings.color_depth = "16"
scene.view_settings.view_transform = "Standard"
scene.view_settings.look = "None"
scene.cycles.samples = SAMPLES
scene.cycles.use_denoising = True
scene.cycles.filter_width = 1.2
try:
    prefs = bpy.context.preferences.addons["cycles"].preferences
    for dt in ("OPTIX", "CUDA"):
        try:
            prefs.compute_device_type = dt
            prefs.get_devices()
            if any(d.type == dt for d in prefs.devices):
                for d in prefs.devices:
                    d.use = d.type == dt
                scene.cycles.device = "GPU"
                print("using", dt)
                break
        except TypeError:
            continue
except Exception as e:
    print("GPU setup failed, using CPU:", e)

# ---------------------------------------------------------------- passes
ALL = [o for o in scene.objects if o.type in ("MESH", "CURVE")]
GLOW = set(glow_objs)
LEDS = {led_glow}

def setup(pass_name):
    for o in ALL:
        o.hide_render = False
        o.is_holdout = False
        o.visible_camera = True
        o.visible_shadow = True
    catcher.hide_render = pass_name != "shadow"
    for o in ALL:
        if o is catcher:
            continue
        if pass_name == "body":
            o.hide_render = o in GLOW or o in LEDS
        elif pass_name == "shadow":
            o.hide_render = o in GLOW or o in LEDS
            o.visible_camera = False
        elif pass_name == "glow":
            o.hide_render = o in LEDS or (o.name.startswith("nixie") and o not in GLOW)
            o.is_holdout = o not in GLOW
        elif pass_name == "led":
            o.hide_render = o in GLOW
            o.is_holdout = o not in LEDS
    # glow objects must not cast shadows or block light in the body pass
    for o in GLOW | LEDS:
        o.visible_shadow = False

DIRS = [("north", 0), ("east", -90), ("south", 180), ("west", 90)]
meta = {"px_per_tile": PX_PER_TILE, "ss": SS, "frame_w": FRAME_W, "frame_h": FRAME_H,
        "cam_target": list(CAM_TARGET), "sun_dir": list(SUN_DIR), "dirs": {}}

for dname, deg in DIRS:
    chassis.rotation_euler = (0, 0, math.radians(deg))
    bpy.context.view_layer.update()
    mw = chassis.matrix_world
    variant = {}
    for end, sgn in (("output", 1), ("input", -1)):
        variant[end] = "tall" if (mw @ Vector((0, sgn * POD_Y, 0))).y > 0.3 else "low"
    def show_posts():
        for (end, v), objs in POST_OBJS.items():
            for o in objs:
                if v != variant[end]:
                    o.hide_render = True
    meta["dirs"][dname] = {
        "posts": {f"{end}_{c}": list(mw @ POST_TOP[(end, variant[end], c)]) for end in ("input", "output") for c in ("red", "green")},
        "led": list(led.matrix_world.translation),
        "screen": [SCR_X, face_y, SCR_Z],
    }
    if RENDER:
        for pname in ("body", "shadow", "glow", "led"):
            setup(pname)
            show_posts()
            scene.cycles.samples = SAMPLES if pname in ("body",) else max(32, SAMPLES // 4)
            r.filepath = os.path.join(OUT, f"{pname}_{dname}.png")
            bpy.ops.render.render(write_still=True)

with open(os.path.join(OUT, "meta.json"), "w") as f:
    json.dump(meta, f, indent=1)

# ---------------------------------------------------------------- icon
if RENDER:
    setup("body")
    for o in ALL:             # only the terminal: without the base plate and wire posts it fills the icon
        if o.parent is chassis:
            o.hide_render = True
    for o in GLOW:            # icon shows the screen lit
        o.hide_render = False
        o.is_holdout = False
    cam_data.ortho_scale = 1.35
    cam.location = Vector((0, 0.0, 0.32)) - view * 20
    r.resolution_x = r.resolution_y = 512
    scene.cycles.samples = SAMPLES
    r.filepath = os.path.join(OUT, "icon.png")
    bpy.ops.render.render(write_still=True)
    # restore
    cam_data.ortho_scale = FRAME_W
    cam.location = CAM_TARGET - view * 20
    r.resolution_x = int(FRAME_W * PX_PER_TILE); r.resolution_y = int(FRAME_H * PX_PER_TILE)
    chassis.rotation_euler = (0, 0, 0)

# ---------------------------------------------------------------- thumbnail-angle comparison
if RENDER:
    setup("body")
    for o in GLOW:
        o.hide_render = False; o.is_holdout = False
    for o in ALL:
        if o.parent is chassis:
            o.hide_render = True
    catcher.hide_render = False
    pc = bpy.data.cameras.new("pcam"); pc.lens = 50
    pcam = link(bpy.data.objects.new("pcam", pc))
    tgt = Vector((0.0, 0.0, 0.32))
    pcam.location = tgt + Vector((1.25, -1.9, 2.1)) * 0.95
    pcam.rotation_euler = (tgt - pcam.location).to_track_quat("-Z", "Y").to_euler()
    scene.camera = pcam
    r.resolution_x = r.resolution_y = 1024
    r.filepath = os.path.join(OUT, "compare_thumbnail_angle.png")
    bpy.ops.render.render(write_still=True)
    scene.camera = cam
    r.resolution_x = int(FRAME_W * PX_PER_TILE); r.resolution_y = int(FRAME_H * PX_PER_TILE)

bpy.ops.wm.save_as_mainfile(filepath=os.path.join(HERE, "macroprocessor.blend"))
print("done")
