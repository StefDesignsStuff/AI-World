"""Every tree and bush: its shape and its season colours. Change numbers here, then run build_plants.py.

Three tree types (leafy, pine, jungle) plus bushes. Low poly is for speed too:
a tree may use 400 triangles, a bush 100, a far version 30 (build_plants.py checks it).
Keep everything wider than the trunk above 1 m, the game measures the trunk's
collision from the lowest metre.
"""
import math

from mathutils import Vector

from plant_kit import UP, Plant, polar, rgb

TAU = math.tau
BROWN = ("#4a3021", "#7d5638")
GREY_BROWN = ("#4c3f38", "#83705f")
RED_BROWN = ("#50291f", "#8a4e38")
PALE = ("#b9b2a4", "#efeade")

GREEN = {"spring": ("#357f2a", "#84c445"), "summer": ("#1d6b2a", "#56b53f"),
         "autumn": ("#a83c12", "#f48a24"), "winter": ("#2f5a35", "#6d9a55")}
NEEDLE = {"spring": ("#1c6238", "#62b858"), "summer": ("#12502f", "#3b9650"),
          "autumn": ("#27502a", "#6f9440"), "winter": ("#123f33", "#3a7a5c")}
JUNGLE = {"spring": ("#1f7d2c", "#6cc040"), "summer": ("#136a2b", "#45b23c"),
          "autumn": ("#4d7a1e", "#b8c23a"), "winter": ("#17583a", "#4a9a56")}


def colours(leaf, bark=BROWN, bare=False, frosted=False, vine=("#5f7a1c", "#a9b93a"), flower=None, **looks):
    c = {k: tuple(rgb(x) for x in v) for k, v in {**leaf, **looks}.items()}
    c["bark"] = tuple(rgb(x) for x in bark)
    c["vine"] = tuple(rgb(x) for x in vine)
    c["bare"] = bare                 # drops its leaves in winter
    c["frosted"] = frosted           # snow covers the whole crown, not only the top
    c["winter_leaf"] = c["winter"]
    c["flower"] = {k: rgb(v) for k, v in (flower or {}).items()}
    return c


def crown(p, fork, blobs, r=0.12, twig=0.8, sag=0.05, twigs=3):
    """A branch from `fork` to each leaf clump: [centre, size, points]."""
    for centre, size, n in blobs:
        c = Vector(centre)
        sx = size if isinstance(size, (int, float)) else size[0]
        p.limb(fork, c, r, sag=sag, sides=3)
        p.twigs(c, sx * twig, twigs, r * 0.4)
        p.clump(c, size, n)


# --------------------------------------------------------------------- leafy

def oak():
    p = Plant("oak", 11)
    p.tube([(0, 0, 0), (0.05, 0, 0.7), (0.1, 0.05, 1.7), (0, 0, 2.5)], [0.42, 0.29, 0.25, 0.2], 6, flare=0.5)
    crown(p, (0, 0, 2.2), [((-1.6, 0.2, 3.7), (1.75, 1.55, 1.1), 24), ((1.6, 0.7, 3.6), (1.6, 1.5, 1.0), 22),
                           ((0.4, -1.5, 3.9), (1.55, 1.45, 1.0), 22), ((0.1, 0.4, 4.8), (1.85, 1.7, 1.2), 26)], 0.14)
    return p


def maple():
    p = Plant("maple", 12)
    p.tube([(0, 0, 0), (0.03, 0, 0.6), (-0.05, 0, 1.9)], [0.28, 0.17, 0.13], 6, flare=0.45)
    top = Vector((-0.05, 0, 1.8))
    for i in range(4):
        d = polar(TAU * i / 4 + 0.4)
        p.limb(top, top + d * 0.9 + UP * 1.5, 0.08, sag=0.08, sides=3)
        p.twigs(top + d * 0.9 + UP * 1.5, 1.0, 3, 0.035)
    p.clump((-0.05, 0, 4.0), (1.75, 1.7, 1.6), 46, flat=0.62, rough=0.09)
    return p


