// The fast part of the AI eyes: shoots lidar dots at triangle meshes, balls and ropes.
// Same job as the slow GDScript version in body/lidar_eyes.gd, which stays as the fallback.
//
// One Godot class, LidarCore, with only static functions:
//   add_mesh(corners, colour of each triangle) -> id        remember a mesh
//   free_mesh(id)
//   look(eye, how, meshes, lines) -> 4 numbers per dot       distance 0..1, r, g, b
//     how    = [dots, sight, wide, wide_up, aim_side, aim_up, borrowed share, focus size]
//     meshes = 16 numbers each: id, basis x, y, z, origin, tint
//     lines  = for each: point count, thickness, r, g, b, then the points (one point = a ball)
// look() only reads, so many agents can look at once from different threads, as long as
// nobody adds or frees meshes meanwhile.
//
// Build: native/build.sh
#include "gdextension_interface.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

typedef struct { float x, y, z; } V3;
static inline V3 sub(V3 a, V3 b) { return (V3){a.x - b.x, a.y - b.y, a.z - b.z}; }
static inline V3 add(V3 a, V3 b) { return (V3){a.x + b.x, a.y + b.y, a.z + b.z}; }
static inline V3 mul(V3 a, float s) { return (V3){a.x * s, a.y * s, a.z * s}; }
static inline float dot(V3 a, V3 b) { return a.x * b.x + a.y * b.y + a.z * b.z; }
static inline V3 cross(V3 a, V3 b) {
	return (V3){a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x};
}

// ------------------------------------------------------------------ meshes
enum { LEAF = 4, STACK = 64 };

typedef struct { V3 lo, hi; int first, count, right; } Node;   // count > 0: leaf; else left = next node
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
			lo.x = fminf(lo.x, p[k].x); lo.y = fminf(lo.y, p[k].y); lo.z = fminf(lo.z, p[k].z);
			hi.x = fmaxf(hi.x, p[k].x); hi.y = fmaxf(hi.y, p[k].y); hi.z = fmaxf(hi.z, p[k].z);
		}
	}
	V3 size = sub(hi, lo);
	m->nodes[me] = (Node){lo, hi, first, count, 0};
	if (count <= LEAF)
		return me;
	sort_axis = size.x > size.y ? (size.x > size.z ? 0 : 2) : (size.y > size.z ? 1 : 2);
	qsort(m->tris + first, count, sizeof(Tri), by_axis);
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
		lo.x = fminf(lo.x, v[i].x); lo.y = fminf(lo.y, v[i].y); lo.z = fminf(lo.z, v[i].z);
		hi.x = fmaxf(hi.x, v[i].x); hi.y = fmaxf(hi.y, v[i].y); hi.z = fmaxf(hi.z, v[i].z);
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
		m->radius = fmaxf(m->radius, sqrtf(dot(d, d)));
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
		float in = fmaxf(fmaxf(fminf(x0, x1), fminf(y0, y1)), fmaxf(fminf(z0, z1), 0.0f));
		float out = fminf(fminf(fmaxf(x0, x1), fmaxf(y0, y1)), fminf(fmaxf(z0, z1), *t));
		if (in > out * 1.00001f + 1e-6f)
			continue;
		if (!n->count) {
			if (top + 2 <= STACK) {
				stack[top++] = n->right;
				stack[top++] = at + 1;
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
			s = fminf(1.0f, fmaxf(0.0f, (k * dot(a, d) - dot(ab, a)) / bottom));
	}
	V3 c = add(a, mul(ab, s));
	float along = dot(c, d), miss2 = dot(c, c) - along * along;
	if (along <= 0.0f || miss2 > thick * thick)
		return 1e30f;
	return along - sqrtf(thick * thick - miss2);
}

// ------------------------------------------------------------------ the dots
static inline float part(double x) { return (float)(x - floor(x)); }

