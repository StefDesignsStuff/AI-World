// The fast part of the AI eyes: shoots lidar dots at triangle meshes, balls and ropes.
// Same job as the slow GDScript version in body/lidar_eyes.gd, which stays as the fallback.
//
// One Godot class, LidarCore, with only static functions:
//   add_mesh(corners, colour of each triangle) -> id        remember a mesh
//   free_mesh(id)
//   look(eye, how, meshes, lines) -> 4 numbers per dot       distance 0..1, r, g, b
//     how    = [dots, sight, wide, wide_up, aim_side, aim_up, borrowed share, focus size]
//     meshes = 18 numbers each: id, basis x, y, z, origin, tint, kind (see Kind), size 0..1
//     lines  = for each: point count, thickness, r, g, b, size, kin, then the points
//              (one point = a ball)
//   glance(eye, how, meshes, lines) -> 11 numbers for each of 24 slices of the view: the thing
//     that stands out most there (what AgentSenses.see() does, but fast)
//     how    = [slices, sight, fov, tall]
//   smell(how, everywhere, nearby) -> 8 numbers, how strong each kind of scent is (0..1)
//     how    = [nose x, y, z, wind x, y, z, mixing, faintest, log scale, row to skip (-1 = none)]
//     everywhere, nearby = 12 numbers for each thing that smells: x, y, z, how far it reaches
//              (0 = any distance), 8 scents. Same sums as Smell.carried() in body/smell.gd.
// look() only reads, so many agents can look at once from different threads, as long as
// nobody adds or frees meshes meanwhile.
//
// Build: native/build.sh
#include "gdextension_interface.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

