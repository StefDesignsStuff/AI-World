"""Building blocks for the low-poly plants: branches, leaf clumps, pine tiers, palm leaves.

A Plant collects flat triangles. Every triangle has a kind ("bark", "leaf", "twig", ...)
and no colour yet, so one shape can be painted for every season (see paint()).
Blender axes: +Z is up, 1 unit = 1 metre, the trunk stands on the origin.
"""
import math
import random

import bmesh
import bpy
from mathutils import Vector

UP = Vector((0, 0, 1))
LOOKS = ["spring", "summer", "autumn", "winter", "snow"]


def polar(angle, r=1.0, z=0.0):
    return Vector((math.cos(angle) * r, math.sin(angle) * r, z))


class Plant:
    def __init__(self, name, seed):
        self.name = name
        self.rng = random.Random(seed)
        self.tris = []      # (a, b, c, kind, low, high, shade)
        self.clumps = []    # (centre, size, flat): remembered for the far model
        self.limbs = []     # (points, radii): same
        self.fronds = []    # (root, angle, length, width, rise, fall): same
        self.far = None     # a far Plant made by hand, else it is worked out

    # ---------------------------------------------------------------- basics

    def tri(self, a, b, c, kind, low, high, shade=1.0, away=None):
        """One triangle. `away` = a point on its inner side, so it faces outwards."""
        if away is not None and (b - a).cross(c - a).dot((a + b + c) / 3 - away) < 0:
            b, c = c, b
        if (b - a).cross(c - a).length > 1e-7:
            self.tris.append((a.copy(), b.copy(), c.copy(), kind, low, high, shade))

    def tube(self, points, radii, sides=5, kind="bark", flare=0.0, low=None, high=None, limb=True):
        """A bent, tapering branch. `flare` makes the foot star-shaped, like roots."""
        pts = [Vector(p) for p in points]
        if limb:
            self.limbs.append((pts, list(radii)))
        low = min(p.z for p in pts) if low is None else low
        high = max(p.z for p in pts) if high is None else high
        d = (pts[1] - pts[0]).normalized()
        side = d.orthogonal().normalized()
        rings = []
        twist = self.rng.random() * math.tau
        for i, p in enumerate(pts):
            d = (pts[min(i + 1, len(pts) - 1)] - pts[max(i - 1, 0)]).normalized()
            side = (side - d * side.dot(d)).normalized()
            other = d.cross(side)
            if radii[i] < 0.012:
                rings.append([p])
                continue
            ring = []
            for k in range(sides):
                a = twist + math.tau * k / sides
                r = radii[i]
                if flare and i == 0:
                    r *= 1.0 + flare * (1.0 if k % 2 == 0 else 0.15)
                q = p + (side * math.cos(a) + other * math.sin(a)) * r
                if i == 0 and p.z <= 0.01 and d.z > 0.5:
                    q.z = -0.12     # a bit into the ground, so slopes show no gap
                ring.append(q)
            rings.append(ring)
        for i in range(len(rings) - 1):
            r0, r1 = rings[i], rings[i + 1]
            mid = (pts[i] + pts[i + 1]) / 2
            for k in range(sides):
                j = (k + 1) % sides
                sh = self.rng.uniform(0.9, 1.08)
                if len(r1) == 1:
                    self.tri(r0[k], r0[j], r1[0], kind, low, high, sh, mid)
                elif len(r0) == 1:
                    self.tri(r0[0], r1[k], r1[j], kind, low, high, sh, mid)
                else:
                    self.tri(r0[k], r0[j], r1[j], kind, low, high, sh, mid)
                    self.tri(r0[k], r1[j], r1[k], kind, low, high, sh, mid)
        if len(rings[-1]) > 1:
            for k in range(1, sides - 1):
                self.tri(rings[-1][0], rings[-1][k], rings[-1][k + 1], kind, low, high, 1.0, pts[-2])

    def limb(self, start, end, r, sag=0.0, bend=0.15, kind="bark", sides=4, tip=0.45):
        """A branch with one elbow, from `start` to `end`."""
        start, end = Vector(start), Vector(end)
        n = (end - start).length
        mid = start.lerp(end, 0.5) + Vector((self.rng.uniform(-1, 1), self.rng.uniform(-1, 1), 0)) * n * bend
        mid.z -= sag * n
        self.tube([start, mid, end], [r, r * 0.75, r * tip], sides, kind)

    def hull(self, points, kind, low, high, inside):
        """The faceted skin around a cloud of points (Blender's convex hull)."""
        bm = bmesh.new()
        for p in points:
            bm.verts.new(p)
        bmesh.ops.convex_hull(bm, input=bm.verts[:])
        bmesh.ops.triangulate(bm, faces=bm.faces[:])
        # Sorted, so the same script always gives the same model.
        faces = sorted([[v.co.copy() for v in f.verts] for f in bm.faces], key=lambda f: [tuple(v) for v in f])
        bm.free()
        for f in faces:
            self.tri(f[0], f[1], f[2], kind, low, high, self.rng.uniform(0.86, 1.1), inside)

    def clump(self, centre, size, n=26, kind="leaf", flat=0.45, rough=0.13, remember=True):
        """A chunky ball of leaves. `flat` = how far its underside hangs down (1 = full ball)."""
        c = Vector(centre)
        s = Vector(size) if not isinstance(size, (int, float)) else Vector((size, size, size * 0.8))
        turn = self.rng.random() * math.tau
        pts = []
        for i in range(n):
            z = 1 - 2 * (i + 0.5) / n
            r = math.sqrt(1 - z * z)
            a = turn + i * 2.39996
            k = 1 + self.rng.uniform(-rough, rough)
            p = Vector((math.cos(a) * r * k, math.sin(a) * r * k, z * k))
            if p.z < 0:
                p.z *= flat
            pts.append(c + Vector((p.x * s.x, p.y * s.y, p.z * s.z)))
        self.hull(pts, kind, c.z - s.z * flat, c.z + s.z, c)
        if remember:
            self.clumps.append((c, s, flat))

    def twigs(self, at, reach, count=3, r=0.04):
        """Thin bare twigs, only seen when the leaves are gone."""
        at = Vector(at)
        a0 = self.rng.random() * math.tau
        for i in range(count):
            d = polar(a0 + math.tau * i / count, 0.75) + UP * self.rng.uniform(0.35, 1.0)
            tip = at + d * reach * self.rng.uniform(0.7, 1.0)
            mid = at.lerp(tip, 0.5) + polar(self.rng.random() * math.tau, reach * 0.1)
            self.tube([at, mid, tip], [r, r * 0.7, 0.0], 3, "twig", limb=False)

    # ---------------------------------------------------------------- pines

    def tier(self, z, r, height, sides=8, droop=0.25, top=0.18, jag=0.12, centre=(0, 0)):
        """One skirt of a pine: a jagged cone with a dark underside."""
        c = Vector((centre[0], centre[1], 0))
        turn = self.rng.random() * math.tau
        outer, inner = [], []
        for k in range(sides):
            a = turn + math.tau * k / sides
            rr = r * (1 + self.rng.uniform(-jag, jag))
            outer.append(c + polar(a, rr, z - droop * r * (0.6 + 0.8 * self.rng.random() * (k % 2))))
            inner.append(c + polar(a, max(top * r, 0.01), z + height))
        mid = c + UP * (z + height * 0.3)
        low, high = z - droop * r, z + height
        for k in range(sides):
            j = (k + 1) % sides
            sh = self.rng.uniform(0.94, 1.06)
            if top <= 0.0:
                self.tri(outer[k], outer[j], c + UP * (z + height), "leaf", low, high, sh, mid)
            else:
                self.tri(outer[k], outer[j], inner[j], "leaf", low, high, sh, mid - UP * height)
                self.tri(outer[k], inner[j], inner[k], "leaf", low, high, sh, mid - UP * height)
            self.tri(outer[k], outer[j], c + UP * (z + height * 0.35), "under", low, high, sh, mid + UP * height * 3)

    def plate(self, root, angle, length, width, drop, lift=0.05, kind="leaf"):
        """One flat, folded leaf plate that leans out from `root`."""
        d = polar(angle)
        s = polar(angle + math.pi / 2)
        root = Vector(root)
        at = lambda t, w, z: root + d * length * t + s * width * w + UP * z
        z1, z2 = lift * length - drop * length * 0.35, -drop * length
        l1, r1 = at(0.45, 0.42, z1 - width * 0.1), at(0.45, -0.42, z1 - width * 0.1)
        l2, r2 = at(0.85, 0.34, z2 * 0.85 - width * 0.08), at(0.85, -0.34, z2 * 0.85 - width * 0.08)
        ridge, tip = at(0.5, 0, z1 + width * 0.06), at(1.0, 0, z2)
        sh = self.rng.uniform(0.88, 1.1)
        low, high = root.z + z2, root.z + z1
        below = at(0.5, 0, -length * 3)
        for a, b, c in [(root, l1, ridge), (root, ridge, r1), (l1, l2, ridge), (ridge, l2, tip),
                        (ridge, tip, r2), (ridge, r2, r1)]:
            self.tri(a, b, c, kind, low, high, sh, below)

    # ---------------------------------------------------------------- jungle

    def frond(self, root, angle, length, width, rise=0.25, fall=0.6, steps=4, kind="leaf"):
        """A long palm leaf that arches up and hangs down, folded along its middle."""
        d, s = polar(angle), polar(angle + math.pi / 2)
        root = Vector(root)
        self.fronds.append((root, angle, length, width, rise, fall))
        shape = [0.25, 0.9, 1.0, 0.7, 0.0] if steps == 4 else [0.3, 1.0, 0.75, 0.0]
        rows = []
        for i in range(steps + 1):
            t = i / steps
            p = root + d * length * (t - 0.18 * t ** 3) + UP * length * (rise * math.sin(t * 2.2) - fall * t ** 2.4)
            w = width * shape[i] / 2
            rows.append((p, p + s * w - UP * w * 0.55, p - s * w - UP * w * 0.55))
        sh = self.rng.uniform(0.88, 1.1)
        low, high = root.z - length * fall * 0.7, root.z + length * rise
        for i in range(steps):
            (m0, l0, r0), (m1, l1, r1) = rows[i], rows[i + 1]
            below = (m0 + m1) / 2 - UP * length * 2
            for a, b, c in [(m0, l0, l1), (m0, l1, m1), (m0, m1, r1), (m0, r1, r0)]:
                self.tri(a, b, c, kind, low, high, sh, below)

    def vine(self, top, length, r=0.06, kind="vine"):
        top = Vector(top)
        pts = [top]
        for i in range(1, 4):
            pts.append(top - UP * length * i / 3 + polar(self.rng.random() * math.tau, 0.12))
        self.tube(pts, [r, r * 1.1, r * 0.9, 0.0], 3, kind, limb=False)

    def flowers(self, count, size, spots=None):
        """Little blossoms that sit on the leaf clumps."""
        leaves = [t for t in self.tris if t[3] == "leaf" and (t[1] - t[0]).cross(t[2] - t[0]).z > 0]
        for t in self.rng.sample(leaves, min(count, len(leaves))):
            c = (t[0] + t[1] + t[2]) / 3
            n = (t[1] - t[0]).cross(t[2] - t[0]).normalized()
            u = n.orthogonal().normalized()
            v = n.cross(u)
            ring = [c + n * size * 0.15 + (u * math.cos(a) + v * math.sin(a)) * size
                    for a in (0, math.tau / 3, math.tau * 2 / 3)]
            tip = c + n * size * 0.8
            for k in range(3):
                self.tri(ring[k], ring[(k + 1) % 3], tip, "flower", c.z, c.z + 1, 1.0, c - n)

    # ---------------------------------------------------------------- far model

    def make_far(self, max_clumps=3):
        """A very simple copy for far away: thick shapes only, at most 30 triangles."""
        if self.far:
            return self.far
        f = Plant(self.name + "_far", 1)
        limbs = sorted(self.limbs, key=lambda l: -sum((b - a).length for a, b in zip(l[0], l[0][1:])) * l[1][0])
        big = sorted(self.clumps, key=lambda c: -c[1].x * c[1].y * c[1].z)[:max_clumps]
        if limbs:
            pts, rad = limbs[0]
            if big:     # the trunk runs up into the top clump, so the crown never floats
                f.tube([pts[0], max((c[0] for c in big), key=lambda c: c.z)], [rad[0], 0.0], 3)
            else:
                f.tube([pts[0], pts[-1]], [max(rad), 0.05], 3)
            for pts, rad in limbs[1:4]:     # branches are single slivers
                up = UP * max(rad[0], 0.06)
                f.tri(pts[0] - up, pts[0] + up, pts[-1], "bark", 0, pts[-1].z)
        for c, s, flat in big:
            f.clump(c, s * 1.1, {1: 11, 2: 8, 3: 6}[len(big)], flat=flat, rough=0.05)
        step = max(1, math.ceil(len(self.fronds) / 10))
        for root, angle, length, width, rise, fall in self.fronds[::step]:
            d, s = polar(angle), polar(angle + math.pi / 2, width / 2)
            mid = root + d * length * 0.5 + UP * length * (rise * 0.89 - fall * 0.19)
            tip = root + d * length * 0.82 + UP * length * (rise * 0.81 - fall)
            low, high = tip.z, root.z + length * rise
            below = root - UP * length * 9
            f.tri(root, mid - s, mid + s, "leaf", low, high, 1.0, below)
            f.tri(tip, mid - s, mid + s, "leaf", low, high, 1.0, below)
        return f