// Where dot i looks, in angles. Same formula as body/lidar_eyes.gd and dot_places()
// in ai/aiworld/interface.py.
static void place_dot(int i, const float *how, float *side, float *up) {
	double k = i;
	if (part(0.5 + k * 0.5497004779019703) < how[6]) {      // lent to the focus
		float r = how[7] * powf(part(0.5 + k * 0.8191725133961645), 0.55f);
		float turn = 6.2831853f * part(0.5 + k * 0.6710436067037893);
		*side = how[4] + r * cosf(turn);
		*up = how[5] + r * sinf(turn);
	} else {
		float r = powf(part(0.5 + k * 0.7548776662466927), 0.55f);
		float turn = 6.2831853f * part(0.5 + k * 0.5698402909980532);
		*side = how[2] * r * cosf(turn);
		*up = how[3] * r * sinf(turn);
	}
}

typedef struct {
	const Mesh *mesh;       // NULL = a line
	V3 origin;              // eye in mesh space
	float inv[9];           // world direction -> mesh direction
	const float *look;      // tint or colour
	const float *points;
	int n_points;
	float thick;
} Thing;

static void look(const float *eye, const float *how, const float *inst, int n_inst,
		const float *lines, int n_lines, float *out) {
	int n = (int)how[0];
	float sight = how[1];
	V3 from = {eye[9], eye[10], eye[11]};   // Transform3D: three rows of the basis, then the origin
	int cap = n_inst / 16 + n_lines / 8 + 1, count = 0;
	Thing *things = malloc(sizeof(Thing) * cap);
	float *buf = malloc(sizeof(float) * cap * 5);
	float *cx = buf, *cy = buf + cap, *cz = buf + cap * 2, *cr = buf + cap * 3, *score = buf + cap * 4;
	for (int i = 0; i + 16 <= n_inst; i += 16) {
		const float *p = inst + i;
		int id = (int)p[0];
		if (id < 0 || id >= n_meshes || !meshes[id])
			continue;
		const Mesh *m = meshes[id];
		V3 bx = {p[1], p[2], p[3]}, by = {p[4], p[5], p[6]}, bz = {p[7], p[8], p[9]};
		V3 at = sub((V3){p[10], p[11], p[12]}, from);
		at = add(at, add(add(mul(bx, m->mid.x), mul(by, m->mid.y)), mul(bz, m->mid.z)));
		float r = m->radius * sqrtf(fmaxf(dot(bx, bx), fmaxf(dot(by, by), dot(bz, bz))));
		if (dot(at, at) > (sight + r) * (sight + r))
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
	for (int i = 0; i + 8 <= n_lines;) {
		const float *p = lines + i;
		int k = (int)p[0];
		if (k < 1 || i + 5 + k * 3 > n_lines)
			break;
		i += 5 + k * 3;
		V3 lo = {p[5], p[6], p[7]}, hi = lo;
		for (int j = 1; j < k; j++) {
			const float *q = p + 5 + j * 3;
			lo.x = fminf(lo.x, q[0]); lo.y = fminf(lo.y, q[1]); lo.z = fminf(lo.z, q[2]);
			hi.x = fmaxf(hi.x, q[0]); hi.y = fmaxf(hi.y, q[1]); hi.z = fmaxf(hi.z, q[2]);
		}
		V3 at = sub(mul(add(lo, hi), 0.5f), from), size = sub(hi, lo);
		float r = sqrtf(dot(size, size)) * 0.5f + p[1];
		if (dot(at, at) > (sight + r) * (sight + r))
			continue;
		things[count] = (Thing){.look = p + 2, .points = p + 5, .n_points = k, .thick = p[1]};
		cx[count] = at.x; cy[count] = at.y; cz[count] = at.z; cr[count] = r;
		count++;
	}
	for (int i = 0; i < n; i++) {
		float side, up;
		place_dot(i, how, &side, &up);
		up = fminf(1.55f, fmaxf(-1.55f, up));
		float lx = sinf(side) * cosf(up), ly = sinf(up), lz = -cosf(side) * cosf(up);
		V3 d = {eye[0] * lx + eye[1] * ly + eye[2] * lz, eye[3] * lx + eye[4] * ly + eye[5] * lz,
				eye[6] * lx + eye[7] * ly + eye[8] * lz};
		for (int k = 0; k < count; k++) {   // > 0: the ray goes through its ball
			float along = cx[k] * d.x + cy[k] * d.y + cz[k] * d.z;
			float miss2 = cx[k] * cx[k] + cy[k] * cy[k] + cz[k] * cz[k] - along * along;
			float a = cr[k] * cr[k] - miss2, b = along + cr[k];
			score[k] = a < b ? a : b;
		}
		float t = sight;
		float col[3] = {0, 0, 0};
		for (int k = 0; k < count; k++) {
			if (score[k] <= 0.0f)
				continue;
			const Thing *q = &things[k];
			if (q->mesh) {
				const float *v = q->inv;
				V3 dir = {v[0] * d.x + v[1] * d.y + v[2] * d.z, v[3] * d.x + v[4] * d.y + v[5] * d.z,
						v[6] * d.x + v[7] * d.y + v[8] * d.z};
				const Tri *h = hit_mesh(q->mesh, q->origin, dir, &t);
				if (h)
					for (int c = 0; c < 3; c++)
						col[c] = h->col[c] * q->look[c];
				continue;
			}
			for (int j = 0; j < (q->n_points > 1 ? q->n_points - 1 : 1); j++) {
				const float *a = q->points + j * 3, *b = q->n_points > 1 ? a + 3 : a;
				float at = hit_line(d, sub((V3){a[0], a[1], a[2]}, from), sub((V3){b[0], b[1], b[2]}, from), q->thick);
				if (at < t) {
					t = fmaxf(at, 0.0f);
					memcpy(col, q->look, sizeof(col));
				}
			}
		}
		out[i * 4] = t / sight;
		for (int c = 0; c < 3; c++)
			out[i * 4 + 1 + c] = t < sight ? col[c] : 0.0f;
	}
	free(things);
	free(buf);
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

static void p_look(void *u, GDExtensionClassInstancePtr s, const GDExtensionConstTypePtr *a, GDExtensionTypePtr ret) {
	int64_t n_how = size_of(gd.f32_size, a[1]), n_inst = size_of(gd.f32_size, a[2]), n_lines = size_of(gd.f32_size, a[3]);
	const float *how = n_how >= 8 ? gd.f32(a[1], 0) : NULL;
	int64_t want = how && how[0] > 0 ? (int64_t)how[0] * 4 : 0, done = 0;
	const void *arg[1] = {&want};
	gd.f32_resize(ret, arg, &done, 1);
	if (want)
		look(a[0], how, n_inst ? gd.f32(a[2], 0) : NULL, n_inst, n_lines ? gd.f32(a[3], 0) : NULL, n_lines, gd.f32w(ret, 0));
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

static void *no_instance(void *u, GDExtensionBool notify) { return NULL; }
static void no_free(void *u, GDExtensionClassInstancePtr p) {}

static void method(void *cls, const char *name, GDExtensionClassMethodCall call, GDExtensionClassMethodPtrCall ptrcall,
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
	GDExtensionClassMethodInfo info = {.name = &its_name, .call_func = call, .ptrcall_func = ptrcall,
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
	method(&cls, "add_mesh", c_add_mesh, p_add_mesh, I, 2, (GDExtensionVariantType[]){
			GDEXTENSION_VARIANT_TYPE_PACKED_VECTOR3_ARRAY, GDEXTENSION_VARIANT_TYPE_PACKED_COLOR_ARRAY});
	method(&cls, "free_mesh", c_free_mesh, p_free_mesh, GDEXTENSION_VARIANT_TYPE_NIL, 1, &I);
	method(&cls, "look", c_look, p_look, F, 4, (GDExtensionVariantType[]){GDEXTENSION_VARIANT_TYPE_TRANSFORM3D, F, F, F});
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

__attribute__((visibility("default")))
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