def poplar():
    """Tall and slim, like a green candle."""
    p = Plant("poplar", 13)
    p.tube([(0, 0, 0), (0, 0, 0.7), (0.05, 0, 3.2), (0, 0, 6.6)], [0.22, 0.14, 0.1, 0.02], 5, flare=0.4)
    for z, s, h, n in [(2.6, 0.8, 1.35, 20), (4.4, 0.95, 1.5, 22), (6.0, 0.68, 1.5, 18)]:
        p.clump((0, 0, z), (s, s, h), n, flat=0.75)
    for i in range(9):
        z = 1.7 + i * 0.5
        d = polar(i * 2.4)
        p.tube([(0, 0, z), d * 0.35 + UP * (z + 0.5), d * 0.5 + UP * (z + 1.3)], [0.05, 0.035, 0.0], 3, "twig", limb=True)
    return p


def birch():
    p = Plant("birch", 14)
    p.tube([(0, 0, 0), (0.08, 0, 1.6), (0.0, 0.05, 3.6), (0.1, 0, 6.2)], [0.16, 0.12, 0.09, 0.03], 5, flare=0.25)
    for z, a in [(0.7, 0), (1.35, 2.2), (2.1, 4.0), (2.9, 1.0)]:    # dark marks on the bark
        d, s = polar(a), polar(a + math.pi / 2)
        at = d * 0.15 + UP * z + Vector((0.05, 0.02, 0))
        p.tri(at - s * 0.09, at + s * 0.09, at + UP * 0.13, "mark", z, z + 0.1, 1.0, Vector((0.05, 0, z)))
    crown(p, (0.02, 0.05, 3.3), [((0.75, 0.2, 4.3), (0.8, 0.75, 0.85), 16), ((-0.7, 0.35, 4.7), (0.8, 0.75, 0.85), 16),
                                 ((0.05, -0.7, 5.3), (0.75, 0.75, 0.8), 16), ((0.1, 0.1, 6.2), (0.75, 0.7, 0.95), 18)],
          0.045, twig=0.9)
    return p


def willow():
    """A dome of hanging leaf curtains."""
    p = Plant("willow", 15)
    p.tube([(0, 0, 0), (0.1, 0, 0.8), (-0.05, 0, 2.2)], [0.36, 0.24, 0.17], 6, flare=0.5)
    n = 13
    rows = [(0.0, 5.2), (1.25, 4.9), (2.0, 4.1), (2.2, 3.2)]
    c = Vector((0, 0, 3.3))
    ring = lambda r, z: [polar(TAU * k / n, r * p.rng.uniform(0.94, 1.06), z + p.rng.uniform(-0.08, 0.08)) for k in range(n)]
    last = None
    for r, z in rows:
        now = [Vector((0, 0, z))] * n if r == 0 else ring(r, z)
        if last:
            for k in range(n):
                j = (k + 1) % n
                s = p.rng.uniform(0.9, 1.08)
                p.tri(last[k], now[k], now[j], "leaf", 1.6, 5.2, s, c)
                p.tri(last[k], now[j], last[j], "leaf", 1.6, 5.2, s, c)
        last = now
    for k in range(n):      # curtains of different lengths
        a, b = last[k], last[(k + 1) % n]
        drop = p.rng.uniform(0.6, 1.0) + 0.95 * (k % 2)
        a2, b2 = a.lerp(b, 0.2) - UP * drop, a.lerp(b, 0.8) - UP * drop * p.rng.uniform(0.85, 1.1)
        s = p.rng.uniform(0.85, 1.08)
        p.tri(a, a2, b2, "leaf", 1.6, 5.2, s, c)
        p.tri(a, b2, b, "leaf", 1.6, 5.2, s, c)
    for k in range(6):      # bare winter branches bow down
        d = polar(TAU * k / 6 + 0.2)
        p.tube([(-0.05, 0, 2.1), d * 0.9 + UP * 4.2, d * 1.7 + UP * 3.9, d * 2.0 + UP * 2.3], [0.1, 0.06, 0.04, 0.0], 3, "twig")
    p.clumps.append((Vector((0, 0, 3.3)), Vector((2.15, 2.15, 1.9)), 0.75))
    return p