# -------------------------------------------------------------------- colours

def rgb(h):
    """'#rrggbb' to the linear colour that Blender and glTF store."""
    v = [int(h[i:i + 2], 16) / 255 for i in (1, 3, 5)]
    return Vector([x / 12.92 if x <= 0.04045 else ((x + 0.055) / 1.055) ** 2.4 for x in v])


SNOW = (rgb("#a9c9dc"), rgb("#f4fbff"))


def shown(kind, look, colours):
    bare = colours.get("bare", False)
    if kind == "twig":
        return look == "winter" and bare
    if kind in ("leaf", "under"):
        return not (look == "winter" and bare)
    if kind == "flower":
        return look in colours["flower"]
    return True


def paint(tri, look, colours):
    """The colour of each corner: darker below, lighter on top, white where snow lies."""
    a, b, c, kind, low, high, shade = tri
    n = (b - a).cross(c - a).normalized()
    if kind == "flower":
        return [colours["flower"][look]] * 3
    if kind in ("bark", "twig"):
        dark, light = colours["bark"]
    elif kind == "mark":
        dark = light = rgb("#3a332d")
    elif kind == "vine":
        dark, light = colours["vine"]
    else:
        dark, light = colours[look if look != "snow" else "winter_leaf"]
    out = []
    for p in (a, b, c):
        t = min(max((p.z - low) / max(high - low, 0.01), 0), 1)
        if kind == "leaf":
            t = 0.55 * t + 0.45 * (n.z * 0.5 + 0.5)
        elif kind == "under":
            t = 0.0
        col = dark.lerp(light, t) * (shade * (0.75 if kind == "under" else 1.0))
        if look == "snow":
            if kind in ("leaf", "vine"):
                # A thick white cap, and a pale frosted underside.
                cover = min(max((n.z + 0.25) / 0.45, 0.0), 1.0) if colours.get("frosted") else \
                    min(max((n.z - 0.05) / 0.3, 0.0), 1.0) * min(1.0, 0.35 + t)
                base = col.lerp(SNOW[0], 0.72 if colours.get("frosted") else 0.12)
                col = base.lerp(SNOW[1] * shade, cover)
            elif kind in ("bark", "twig") and n.z > 0.45 and p.z > 1.0:
                col = SNOW[1].copy()
        out.append(Vector([min(max(x, 0.0), 1.0) for x in col]))
    return out