typedef struct { float x, y, z; } V3;
static inline float lo2(float a, float b) { return a < b ? a : b; }
static inline float hi2(float a, float b) { return a > b ? a : b; }
static inline V3 sub(V3 a, V3 b) { return (V3){a.x - b.x, a.y - b.y, a.z - b.z}; }
static inline V3 add(V3 a, V3 b) { return (V3){a.x + b.x, a.y + b.y, a.z + b.z}; }
static inline V3 mul(V3 a, float s) { return (V3){a.x * s, a.y * s, a.z * s}; }
static inline float dot(V3 a, V3 b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
static inline V3 cross(V3 a, V3 b) {
	return (V3){a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x};
}

enum { MESH_LEN = 18, LINE_HEAD = 7 };
enum Kind { GROUND, WATER, PLANT, BUSH, LOOSE };   // a bush hides nothing that hangs on it

// ------------------------------------------------------------------ meshes
enum { LEAF = 4, STACK = 64 };

typedef struct { V3 lo, hi; int first, count, right, axis; } Node;   // count > 0: leaf; else left = next node
typedef struct { V3 a, ab, ac; float col[3]; } Tri;            // corners relative to the mesh middle
typedef struct { V3 mid; float radius; int n_nodes; Node *nodes; Tri *tris; } Mesh;

static Mesh **meshes = NULL;
static int n_meshes = 0, cap_meshes = 0;

static float axis_of(const Tri *t, int k) {
	V3 c = add(t->a, mul(add(t->ab, t->ac), 1.0f / 3.0f));
	return k == 0 ? c.x : k == 1 ? c.y : c.z;
}

static _Thread_local int sort_axis;
static int by_axis(const void *p, const void *q) {
	float a = axis_of(p, sort_axis), b = axis_of(q, sort_axis);
	return (a > b) - (a < b);
}

static int build_node(Mesh *m, int first, int count) {
	int me = m->n_nodes++;
	V3 lo = {1e30f, 1e30f, 1e30f}, hi = {-1e30f, -1e30f, -1e30f};
	for (int i = first; i < first + count; i++) {
		const Tri *t = &m->tris[i];
		V3 p[3] = {t->a, add(t->a, t->ab), add(t->a, t->ac)};
		for (int k = 0; k < 3; k++) {
			lo.x = lo2(lo.x, p[k].x); lo.y = lo2(lo.y, p[k].y); lo.z = lo2(lo.z, p[k].z);
			hi.x = hi2(hi.x, p[k].x); hi.y = hi2(hi.y, p[k].y); hi.z = hi2(hi.z, p[k].z);
		}
	}
	V3 size = sub(hi, lo);
	m->nodes[me] = (Node){lo, hi, first, count, 0, 0};
	if (count <= LEAF)
		return me;
	sort_axis = size.x > size.y ? (size.x > size.z ? 0 : 2) : (size.y > size.z ? 1 : 2);
	qsort(m->tris + first, count, sizeof(Tri), by_axis);
	m->nodes[me].axis = sort_axis;
	int half = count / 2;
	m->nodes[me].count = 0;
	build_node(m, first, half);
	int right = build_node(m, first + half, count - half);
	m->nodes[me].right = right;
	return me;
}

static int add_mesh(const V3 *v, int n_tris, const float *rgba, int n_cols) {
	if (n_tris <= 0)
		return -1;
	Mesh *m = calloc(1, sizeof(Mesh));
	V3 lo = v[0], hi = v[0];
	for (int i = 1; i < n_tris * 3; i++) {
		lo.x = lo2(lo.x, v[i].x); lo.y = lo2(lo.y, v[i].y); lo.z = lo2(lo.z, v[i].z);
		hi.x = hi2(hi.x, v[i].x); hi.y = hi2(hi.y, v[i].y); hi.z = hi2(hi.z, v[i].z);
	}
	m->mid = mul(add(lo, hi), 0.5f);
	m->tris = malloc(sizeof(Tri) * n_tris);
	m->nodes = malloc(sizeof(Node) * (2 * n_tris));
	for (int i = 0; i < n_tris; i++) {
		Tri *t = &m->tris[i];
		t->a = sub(v[i * 3], m->mid);
		t->ab = sub(v[i * 3 + 1], v[i * 3]);
		t->ac = sub(v[i * 3 + 2], v[i * 3]);
		for (int k = 0; k < 3; k++)
			t->col[k] = i < n_cols ? rgba[i * 4 + k] : 0.5f;
	}
	for (int i = 0; i < n_tris * 3; i++) {
		V3 d = sub(v[i], m->mid);
		m->radius = hi2(m->radius, sqrtf(dot(d, d)));
	}
	build_node(m, 0, n_tris);
	for (int i = 0; i < n_meshes; i++)
		if (!meshes[i]) {
			meshes[i] = m;
			return i;
		}
	if (n_meshes == cap_meshes) {
		cap_meshes = cap_meshes ? cap_meshes * 2 : 256;
		meshes = realloc(meshes, sizeof(Mesh *) * cap_meshes);
	}
	meshes[n_meshes] = m;
	return n_meshes++;
}

static void free_mesh(int id) {
	if (id < 0 || id >= n_meshes || !meshes[id])
		return;
	free(meshes[id]->tris);
	free(meshes[id]->nodes);
	free(meshes[id]);
	meshes[id] = NULL;
}

// Nearest hit closer than *t. d doesn't need length 1: *t is measured in lengths of d.
static const Tri *hit_mesh(const Mesh *m, V3 o, V3 d, float *t) {
	V3 inv = {1.0f / d.x, 1.0f / d.y, 1.0f / d.z};
	int stack[STACK], top = 0;
	const Tri *best = NULL;
	stack[top++] = 0;
	while (top) {
		int at = stack[--top];
		const Node *n = &m->nodes[at];
		float x0 = (n->lo.x - o.x) * inv.x, x1 = (n->hi.x - o.x) * inv.x;
		float y0 = (n->lo.y - o.y) * inv.y, y1 = (n->hi.y - o.y) * inv.y;
		float z0 = (n->lo.z - o.z) * inv.z, z1 = (n->hi.z - o.z) * inv.z;
		float in = hi2(hi2(lo2(x0, x1), lo2(y0, y1)), hi2(lo2(z0, z1), 0.0f));
		float out = lo2(lo2(hi2(x0, x1), hi2(y0, y1)), lo2(hi2(z0, z1), *t));
		if (in > out * 1.00001f + 1e-6f)
			continue;
		if (!n->count) {
			if (top + 2 <= STACK) {
				// The half the ray meets first goes first: a hit there saves the other.
				int back = (n->axis == 0 ? d.x : n->axis == 1 ? d.y : d.z) < 0.0f;
				stack[top++] = back ? at + 1 : n->right;
				stack[top++] = back ? n->right : at + 1;
			}
			continue;
		}
		for (int i = n->first; i < n->first + n->count; i++) {
			const Tri *q = &m->tris[i];
			V3 p = cross(d, q->ac);
			float det = dot(q->ab, p);
			if (det == 0.0f)
				continue;
			float f = 1.0f / det;
			V3 s = sub(o, q->a);
			float u = f * dot(s, p);
			if (u < 0.0f || u > 1.0f)
				continue;
			V3 r = cross(s, q->ab);
			float w = f * dot(d, r);
			if (w < 0.0f || u + w > 1.0f)
				continue;
			float k = f * dot(q->ac, r);
			if (k > 1e-4f && k < *t) {
				*t = k;
				best = q;
			}
		}
	}
	return best;
}

// How far along the ray it touches a thick line a-b (1e30 = misses). a, b relative to the eye.
static float hit_line(V3 d, V3 a, V3 b, float thick) {
	V3 ab = sub(b, a);
	float s = 0.0f, len2 = dot(ab, ab);
	if (len2 > 1e-8f) {
		float k = dot(ab, d), bottom = len2 - k * k;
		if (bottom > 1e-8f)
			s = lo2(1.0f, hi2(0.0f, (k * dot(a, d) - dot(ab, a)) / bottom));
	}
	V3 c = add(a, mul(ab, s));
	float along = dot(c, d), miss2 = dot(c, c) - along * along;
	if (along <= 0.0f || miss2 > thick * thick)
		return 1e30f;
	return along - sqrtf(thick * thick - miss2);
}

// ------------------------------------------------------------------ the dots
static inline float part(double x) { return (float)(x - floor(x)); }

// Evenly spread steps, shaken a little (always the same way), or you see spiral arms.
static inline float shaken(int i, double step, double shake) {
	double s = sin((i + 1) * shake) * 43758.5453;
	return part(0.5 + i * step + 0.08 * (s - floor(s)));
}

// Where dot i looks, in angles. Same formula as body/lidar_eyes.gd and dot_places()
// in ai/aiworld/interface.py.
static void place_dot(int i, const float *how, float *side, float *up) {
	double k = i;
	if (part(0.5 + k * 0.5497004779019703) < how[6]) {      // lent to the focus
		float r = how[7] * powf(shaken(i, 0.8191725133961645, 12.9898), 0.55f);
		float turn = 6.2831853f * shaken(i, 0.6710436067037893, 78.233);
		*side = how[4] + r * cosf(turn);
		*up = how[5] + r * sinf(turn);
	} else {
		float r = powf(shaken(i, 0.7548776662466927, 39.425), 0.55f);
		float turn = 6.2831853f * shaken(i, 0.5698402909980532, 93.989);
		*side = how[2] * r * cosf(turn);
		*up = how[3] * r * sinf(turn);
	}
}

typedef struct {
	const Mesh *mesh;       // NULL = a line
	V3 origin;              // eye in mesh space
	float inv[9];           // world direction -> mesh direction
	const float *look;      // tint or colour (then kind and size, or size and kin)
	const float *points;
	int n_points;
	float thick;
} Thing;

enum { PIECE = 4 };   // rope segments per piece

// Is a ball anywhere the dots could go? They reach a little behind the shoulders.
static inline int in_view(V3 at, float r, V3 ahead, float sight) {
	float d2 = dot(at, at);
	return d2 < (sight + r) * (sight + r) && dot(at, ahead) > -r - 0.2f * sqrtf(d2);
}

typedef struct { float key; int i; } Order;
static int by_key(const void *p, const void *q) {
	float a = ((const Order *)p)->key, b = ((const Order *)q)->key;
	return (a > b) - (a < b);
}

// Near things first: once a dot has hit one, most of what is behind can be skipped.
static void sort_near_first(Thing *things, float *buf, int cap, int count) {
	Order *order = malloc(sizeof(Order) * (count + 1));
	Thing *t = malloc(sizeof(Thing) * (count + 1));
	float *b = malloc(sizeof(float) * 4 * (count + 1));
	for (int k = 0; k < count; k++) {
		V3 at = {buf[k], buf[cap + k], buf[cap * 2 + k]};
		order[k] = (Order){sqrtf(dot(at, at)) - buf[cap * 3 + k], k};
	}
	qsort(order, count, sizeof(Order), by_key);
	for (int k = 0; k < count; k++) {
		t[k] = things[order[k].i];
		for (int c = 0; c < 4; c++)
			b[k * 4 + c] = buf[cap * c + order[k].i];
	}
	for (int k = 0; k < count; k++)
		for (int c = 0; c < 4; c++)
			buf[cap * c + k] = b[k * 4 + c];
	memcpy(things, t, sizeof(Thing) * count);
	free(order);
	free(t);
	free(b);
}

typedef struct {
	Thing *things;
	float *cx, *cy, *cz, *cr, *cs, *score, *buf;
	int count;
} Scene;

// Everything within sight, ready to shoot at.
static Scene collect(const float *eye, float sight, const float *inst, int n_inst, const float *lines, int n_lines) {
	V3 from = {eye[9], eye[10], eye[11]};   // Transform3D: three rows of the basis, then the origin
	V3 ahead = {-eye[2], -eye[5], -eye[8]};
	int cap = n_inst / MESH_LEN + n_lines / (LINE_HEAD + 3) + n_lines / (3 * PIECE) + 1, count = 0;
	Scene sc = {0};
	Thing *things = malloc(sizeof(Thing) * cap);
	float *buf = malloc(sizeof(float) * cap * 6);
	float *cx = buf, *cy = buf + cap, *cz = buf + cap * 2, *cr = buf + cap * 3, *score = buf + cap * 4, *cs = buf + cap * 5;
	for (int i = 0; i + MESH_LEN <= n_inst; i += MESH_LEN) {
		const float *p = inst + i;
		int id = (int)p[0];
		if (id < 0 || id >= n_meshes || !meshes[id])
			continue;
		const Mesh *m = meshes[id];
		V3 bx = {p[1], p[2], p[3]}, by = {p[4], p[5], p[6]}, bz = {p[7], p[8], p[9]};
		V3 at = sub((V3){p[10], p[11], p[12]}, from);
		at = add(at, add(add(mul(bx, m->mid.x), mul(by, m->mid.y)), mul(bz, m->mid.z)));
		float r = m->radius * sqrtf(hi2(dot(bx, bx), hi2(dot(by, by), dot(bz, bz))));
		if (!in_view(at, r, ahead, sight))
			continue;
		V3 c0 = cross(by, bz), c1 = cross(bz, bx), c2 = cross(bx, by);
		float det = dot(bx, c0);
		if (det == 0.0f)
			continue;
		float f = 1.0f / det;
		Thing *t = &things[count];
		t->mesh = m;
		float *v = t->inv;
		v[0] = c0.x * f; v[1] = c0.y * f; v[2] = c0.z * f;
		v[3] = c1.x * f; v[4] = c1.y * f; v[5] = c1.z * f;
		v[6] = c2.x * f; v[7] = c2.y * f; v[8] = c2.z * f;
		t->origin = (V3){-(v[0] * at.x + v[1] * at.y + v[2] * at.z), -(v[3] * at.x + v[4] * at.y + v[5] * at.z),
				-(v[6] * at.x + v[7] * at.y + v[8] * at.z)};
		t->look = p + 13;
		cx[count] = at.x; cy[count] = at.y; cz[count] = at.z; cr[count] = r * 1.0001f;
		count++;
	}
	for (int i = 0; i + LINE_HEAD + 3 <= n_lines;) {
		const float *p = lines + i;
		int k = (int)p[0];
		if (k < 1 || i + LINE_HEAD + k * 3 > n_lines)
			break;
		i += LINE_HEAD + k * 3;
		// Long ropes and vines are cut into pieces, so most of each can be skipped.
		for (int first = 0; first == 0 || first < k - 1; first += PIECE) {
			const float *pts = p + LINE_HEAD + first * 3;
			int m = k - first < PIECE + 1 ? k - first : PIECE + 1;
			V3 lo = {pts[0], pts[1], pts[2]}, hi = lo;
			for (int j = 1; j < m; j++) {
				const float *q = pts + j * 3;
				lo.x = lo2(lo.x, q[0]); lo.y = lo2(lo.y, q[1]); lo.z = lo2(lo.z, q[2]);
				hi.x = hi2(hi.x, q[0]); hi.y = hi2(hi.y, q[1]); hi.z = hi2(hi.z, q[2]);
			}
			V3 at = sub(mul(add(lo, hi), 0.5f), from), size = sub(hi, lo);
			float r = sqrtf(dot(size, size)) * 0.5f + p[1];
			if (!in_view(at, r, ahead, sight))
				continue;
			things[count] = (Thing){.look = p + 2, .points = pts, .n_points = m, .thick = p[1]};
			cx[count] = at.x; cy[count] = at.y; cz[count] = at.z; cr[count] = r;
			count++;
		}
	}
	sort_near_first(things, buf, cap, count);
	for (int k = 0; k < count; k++)
		cs[k] = cr[k] * cr[k] - cx[k] * cx[k] - cy[k] * cy[k] - cz[k] * cz[k];
	sc = (Scene){things, cx, cy, cz, cr, cs, score, buf, count};
	return sc;
}

static void drop(Scene *s) {
	free(s->things);
	free(s->buf);
}

// Shoots one ray at the kinds of mesh in `kinds` (bit per Kind) and, if asked, at lines.
// Returns what it hit nearer than *t, or NULL. col = its colour there.
static const Thing *shoot(const Scene *s, V3 from, V3 d, int kinds, int with_lines, float *t, float *col) {
	const float *cx = s->cx, *cy = s->cy, *cz = s->cz, *cr = s->cr, *cs = s->cs;
	float *score = s->score;
	const Thing *best = NULL;
	for (int k = 0; k < s->count; k++) {   // > 0: the ray goes through its ball
		float along = cx[k] * d.x + cy[k] * d.y + cz[k] * d.z;
		float a = cs[k] + along * along, b = along + cr[k];
		score[k] = a < b ? a : b;
	}
	for (int k = 0; k < s->count; k++) {
		if (score[k] <= 0.0f)
			continue;
		const Thing *q = &s->things[k];
		if (q->mesh) {
			if (!(kinds >> (int)q->look[3] & 1))
				continue;
			const float *v = q->inv;
			V3 dir = {v[0] * d.x + v[1] * d.y + v[2] * d.z, v[3] * d.x + v[4] * d.y + v[5] * d.z,
					v[6] * d.x + v[7] * d.y + v[8] * d.z};
			const Tri *h = hit_mesh(q->mesh, q->origin, dir, t);
			if (h) {
				best = q;
				for (int c = 0; c < 3; c++)
					col[c] = h->col[c] * q->look[c];
			}
			continue;
		}
		if (!with_lines)
			continue;
		for (int j = 0; j < (q->n_points > 1 ? q->n_points - 1 : 1); j++) {
			const float *a = q->points + j * 3, *b = q->n_points > 1 ? a + 3 : a;
			float at = hit_line(d, sub((V3){a[0], a[1], a[2]}, from), sub((V3){b[0], b[1], b[2]}, from), q->thick);
			if (at < *t) {
				*t = hi2(at, 0.0f);
				best = q;
				memcpy(col, q->look, sizeof(float) * 3);
			}
		}
	}
	return best;
}

// Angles (right, up) from straight ahead -> direction in the world.
static V3 direction(const float *eye, float side, float up) {
	float x = sinf(side) * cosf(up), y = sinf(up), z = -cosf(side) * cosf(up);
	return (V3){eye[0] * x + eye[1] * y + eye[2] * z, eye[3] * x + eye[4] * y + eye[5] * z,
			eye[6] * x + eye[7] * y + eye[8] * z};
}

static void look(const float *eye, const float *how, const float *inst, int n_inst,
		const float *lines, int n_lines, float *out) {
	int n = (int)how[0];
	float sight = how[1];
	V3 from = {eye[9], eye[10], eye[11]};
	Scene s = collect(eye, sight, inst, n_inst, lines, n_lines);
	for (int i = 0; i < n; i++) {
		float side, up, t = sight, col[3] = {0, 0, 0};
		place_dot(i, how, &side, &up);
		up = lo2(1.55f, hi2(-1.55f, up));
		shoot(&s, from, direction(eye, side, up), ~0, 1, &t, col);
		out[i * 4] = t / sight;
		for (int c = 0; c < 3; c++)
			out[i * 4 + 1 + c] = t < sight ? col[c] : 0.0f;
	}
	drop(&s);
}

enum { SLICES = 24, SLICE_LEN = 11 };

static void put(float *o, float t, float sight, const float *col, float size, float kin, float height) {
	o[0] = 1.0f;
	o[1] = t / sight;
	memcpy(o + 2, col, sizeof(float) * 3);
	o[5] = size;
	o[6] = kin;
	o[10] = height;
}

static void glance(const float *eye, const float *how, const float *inst, int n_inst,
		const float *lines, int n_lines, float *out) {
	int n = (int)how[0] < SLICES ? (int)how[0] : SLICES;
	float sight = how[1], fov = how[2], tall = how[3];
	V3 from = {eye[9], eye[10], eye[11]};
	Scene s = collect(eye, sight, inst, n_inst, lines, n_lines);
	float nearest[SLICES], leaf[SLICES];   // per slice: the nearest loose thing, the nearest plant
	memset(out, 0, sizeof(float) * SLICES * SLICE_LEN);
	for (int i = 0; i < SLICES; i++)
		out[i * SLICE_LEN + 1] = 1.0f;
	// Plants, else water, else ground: three rays per slice, level and downwards.
	const float tilts[3] = {0.0f, -0.2617994f, -0.6108652f};
	for (int i = 0; i < n; i++) {
		float *o = out + i * SLICE_LEN, side = -fov * 0.5f + fov * (i + 0.5f) / n;
		float plant = sight, water = sight;
		int has_ground = 0;
		for (int k = 0; k < 3; k++) {
			V3 d = direction(eye, side, tilts[k]);
			float t = sight, col[3], high = hi2(-1.0f, lo2(1.0f, tilts[k] / tall));
			const Thing *flat = shoot(&s, from, d, 1 << GROUND | 1 << WATER, 0, &t, col);
			if (flat && plant == sight) {
				if ((int)flat->look[3] == WATER) {
					if (t < water)
						put(o, water = t, sight, col, 1.0f, 0.0f, high);
				} else if (!has_ground && water == sight) {
					put(o, t, sight, col, 1.0f, 0.0f, high);
					has_ground = 1;
				}
			}
			if (t > plant)
				t = plant;
			const Thing *p = shoot(&s, from, d, 1 << PLANT | 1 << BUSH, 0, &t, col);
			if (p)
				put(o, plant = t, sight, col, p->look[4], 0.0f, high);
		}
		nearest[i] = 1e30f;
		leaf[i] = plant;
	}
	// Loose things, berries, ropes and bodies: whatever has its middle (or nearest bit) in
	// a slice, so small things can't slip through between the rays.
	for (int k = 0; k < s.count; k++) {
		const Thing *q = &s.things[k];
		if (q->mesh && (int)q->look[3] != LOOSE)
			continue;
		V3 at = {s.cx[k], s.cy[k], s.cz[k]};
		if (!q->mesh && q->n_points > 1) {
			float best = 1e30f;
			for (int j = 0; j < q->n_points; j++) {
				V3 a = sub((V3){q->points[j * 3], q->points[j * 3 + 1], q->points[j * 3 + 2]}, from);
				if (dot(a, a) < best) {
					best = dot(a, a);
					at = a;
				}
			}
		}
		float dist = sqrtf(dot(at, at));
		if (dist > sight || dist < 0.05f)
			continue;
		float x = eye[0] * at.x + eye[3] * at.y + eye[6] * at.z, y = eye[1] * at.x + eye[4] * at.y + eye[7] * at.z;
		float z = eye[2] * at.x + eye[5] * at.y + eye[8] * at.z;
		float side = atan2f(x, -z), high = atan2f(y, sqrtf(x * x + z * z));
		if (fabsf(side) >= fov * 0.5f || fabsf(high) > tall)
			continue;
		int i = (int)((side + fov * 0.5f) / fov * n);
		if (i < 0 || i >= n || dist >= nearest[i])
			continue;
		float t = hi2(dist - 0.12f, 0.0f), col[3];
		V3 to = mul(at, 1.0f / dist);
		if (shoot(&s, from, to, 1 << GROUND | 1 << PLANT, 0, &t, col))
			continue;   // hidden
		// A plant is nearer somewhere in this slice: the thing still shows if nothing at all
		// grows right in the line to it.
		t = hi2(dist - 0.05f, 0.0f);
		if (dist >= leaf[i] && shoot(&s, from, to, 1 << PLANT | 1 << BUSH, 0, &t, col))
			continue;
		nearest[i] = dist;
		put(out + i * SLICE_LEN, dist, sight, q->look, q->mesh ? q->look[4] : q->look[3], q->mesh ? 0.0f : q->look[4], high / tall);
	}
	drop(&s);
}

// ------------------------------------------------------------------ the nose
enum { SCENTS = 8, SMELL_ROW = 4 + SCENTS };

static void add_smells(const float *how, const float *rows, int n, int skip, float *air) {
	const V3 nose = {how[0], how[1], how[2]}, wind = {how[3], how[4], how[5]};
	const float mixing = how[6], speed = sqrtf(dot(wind, wind));
	for (int i = 0; i < n; i++, rows += SMELL_ROW) {
		V3 way = sub(nose, (V3){rows[0], rows[1], rows[2]});
		float r = sqrtf(dot(way, way));
		if (i == skip || (rows[3] > 0.0f && r > rows[3]))
			continue;
		r = hi2(r, 0.3f);
		float share = 1.0f / (4.0f * 3.14159265f * mixing * r);
		if (speed > 0.01f)
			share *= expf(-(r - dot(way, wind) / speed) * speed / (2.0f * mixing));
		for (int k = 0; k < SCENTS; k++)
			air[k] += rows[4 + k] * share;
	}
}

// ------------------------------------------------------------------ talking to Godot
static struct {
	GDExtensionInterfacePackedFloat32ArrayOperatorIndexConst f32;
	GDExtensionInterfacePackedFloat32ArrayOperatorIndex f32w;
	GDExtensionInterfacePackedVector3ArrayOperatorIndexConst v3;
	GDExtensionInterfacePackedColorArrayOperatorIndexConst color;
	GDExtensionPtrBuiltInMethod f32_size, v3_size, color_size, f32_resize;
	GDExtensionPtrConstructor f32_new;
	GDExtensionPtrDestructor f32_free, v3_free, color_free;
	GDExtensionVariantFromTypeConstructorFunc from_int, from_f32;
	GDExtensionTypeFromVariantConstructorFunc to_int, to_f32, to_v3, to_color, to_xf;
	GDExtensionInterfaceStringNameNewWithUtf8Chars name;
	GDExtensionInterfaceStringNewWithUtf8Chars string;
	GDExtensionInterfaceClassdbRegisterExtensionClass4 reg_class;
	GDExtensionInterfaceClassdbRegisterExtensionClassMethod reg_method;
	GDExtensionInterfaceClassdbUnregisterExtensionClass unreg;
	GDExtensionClassLibraryPtr lib;
} gd;

static int64_t size_of(GDExtensionPtrBuiltInMethod f, const void *arr) {
	int64_t n = 0;
	f((void *)arr, NULL, &n, 0);
	return n;
}

static void p_add_mesh(void *u, GDExtensionClassInstancePtr s, const GDExtensionConstTypePtr *a, GDExtensionTypePtr ret) {
	int64_t nv = size_of(gd.v3_size, a[0]), nc = size_of(gd.color_size, a[1]);
	*(int64_t *)ret = nv < 3 ? -1 : add_mesh((const V3 *)gd.v3(a[0], 0), nv / 3, nc ? (const float *)gd.color(a[1], 0) : NULL, nc);
}

static void p_free_mesh(void *u, GDExtensionClassInstancePtr s, const GDExtensionConstTypePtr *a, GDExtensionTypePtr ret) {
	free_mesh((int)*(const int64_t *)a[0]);
}

typedef void (*Look)(const float *, const float *, const float *, int, const float *, int, float *);

static void p_look(void *u, GDExtensionClassInstancePtr s, const GDExtensionConstTypePtr *a, GDExtensionTypePtr ret) {
	int quick = u != NULL;   // glance() instead of look()
	int64_t n_how = size_of(gd.f32_size, a[1]), n_inst = size_of(gd.f32_size, a[2]), n_lines = size_of(gd.f32_size, a[3]);
	const float *how = n_how >= (quick ? 4 : 8) ? gd.f32(a[1], 0) : NULL;
	int64_t want = !how || how[0] <= 0 ? 0 : quick ? SLICES * SLICE_LEN : (int64_t)how[0] * 4, done = 0;
	const void *arg[1] = {&want};
	gd.f32_resize(ret, arg, &done, 1);
	Look f = quick ? glance : look;
	if (want)
		f(a[0], how, n_inst ? gd.f32(a[2], 0) : NULL, n_inst, n_lines ? gd.f32(a[3], 0) : NULL, n_lines, gd.f32w(ret, 0));
}

// The same through Variants (Godot uses this when it doesn't know the types beforehand).
static void c_add_mesh(void *u, GDExtensionClassInstancePtr s, const GDExtensionConstVariantPtr *v, GDExtensionInt n,
		GDExtensionVariantPtr ret, GDExtensionCallError *e) {
	char pts[16], cols[16];
	int64_t id;
	gd.to_v3(pts, (void *)v[0]);
	gd.to_color(cols, (void *)v[1]);
	const void *a[2] = {pts, cols};
	p_add_mesh(u, s, a, &id);
	gd.v3_free(pts);
	gd.color_free(cols);
	gd.from_int(ret, &id);
}

static void c_free_mesh(void *u, GDExtensionClassInstancePtr s, const GDExtensionConstVariantPtr *v, GDExtensionInt n,
		GDExtensionVariantPtr ret, GDExtensionCallError *e) {
	int64_t id;
	gd.to_int(&id, (void *)v[0]);
	free_mesh((int)id);
}

static void c_look(void *u, GDExtensionClassInstancePtr s, const GDExtensionConstVariantPtr *v, GDExtensionInt n,
		GDExtensionVariantPtr ret, GDExtensionCallError *e) {
	float xf[12];
	char arr[3][16], out[16];
	gd.to_xf(xf, (void *)v[0]);
	for (int i = 0; i < 3; i++)
		gd.to_f32(arr[i], (void *)v[i + 1]);
	gd.f32_new(out, NULL);
	const void *a[4] = {xf, arr[0], arr[1], arr[2]};
	p_look(u, s, a, out);
	gd.from_f32(ret, out);
	gd.f32_free(out);
	for (int i = 0; i < 3; i++)
		gd.f32_free(arr[i]);
}

static void p_smell(void *u, GDExtensionClassInstancePtr s, const GDExtensionConstTypePtr *a, GDExtensionTypePtr ret) {
	int64_t n_how = size_of(gd.f32_size, a[0]), want = n_how >= 10 ? SCENTS : 0, done = 0;
	const void *arg[1] = {&want};
	gd.f32_resize(ret, arg, &done, 1);
	if (!want)
		return;
	const float *how = gd.f32(a[0], 0);
	float air[SCENTS] = {0}, *out = gd.f32w(ret, 0);
	for (int k = 1; k <= 2; k++) {
		int64_t n = size_of(gd.f32_size, a[k]);
		if (n >= SMELL_ROW)
			add_smells(how, gd.f32(a[k], 0), n / SMELL_ROW, k == 1 ? (int)how[9] : -1, air);
	}
	for (int k = 0; k < SCENTS; k++)
		out[k] = lo2(hi2(logf(1.0f + air[k] / how[7]) / how[8], 0.0f), 1.0f);
}

static void c_smell(void *u, GDExtensionClassInstancePtr s, const GDExtensionConstVariantPtr *v, GDExtensionInt n,
		GDExtensionVariantPtr ret, GDExtensionCallError *e) {
	char arr[3][16], out[16];
	for (int i = 0; i < 3; i++)
		gd.to_f32(arr[i], (void *)v[i]);
	gd.f32_new(out, NULL);
	const void *a[3] = {arr[0], arr[1], arr[2]};
	p_smell(u, s, a, out);
	gd.from_f32(ret, out);
	gd.f32_free(out);
	for (int i = 0; i < 3; i++)
		gd.f32_free(arr[i]);
}

static void *no_instance(void *u, GDExtensionBool notify) { return NULL; }
static void no_free(void *u, GDExtensionClassInstancePtr p) {}

static void method(void *cls, const char *name, void *userdata, GDExtensionClassMethodCall call, GDExtensionClassMethodPtrCall ptrcall,
		GDExtensionVariantType ret, int n, const GDExtensionVariantType *types) {
	static uint64_t empty_name, empty_string;   // kept for the whole run
	if (!empty_name) {
		gd.name(&empty_name, "");
		gd.string(&empty_string, "");
	}
	uint64_t arg_names[4], its_name;
	GDExtensionPropertyInfo args[4];
	GDExtensionClassMethodArgumentMetadata meta[4] = {0};
	const char *letters[4] = {"a", "b", "c", "d"};
	gd.name(&its_name, name);
	for (int i = 0; i < n; i++) {
		gd.name(&arg_names[i], letters[i]);
		args[i] = (GDExtensionPropertyInfo){types[i], &arg_names[i], &empty_name, 0, &empty_string, 6};
	}
	GDExtensionPropertyInfo r = {ret, &empty_name, &empty_name, 0, &empty_string, 6};
	GDExtensionClassMethodInfo info = {.name = &its_name, .method_userdata = userdata, .call_func = call, .ptrcall_func = ptrcall,
			.method_flags = GDEXTENSION_METHOD_FLAG_NORMAL | GDEXTENSION_METHOD_FLAG_STATIC,
			.has_return_value = ret != GDEXTENSION_VARIANT_TYPE_NIL, .return_value_info = &r,
			.argument_count = n, .arguments_info = args, .arguments_metadata = meta};
	gd.reg_method(gd.lib, cls, &info);
}

static void start(void *u, GDExtensionInitializationLevel level) {
	if (level != GDEXTENSION_INITIALIZATION_SCENE)
		return;
	uint64_t cls, parent;
	gd.name(&cls, "LidarCore");
	gd.name(&parent, "RefCounted");
	GDExtensionClassCreationInfo4 info = {.is_abstract = 1, .is_exposed = 1,
			.create_instance_func = no_instance, .free_instance_func = no_free};
	gd.reg_class(gd.lib, &cls, &parent, &info);
	const GDExtensionVariantType F = GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY, I = GDEXTENSION_VARIANT_TYPE_INT;
	method(&cls, "add_mesh", NULL, c_add_mesh, p_add_mesh, I, 2, (GDExtensionVariantType[]){
			GDEXTENSION_VARIANT_TYPE_PACKED_VECTOR3_ARRAY, GDEXTENSION_VARIANT_TYPE_PACKED_COLOR_ARRAY});
	method(&cls, "free_mesh", NULL, c_free_mesh, p_free_mesh, GDEXTENSION_VARIANT_TYPE_NIL, 1, &I);
	method(&cls, "look", NULL, c_look, p_look, F, 4, (GDExtensionVariantType[]){GDEXTENSION_VARIANT_TYPE_TRANSFORM3D, F, F, F});
	method(&cls, "glance", &gd, c_look, p_look, F, 4, (GDExtensionVariantType[]){GDEXTENSION_VARIANT_TYPE_TRANSFORM3D, F, F, F});
	method(&cls, "smell", NULL, c_smell, p_smell, F, 3, (GDExtensionVariantType[]){F, F, F});
}

static void stop(void *u, GDExtensionInitializationLevel level) {
	if (level != GDEXTENSION_INITIALIZATION_SCENE)
		return;
	uint64_t cls;
	gd.name(&cls, "LidarCore");
	gd.unreg(gd.lib, &cls);
	for (int i = 0; i < n_meshes; i++)
		free_mesh(i);
	free(meshes);
	meshes = NULL;
	n_meshes = cap_meshes = 0;
}

#ifdef _WIN32
__declspec(dllexport)
#else
__attribute__((visibility("default")))
#endif
GDExtensionBool lidar_core_init(GDExtensionInterfaceGetProcAddress get, GDExtensionClassLibraryPtr lib,
		GDExtensionInitialization *init) {
	gd.lib = lib;
	gd.f32 = (void *)get("packed_float32_array_operator_index_const");
	gd.f32w = (void *)get("packed_float32_array_operator_index");
	gd.v3 = (void *)get("packed_vector3_array_operator_index_const");
	gd.color = (void *)get("packed_color_array_operator_index_const");
	gd.name = (void *)get("string_name_new_with_utf8_chars");
	gd.string = (void *)get("string_new_with_utf8_chars");
	gd.reg_class = (void *)get("classdb_register_extension_class4");
	gd.reg_method = (void *)get("classdb_register_extension_class_method");
	gd.unreg = (void *)get("classdb_unregister_extension_class");
	GDExtensionInterfaceVariantGetPtrBuiltinMethod builtin = (void *)get("variant_get_ptr_builtin_method");
	GDExtensionInterfaceVariantGetPtrConstructor make = (void *)get("variant_get_ptr_constructor");
	GDExtensionInterfaceVariantGetPtrDestructor destroy = (void *)get("variant_get_ptr_destructor");
	GDExtensionInterfaceGetVariantFromTypeConstructor from = (void *)get("get_variant_from_type_constructor");
	GDExtensionInterfaceGetVariantToTypeConstructor to = (void *)get("get_variant_to_type_constructor");
	if (!gd.reg_class || !builtin || !make || !destroy || !from || !to)
		return 0;
	uint64_t size, resize;
	gd.name(&size, "size");
	gd.name(&resize, "resize");
	const GDExtensionVariantType F = GDEXTENSION_VARIANT_TYPE_PACKED_FLOAT32_ARRAY,
			P = GDEXTENSION_VARIANT_TYPE_PACKED_VECTOR3_ARRAY, C = GDEXTENSION_VARIANT_TYPE_PACKED_COLOR_ARRAY;
	gd.f32_size = builtin(F, &size, 3173160232);
	gd.v3_size = builtin(P, &size, 3173160232);
	gd.color_size = builtin(C, &size, 3173160232);
	gd.f32_resize = builtin(F, &resize, 848867239);
	gd.f32_new = make(F, 0);
	gd.f32_free = destroy(F);
	gd.v3_free = destroy(P);
	gd.color_free = destroy(C);
	gd.from_int = from(GDEXTENSION_VARIANT_TYPE_INT);
	gd.from_f32 = from(F);
	gd.to_int = to(GDEXTENSION_VARIANT_TYPE_INT);
	gd.to_f32 = to(F);
	gd.to_v3 = to(P);
	gd.to_color = to(C);
	gd.to_xf = to(GDEXTENSION_VARIANT_TYPE_TRANSFORM3D);
	if (!gd.f32_size || !gd.v3_size || !gd.color_size || !gd.f32_resize)
		return 0;
	init->minimum_initialization_level = GDEXTENSION_INITIALIZATION_SCENE;
	init->initialize = start;
	init->deinitialize = stop;
	return 1;
}