def crooked():
    """Small and bent, with a leaf ball on every branch end."""
    p = Plant("crooked", 16)
    p.tube([(0, 0, 0), (0.35, 0, 0.7), (0.05, 0.1, 1.5), (0.3, 0, 2.5)], [0.3, 0.2, 0.16, 0.12], 5, flare=0.4)
    crown(p, (0.1, 0.08, 1.7), [((-1.05, 0.2, 2.5), 0.72, 15), ((1.25, 0.35, 2.75), 0.78, 16),
                                ((0.35, -0.95, 3.0), 0.68, 15), ((0.35, 0.1, 3.95), (0.95, 0.9, 1.0), 20)], 0.08)
    return p


def blossom():
    """Wide, low blossom tree: pink in spring."""
    p = Plant("blossom", 17)
    p.tube([(0, 0, 0), (-0.1, 0, 0.6), (0.05, 0, 1.4)], [0.3, 0.2, 0.17], 6, flare=0.4)
    crown(p, (0.03, 0, 1.3), [((-1.3, -0.3, 2.9), (1.15, 1.05, 0.75), 18), ((1.25, -0.5, 3.0), (1.15, 1.0, 0.75), 18),
                              ((0.15, 1.2, 3.1), (1.1, 1.05, 0.75), 18), ((0, -0.1, 3.8), (1.25, 1.15, 0.8), 20)], 0.1)
    return p


def ancient():
    """A fat old tree with big roots and flat leaf cushions."""
    p = Plant("ancient", 18)
    p.tube([(0, 0, 0), (0, 0, 0.8), (0.1, 0, 2.2), (0, 0, 3.4)], [0.62, 0.46, 0.38, 0.3], 7, flare=0.55)
    crown(p, (0.03, 0, 3.0), [((-2.4, 0.5, 4.9), (1.9, 1.7, 0.85), 20), ((2.3, 0.8, 4.6), (1.9, 1.7, 0.85), 20),
                              ((0.7, -2.2, 5.1), (1.8, 1.6, 0.8), 20), ((-0.6, 1.9, 5.8), (1.7, 1.5, 0.8), 18),
                              ((0.2, -0.1, 6.7), (2.1, 1.9, 1.0), 24)], 0.17, sag=0.12)
    return p


# --------------------------------------------------------------------- pines

def tiers(p, rows, sides=8, **kw):
    for z, r, h in rows:
        p.tier(z, r, h, sides, **kw)


def far_cones(p, trunk, cones, sides=5):
    f = Plant(p.name + "_far", 1)
    f.tube([(0, 0, 0), (0, 0, trunk[1] * 1.6)], [trunk[0], 0.0], 3)
    for z, r, h in cones:
        f.tier(z, r, h, sides, droop=0.0, top=0.0, jag=0.03)
    p.far = f
    return p


def pine():
    p = Plant("pine", 21)
    p.tube([(0, 0, 0), (0.05, 0, 0.6), (0, 0, 2.0)], [0.32, 0.2, 0.16], 6, flare=0.55)
    tiers(p, [(1.9, 1.7, 1.3), (2.8, 1.45, 1.2), (3.7, 1.2, 1.1), (4.55, 0.95, 1.0), (5.35, 0.7, 0.9)])
    p.tier(6.1, 0.5, 1.5, 7, top=0.0)
    for a, z in [(0.5, 1.75), (2.7, 1.5), (4.4, 1.85)]:     # dead stubs under the crown
        p.tube([(0, 0, z), polar(a, 0.6, z + 0.15), polar(a + 0.2, 0.95, z + 0.5)], [0.06, 0.045, 0.0], 3, limb=False)
    return far_cones(p, (0.25, 2.2), [(1.75, 1.7, 3.4), (4.2, 1.1, 3.4)])


def spruce():
    p = Plant("spruce", 22)
    p.tube([(0, 0, 0), (0, 0, 1.3)], [0.24, 0.17], 6, flare=0.4)
    tiers(p, [(1.15 + i * 0.98, 1.45 - i * 0.155, 1.25) for i in range(8)], sides=7, droop=0.38)
    p.tier(8.6, 0.32, 1.2, 6, top=0.0)
    return far_cones(p, (0.2, 1.4), [(0.9, 1.45, 5.2), (4.8, 0.85, 5.0)])