def material():
    m = bpy.data.materials.get("Plant")
    if m is None:
        m = bpy.data.materials.new("Plant")
        m.use_nodes = True
        bsdf = next(n for n in m.node_tree.nodes if n.type == "BSDF_PRINCIPLED")
        bsdf.inputs["Roughness"].default_value = 1.0
        bsdf.inputs["Metallic"].default_value = 0.0
        if "Specular IOR Level" in bsdf.inputs:
            bsdf.inputs["Specular IOR Level"].default_value = 0.1
        col = m.node_tree.nodes.new("ShaderNodeVertexColor")
        col.layer_name = "Color"
        m.node_tree.links.new(col.outputs["Color"], bsdf.inputs["Base Color"])
        m.use_backface_culling = False
    return m


def to_object(plant, look, colours, name):
    """A Blender object of this plant in one look."""
    tris = [t for t in plant.tris if shown(t[3], look, colours)]
    verts, faces, cols = [], [], []
    for t in tris:
        i = len(verts)
        verts += [t[0], t[1], t[2]]
        faces.append((i, i + 1, i + 2))
        cols += paint(t, look, colours)
    me = bpy.data.meshes.new(name)
    me.from_pydata(verts, [], faces)
    attr = me.color_attributes.new("Color", "FLOAT_COLOR", "CORNER")
    attr.data.foreach_set("color", [x for c in cols for x in (c.x, c.y, c.z, 1.0)])
    me.color_attributes.active_color = attr
    me.materials.append(material())
    me.update()
    ob = bpy.data.objects.new(name, me)
    ob["triangles"] = len(faces)
    return ob