def fir():
    """Layers of single leaf plates, darkest and fullest of the pines."""
    p = Plant("fir", 23)
    p.tube([(0, 0, 0), (0, 0, 3.0), (0, 0, 6.3)], [0.24, 0.14, 0.03], 5, flare=0.4)
    count = [9, 9, 8, 7, 6, 5, 4]
    for i, n in enumerate(count):
        k = i / (len(count) - 1)
        for j in range(n):
            p.plate((0, 0, 1.55 + 4.6 * k), TAU * (j + 0.5 * (i % 2)) / n + p.rng.uniform(-0.12, 0.12),
                    1.95 - 1.45 * k, 1.05 - 0.62 * k, 0.32)
    return far_cones(p, (0.2, 1.8), [(1.1, 1.8, 3.4), (3.4, 1.15, 3.2)])


def stone_pine():
    """Bent mountain pine with flat needle pads."""
    p = Plant("stone_pine", 24)
    line = [Vector(v) for v in [(0, 0, 0), (0.45, 0, 1.2), (0.1, 0.1, 2.6), (0.5, 0, 4.2)]]
    p.tube(line, [0.3, 0.21, 0.16, 0.08], 6, flare=0.45)

    def trunk_at(z):
        a, b = next((a, b) for a, b in zip(line, line[1:]) if z <= b.z)
        return a.lerp(b, (z - a.z) / (b.z - a.z))

    for c, s, n in [((-1.0, 0.2, 2.9), (1.0, 0.85, 0.35), 16), ((1.35, 0.4, 3.3), (1.05, 0.9, 0.38), 16),
                    ((0.0, -0.9, 3.9), (0.95, 0.85, 0.35), 16), ((0.55, 0.1, 4.7), (1.25, 1.1, 0.5), 20)]:
        p.limb(trunk_at(c[2] - 0.7), Vector(c), 0.07, sides=3)
        p.clump(c, s, n, flat=0.3)
    return p


def larch():
    """The pine that turns gold and drops its needles."""
    p = Plant("larch", 25)
    p.tube([(0, 0, 0), (0.04, 0, 1.6), (0, 0, 7.6)], [0.24, 0.15, 0.02], 5, flare=0.4)
    tiers(p, [(1.7, 1.45, 0.75), (2.75, 1.3, 0.75), (3.75, 1.1, 0.7), (4.7, 0.88, 0.7), (5.55, 0.66, 0.65)], sides=7, droop=0.3)
    p.tier(6.35, 0.46, 1.5, 6, top=0.0)
    for i in range(14):
        z = 1.7 + i * 0.4
        d = polar(i * 2.4)
        r = 1.35 - i * 0.085
        p.tube([(0, 0, z), d * r * 0.6 + UP * (z + 0.02), d * r + UP * (z + 0.22)], [0.045, 0.03, 0.0], 3, "twig", limb=False)
    far_cones(p, (0.2, 4.6), [(1.5, 1.45, 3.4), (4.2, 0.95, 3.5)])
    return p


def young_pine():
    p = Plant("young_pine", 26)
    p.tube([(0, 0, 0), (0, 0, 1.2)], [0.13, 0.09], 5, flare=0.4)
    tiers(p, [(1.05, 0.95, 0.85), (1.65, 0.75, 0.75)], sides=7)
    p.tier(2.2, 0.52, 1.15, 7, top=0.0)
    return far_cones(p, (0.1, 1.2), [(1.0, 0.95, 2.3)])


# -------------------------------------------------------------------- jungle

def palm():
    p = Plant("palm", 31)
    p.tube([(0, 0, 0), (0.1, 0, 1.0), (0.45, 0, 3.2), (1.15, 0, 5.6)], [0.34, 0.21, 0.16, 0.13], 6, flare=0.15)
    top = Vector((1.15, 0, 5.6))
    for i in range(9):
        p.frond(top, TAU * i / 9 + p.rng.uniform(-0.15, 0.15), p.rng.uniform(2.1, 2.6), 0.95, 0.3, 0.75 if i % 2 else 0.55)
    p.clump(top, 0.2, 8, kind="bark", remember=False)
    return p


def coconut_palm():
    """A straight palm with a ringed trunk and a double crown."""
    p = Plant("coconut_palm", 32)
    n = 6
    for i in range(n):      # stacked rings, each wider at its top
        z, r = i * 0.95, 0.27 - i * 0.022
        p.tube([(-0.05 * i, 0, z), (-0.05 * (i + 1), 0, z + 1.0)], [r * 0.82 if i else r * 1.25, r], 6, low=0, high=6)
    p.limbs = [([Vector((0, 0, 0)), Vector((-0.3, 0, 5.7))], [0.26, 0.15])]
    top = Vector((-0.3, 0, 5.75))
    for i in range(8):
        p.frond(top, TAU * i / 8 + p.rng.uniform(-0.12, 0.12), 2.3, 0.85, 0.15, 0.85, steps=3)
    for i in range(6):
        p.frond(top + UP * 0.1, TAU * i / 6 + 0.3, 1.8, 0.75, 0.55, 0.35, steps=3)
    for i in range(3):
        p.clump(top + polar(TAU * i / 3, 0.24, -0.2), 0.15, 7, kind="bark", remember=False)
    return p


def fat_palm():
    """Short, round and silly, like a pineapple."""
    p = Plant("fat_palm", 33)
    p.tube([(0, 0, 0), (0, 0, 0.55), (0, 0, 1.25), (0, 0, 1.75)], [0.42, 0.66, 0.6, 0.28], 8)
    for i in range(9):
        p.frond((0, 0, 1.7), TAU * i / 9 + p.rng.uniform(-0.15, 0.15), 1.7, 0.8, 0.4, 0.75, steps=3)
    for i in range(5):
        p.frond((0, 0, 1.75), TAU * i / 5 + 0.4, 1.2, 0.55, 0.8, 0.1, steps=3)
    return p


def umbrella():
    """Wide flat crowns on forked branches, with hanging vines."""
    p = Plant("umbrella", 34)
    p.tube([(0, 0, 0), (0.05, 0, 1.0), (0, 0, 3.4), (0.15, 0, 5.2)], [0.45, 0.28, 0.21, 0.17], 6, flare=0.5)
    pads = [((0.2, 0.1, 7.9), (2.9, 2.7, 1.05), 34), ((-2.0, 0.6, 5.7), (1.35, 1.25, 0.6), 18), ((1.9, -0.9, 5.4), (1.3, 1.2, 0.6), 18)]
    for c, s, n in pads:
        p.clump(c, s, n, flat=0.22, rough=0.07)
    for a in (0.3, 2.4, 4.5):
        p.limb((0.15, 0, 5.1), Vector((0.2, 0.1, 7.8)) + polar(a, 1.5), 0.13, sag=0.1, sides=4)
    p.limb((0, 0, 3.6), (-2.0, 0.6, 5.6), 0.1, sag=0.1, sides=3)
    p.limb((0, 0, 3.2), (1.9, -0.9, 5.3), 0.1, sag=0.1, sides=3)
    for x, y, z, l in [(-1.9, -0.9, 7.8, 2.6), (2.2, 0.9, 7.8, 3.2), (0.7, -2.0, 7.8, 1.9), (-2.7, 0.8, 5.7, 1.8), (2.4, -1.3, 5.4, 2.2)]:
        p.vine((x, y, z), l, 0.09)
    return p


def mangrove():
    """Stands on stilt roots."""
    p = Plant("mangrove", 35)
    p.tube([(0, 0, 1.3), (0, 0, 2.4), (0.1, 0, 4.0)], [0.27, 0.2, 0.16], 6, low=0)
    for i in range(7):
        d = polar(TAU * i / 7 + p.rng.uniform(-0.2, 0.2))
        p.tube([UP * p.rng.uniform(1.6, 2.2) + d * 0.1, d * 0.62 + UP * 1.25, d * p.rng.uniform(0.75, 0.95) - UP * 0.12],
               [0.09, 0.085, 0.05], 4, low=0, high=4, limb=False)
    for a in (0.2, 2.3, 4.4):
        p.limb((0.1, 0, 3.8), polar(a, 1.0, 5.3), 0.1, sag=0.1, sides=3)
    p.clump((0.05, 0, 5.7), (1.95, 1.85, 1.35), 36, flat=0.45)
    p.clump((1.35, 0.7, 4.9), (0.9, 0.85, 0.6), 14)
    p.limbs[0][0][0].z = 0
    return p


def cluster():
    """Five thin trunks from one root, small leaf caps at different heights."""
    p = Plant("cluster", 36)
    for i, (h, s) in enumerate([(6.6, 1.05), (5.6, 0.95), (7.4, 1.1), (4.6, 0.9), (6.0, 0.95)]):
        d = polar(TAU * i / 5 + 0.3)
        top = d * (1.25 if i != 2 else 0.5) + UP * h
        p.tube([d * 0.28, d * 0.45 + UP * h * 0.5, top], [0.12, 0.085, 0.06], 4, low=0, high=7)
        p.clump(top, (s, s, s * 0.62), 14, flat=0.55)
    f = p.far = Plant("cluster_far", 1)
    for (pts, _), (c, s, flat) in [(p.limbs[i], p.clumps[i]) for i in (0, 2, 3)]:
        f.tube([pts[0], c], [0.16, 0.0], 3, low=0, high=7)
        f.clump(c, s * 1.35, 5, flat=flat, rough=0.0)
    return p


def giant():
    """Rainforest giant, 19 m: fin roots, long bare trunk, crown above everything."""
    p = Plant("giant", 37)
    p.tube([(0, 0, 0), (0, 0, 2.0), (0.1, 0, 9.0), (0, 0, 15.0)], [0.6, 0.5, 0.36, 0.26], 7)
    for i in range(5):
        d = polar(TAU * i / 5 + 0.3)
        s = polar(TAU * i / 5 + 0.3 + math.pi / 2) * 0.12
        top, toe = d * 0.42 + UP * 3.0, d * 1.7 - UP * 0.12
        foot = d * 0.45 - UP * 0.12
        p.tri(foot + s, toe, top, "bark", 0, 6, 1.0, -s * 40)
        p.tri(foot - s, toe, top, "bark", 0, 6, 0.9, s * 40)
    crown(p, (0, 0, 14.2), [((-3.0, 0.8, 16.6), (2.7, 2.4, 1.1), 20), ((2.8, 1.5, 16.2), (2.6, 2.4, 1.1), 20),
                            ((0.6, -2.9, 16.9), (2.6, 2.4, 1.1), 20), ((0, 0.3, 18.2), (3.0, 2.8, 1.3), 24)], 0.22, twigs=0)
    for x, y, z, l in [(-4.0, 0.6, 16.3, 6.0), (3.6, 2.0, 16.0, 7.5), (1.0, -3.9, 16.6, 5.0)]:
        p.vine((x, y, z), l, 0.1)
    return p


def savanna():
    """Flat-topped tree for warm open land; its crown turns orange."""
    p = Plant("savanna", 38)
    p.tube([(0, 0, 0), (0.15, 0, 0.7), (-0.05, 0, 1.7)], [0.34, 0.23, 0.2], 6, flare=0.4)
    crown(p, (-0.05, 0, 1.6), [((-1.8, 0.3, 4.0), (1.7, 1.5, 0.45), 18), ((1.7, 0.6, 4.3), (1.7, 1.5, 0.45), 18),
                               ((0.2, -1.5, 4.7), (1.6, 1.45, 0.45), 18), ((0, 0.6, 5.3), (1.7, 1.5, 0.5), 18)], 0.13, sag=0.1, twigs=0)
    return p


def banana():
    """One short soft stem, huge upright leaves."""
    p = Plant("banana", 39)
    p.tube([(0, 0, 0), (0, 0, 1.0), (0.05, 0, 2.0)], [0.2, 0.16, 0.1], 6, kind="vine")
    for i in range(8):
        p.frond((0.05, 0, 1.9 + 0.04 * i), i * 2.4, 2.1 - i * 0.09, 0.95, 0.75 + 0.05 * i, 0.6 - 0.06 * i)
    return p


# -------------------------------------------------------------------- bushes

def round_bush():
    p = Plant("round_bush", 41)
    for c, s, n in [((0, 0, 0.36), (0.52, 0.5, 0.46), 20), ((0.4, 0.2, 0.22), (0.34, 0.32, 0.32), 12), ((-0.32, 0.28, 0.2), (0.32, 0.32, 0.28), 12)]:
        p.clump(c, s, n, flat=0.85)
    p.twigs((0, 0, 0.0), 0.95, 5, 0.03)
    return p


def berry_bush():
    """Open and leafy. The game hangs real berries on it, 0.36 m out and 0.7 m up."""
    p = Plant("berry_bush", 42)
    for i in range(4):      # one clump under each of the game's four berry spots
        p.clump(polar(TAU * i / 4 - 0.395, 0.2, 0.33), (0.33, 0.33, 0.44), 11, flat=1.0, rough=0.1)
    p.twigs((0, 0, 0.0), 0.95, 5, 0.03)
    return p


def flower_bush():
    p = Plant("flower_bush", 43)
    p.clump((0, 0, 0.38), (0.6, 0.56, 0.5), 20, flat=0.85)
    p.clump((0.42, -0.25, 0.22), (0.36, 0.34, 0.3), 11, flat=0.85)
    p.flowers(12, 0.1)
    p.twigs((0, 0, 0.0), 0.95, 5, 0.03)
    return p


def juniper():
    """Low, wide evergreen for mountains and cold land."""
    p = Plant("juniper", 44)
    for c, s, n in [((0, 0, 0.18), (0.62, 0.55, 0.42), 16), ((0.6, 0.2, 0.12), (0.5, 0.42, 0.32), 13), ((-0.52, 0.3, 0.1), (0.5, 0.42, 0.28), 13)]:
        p.clump(c, s, n, flat=0.75, rough=0.24)
    return p


def spiky_bush():
    """A star of stiff blades for dry places."""
    p = Plant("spiky_bush", 45)
    for ring, (n, up, length) in enumerate([(10, 0.35, 0.8), (8, 0.9, 0.85), (5, 2.2, 0.8)]):
        for i in range(n):
            a = TAU * (i + ring * 0.5) / n
            d = (polar(a) + UP * up).normalized()
            s = polar(a + math.pi / 2) * 0.07
            foot, mid = d * 0.05, d * length * 0.4
            sh = p.rng.uniform(0.9, 1.08)
            low, high = 0, 0.8
            p.tri(foot, mid + s, d * length, "leaf", low, high, sh, mid - UP)
            p.tri(foot, d * length, mid - s, "leaf", low, high, sh * 0.9, mid - UP)
    return p


def jungle_bush():
    """Big glossy leaves close to the ground."""
    p = Plant("jungle_bush", 46)
    for i in range(6):
        p.frond((0, 0, 0.0), TAU * i / 6, 1.0, 0.6, 0.6, 0.3, steps=3)
    for i in range(4):
        p.frond((0, 0, 0.0), TAU * i / 4 + 0.5, 0.75, 0.5, 1.15, 0.1, steps=3)
    return p


def fern():
    p = Plant("fern", 47)
    for i in range(9):      # there are a lot of ferns, so only four triangles a leaf
        inner = i % 3 == 0
        a = TAU * i / 9 + p.rng.uniform(-0.15, 0.15)
        n = p.rng.uniform(1.0, 1.3) * (0.75 if inner else 1.0)
        d, s = polar(a), polar(a + math.pi / 2, 0.17)
        mid = d * n * (0.3 if inner else 0.5) + UP * n * (0.75 if inner else 0.48)
        tip = d * n * (0.75 if inner else 1.0) + UP * n * (0.85 if inner else 0.25)
        for side in (s, -s):
            low = mid + side - UP * 0.08
            p.tri(Vector((0, 0, 0)), low, mid, "leaf", 0, 0.8, 1.0, mid - UP * 9)
            p.tri(tip, low, mid, "leaf", 0, 0.8, p.rng.uniform(0.85, 1.1), mid - UP * 9)
    return p


def heather():
    """Tiny cushions that bloom purple in summer and autumn."""
    p = Plant("heather", 48)
    for c, s, n in [((0, 0, 0.07), (0.42, 0.4, 0.27), 13), ((0.42, 0.15, 0.05), (0.3, 0.3, 0.2), 10), ((-0.2, 0.4, 0.05), (0.3, 0.28, 0.2), 10)]:
        p.clump(c, s, n, flat=0.6, rough=0.18)
    return p


# ------------------------------------------------------------ the whole list

LEAFY = {
    "oak": (oak, colours(GREEN, BROWN, True, True)),
    "maple": (maple, colours(GREEN, GREY_BROWN, True, True, autumn=("#8f1f14", "#ea4a22"))),
    "poplar": (poplar, colours(GREEN, GREY_BROWN, True, True, summer=("#2a7030", "#6fbb45"), autumn=("#b57a10", "#f7cf35"))),
    "birch": (birch, colours(GREEN, PALE, True, True, spring=("#5a9a34", "#b4e062"), summer=("#38812f", "#7fc64a"),
                             autumn=("#c08a14", "#ffd945"))),
    "willow": (willow, colours(GREEN, GREY_BROWN, True, True, summer=("#3a7a2c", "#8cc24a"), autumn=("#a87416", "#e9b93a"))),
    "crooked": (crooked, colours(GREEN, RED_BROWN, True, True, summer=("#0f6b52", "#3bb98a"), autumn=("#a8330f", "#f2701e"))),
    "blossom": (blossom, colours(GREEN, GREY_BROWN, True, True, spring=("#c24f82", "#ffb3d2"), autumn=("#92305a", "#e0643e"))),
    "ancient": (ancient, colours(GREEN, BROWN, True, True, summer=("#1b5f27", "#4aa53a"), autumn=("#94300f", "#e8791f"))),
}
PINES = {
    "pine": (pine, colours(NEEDLE, BROWN)),
    "spruce": (spruce, colours(NEEDLE, GREY_BROWN, summer=("#0d4530", "#2f8350"), autumn=("#1a4630", "#4a7f45"))),
    "fir": (fir, colours(NEEDLE, RED_BROWN)),
    "stone_pine": (stone_pine, colours(NEEDLE, RED_BROWN, summer=("#1f5a2c", "#5fa348"))),
    "larch": (larch, colours(NEEDLE, GREY_BROWN, True, spring=("#3d8a3c", "#a3d85c"), summer=("#23693a", "#5fb052"),
                             autumn=("#b56a0c", "#f9bd2c"))),
    "young_pine": (young_pine, colours(NEEDLE, BROWN, summer=("#176236", "#4cab55"))),
}
JUNGLES = {
    "palm": (palm, colours(JUNGLE, RED_BROWN)),
    "coconut_palm": (coconut_palm, colours(JUNGLE, BROWN)),
    "fat_palm": (fat_palm, colours(JUNGLE, RED_BROWN)),
    "umbrella": (umbrella, colours(JUNGLE, BROWN, summer=("#46761d", "#9cc23c"), autumn=("#96741a", "#dfbd3c"))),
    "mangrove": (mangrove, colours(JUNGLE, RED_BROWN)),
    "cluster": (cluster, colours(JUNGLE, RED_BROWN, summer=("#0f5f33", "#37a349"))),
    "giant": (giant, colours(JUNGLE, GREY_BROWN)),
    "savanna": (savanna, colours(JUNGLE, BROWN, autumn=("#b04a10", "#f79a2a"))),
    "banana": (banana, colours(JUNGLE, BROWN, vine=("#5a8a2c", "#a9c85a"))),
}
BUSHES = {
    "round_bush": (round_bush, colours(GREEN, BROWN, True, True)),
    "berry_bush": (berry_bush, colours(GREEN, BROWN, True, summer=("#2a7a2c", "#74c248"))),
    "flower_bush": (flower_bush, colours(GREEN, BROWN, True, True, flower={"spring": "#ffffff", "summer": "#f4a6dc"})),
    "juniper": (juniper, colours(NEEDLE, BROWN)),
    "spiky_bush": (spiky_bush, colours(GREEN, BROWN, spring=("#5a8f4a", "#b9d67a"), summer=("#5f8a42", "#bccb6a"),
                                       autumn=("#8a7a34", "#d8bf66"), winter=("#5f7a52", "#a5b586"))),
    "jungle_bush": (jungle_bush, colours(JUNGLE, BROWN)),
    "fern": (fern, colours(JUNGLE, BROWN, autumn=("#8a5a18", "#d99a35"))),
    "heather": (heather, colours(NEEDLE, BROWN, summer=("#4a5a3a", "#b06ac8"), autumn=("#5a3a4a", "#94508f"))),
}
GROUPS = {"leafy": LEAFY, "pine": PINES, "jungle": JUNGLES, "bush": BUSHES}
