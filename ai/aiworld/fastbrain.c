/* The fast version of brain.py: same maths, same results (up to float rounding), in C.
 *
 * Why it is quicker than the numpy version:
 *   - one agent at a time per CPU core, so its weights stay in that core's cache
 *   - switched-off neurons, memory cells and eye inputs are skipped, not multiplied by 0
 *   - gradients are never written to memory: the clip size comes from small T x T tables
 *     (|sum_t a_t b_t'|^2 = sum_ts (a_t.a_s)(b_t.b_s)), then each weight's gradient and
 *     Adam step happen in one go
 *   - vanishingly small numbers are flushed to 0 (they make CPUs crawl)
 *
 * brain.py stays the readable reference. tests/test_fastbrain.py checks the two agree.
 * Built on first use by fastbrain.py. Weight order must match brain_layout() in brain.py.
 */
#include <math.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <omp.h>
#if defined(__x86_64__)
#include <immintrin.h>
#endif

#if defined(__AVX512F__)
#define VL 16
#define NT_MAX 4
#else
#define VL 8
#define NT_MAX 3
#endif
#define MAX_RUNS 64
#define MERGE_GAP 16
typedef float vf __attribute__((vector_size(VL * 4), aligned(4), may_alias));
#define INL static inline __attribute__((always_inline))
#define LOG2PI 1.8378770664093453f

typedef struct {
    int64_t N, D, H, M, A, P;
    float min_log_std, max_log_std;
    float *params, *adam_m, *adam_v, *birth;   /* [N, P] */
    int64_t *adam_t;                           /* [N] */
    float *in_mask, *h_mask, *m_mask;          /* [N, D], [N, H], [N, M] */
    float *surprise;                           /* [D] how much a wrong guess of each input counts */
    float *stakes;                             /* [N] how big its lessons usually are, squared */
} Brain;

/* One window of experience: element [t, row] of X starts at X + t*X_t + row*X_n. */
typedef struct {
    void *X, *Acts;                            /* float32, or float16 if half */
    float *R, *reset, *active, *logp, *m0;
    int64_t X_t, X_n, A_t, A_n, s_t, r_n, reset_n, m0_n;
    int64_t half, use_logp;
} Exp;

typedef struct { float gamma, lam, value_coef, forward_coef, entropy_coef, grad_clip, surprising_move, quiet, stakes_fade, reach, seeing_rate, enough; } Hyper;

typedef struct {
    int64_t W1, b1, Wz, bz, Wr, br, Wc, bc, Wp, bp, wv, bv, Wf, bf, logstd, R, end;
} Off;

static Off offsets(const Brain *b) {
    int64_t D = b->D, H = b->H, M = b->M, A = b->A, F = H + M, o = 0;
    Off f;
    f.W1 = o; o += H * D;  f.b1 = o; o += H;
    f.Wz = o; o += M * F;  f.bz = o; o += M;
    f.Wr = o; o += M * F;  f.br = o; o += M;
    f.Wc = o; o += M * F;  f.bc = o; o += M;
    f.Wp = o; o += A * F;  f.bp = o; o += A;
    f.wv = o; o += F;      f.bv = o; o += 1;
    f.Wf = o; o += D * (F + A); f.bf = o; o += D;
    f.logstd = o; o += A;
    f.R = o; o += A * D;
    f.end = o;
    return f;
}

/* ------------------------------------------------------------------ small tools */
static unsigned flush_tiny_on(void) {
#if defined(__x86_64__)
    unsigned old = _mm_getcsr();
    _mm_setcsr(old | 0x8040);
    return old;
#else
    return 0;
#endif
}
static void flush_tiny_restore(unsigned old) {
#if defined(__x86_64__)
    _mm_setcsr(old);
#else
    (void)old;
#endif
}

/* load / store only the first n floats of a vector (n < VL), the rest reads as 0 */
INL vf load_part(const float *p, int n) {
#if defined(__AVX512F__)
    return (vf)_mm512_maskz_loadu_ps((__mmask16)((1u << n) - 1), p);
#else
    vf v = {0};
    memcpy(&v, p, (size_t)n * 4);
    return v;
#endif
}
INL void store_part(float *p, vf v, int n) {
#if defined(__AVX512F__)
    _mm512_mask_storeu_ps(p, (__mmask16)((1u << n) - 1), (__m512)v);
#else
    memcpy(p, &v, (size_t)n * 4);
#endif
}

INL float hsum(vf v) { float s = 0; for (int i = 0; i < VL; i++) s += v[i]; return s; }
/* y[0..3] += the sums of a, b, c, d */
INL void add_sums4(float *y, vf a, vf b, vf c, vf d) {
#if defined(__AVX512F__)
#define HALF(v) _mm256_add_ps(_mm512_castps512_ps256((__m512)(v)), \
                              _mm256_castpd_ps(_mm512_extractf64x4_pd(_mm512_castps_pd((__m512)(v)), 1)))
#elif defined(__AVX__)
#define HALF(v) ((__m256)(v))
#endif
#if defined(__AVX__)
    __m256 s = _mm256_hadd_ps(_mm256_hadd_ps(HALF(a), HALF(b)), _mm256_hadd_ps(HALF(c), HALF(d)));
    __m128 q = _mm_add_ps(_mm256_castps256_ps128(s), _mm256_extractf128_ps(s, 1));
    _mm_storeu_ps(y, _mm_add_ps(_mm_loadu_ps(y), q));
#undef HALF
#else
    y[0] += hsum(a); y[1] += hsum(b); y[2] += hsum(c); y[3] += hsum(d);
#endif
}

INL float expf_fast(float x) {
    x = x > 88.0f ? 88.0f : x;
    x = x < -87.0f ? -87.0f : x;
    float n = __builtin_floorf(x * 1.44269504088896341f + 0.5f);
    float r = x - n * 0.693359375f + n * 2.12194440e-4f;
    float p = 1.9875691500e-4f;
    p = p * r + 1.3981999507e-3f;
    p = p * r + 8.3334519073e-3f;
    p = p * r + 4.1665795894e-2f;
    p = p * r + 1.6666665459e-1f;
    p = p * r + 5.0000001201e-1f;
    p = p * r * r + r + 1.0f;
    union { int32_t i; float f; } u;
    u.i = ((int32_t)n + 127) << 23;
    return p * u.f;
}
INL float sigf(float x) { return 1.0f / (1.0f + expf_fast(-(x < -30 ? -30.0f : x > 30 ? 30.0f : x))); }
INL float tanhf_fast(float x) {
    float s = x * x;                          /* small x: series-like fit keeps precision */
    float p = -5.70498872745e-3f;
    p = p * s + 2.06390887954e-2f;
    p = p * s - 5.37397155531e-2f;
    p = p * s + 1.33314422036e-1f;
    p = p * s - 3.33332819422e-1f;
    float small = p * s * x + x;
    float c = x < -10 ? -10.0f : x > 10 ? 10.0f : x;
    float big = 1.0f - 2.0f / (expf_fast(2.0f * c) + 1.0f);
    return s < 0.390625f ? small : big;
}

/* The on-stretches of a 0/1 mask. Short gaps are merged (their inputs are 0 anyway). */
typedef struct { int n; int a[MAX_RUNS], b[MAX_RUNS]; } Runs;
static void find_runs(const float *mask, int n, Runs *r) {
    r->n = 0;
    for (int i = 0; i < n;) {
        if (mask[i] == 0.0f) { i++; continue; }
        int j = i;
        while (j < n && mask[j] != 0.0f) j++;
        if (r->n && (i - r->b[r->n - 1] < MERGE_GAP || r->n == MAX_RUNS)) r->b[r->n - 1] = j;
        else { r->a[r->n] = i; r->b[r->n] = j; r->n++; }
        i = j;
    }
}
static int last_on(const float *mask, int n) { while (n > 0 && mask[n - 1] == 0.0f) n--; return n; }

/* ------------------------------------------------------------------ matrix kernels */
/* y[t*yst + k] += W[k,:] . x[t,:] for nr rows and nt input vectors at once */
INL void dot_block(const float *W, int64_t wst, const float *x, int64_t xst, int n,
                   float *y, int64_t yst, const int nr, const int nt) {
    vf acc[4][4];
    for (int k = 0; k < nr; k++) for (int t = 0; t < nt; t++) acc[k][t] = (vf){0};
    int j = 0;
    for (; j + VL <= n; j += VL)
        for (int t = 0; t < nt; t++) {
            vf xv = *(const vf *)(x + t * xst + j);
            for (int k = 0; k < nr; k++) acc[k][t] += *(const vf *)(W + k * wst + j) * xv;
        }
    if (j < n) {
        vf w[4];
        for (int k = 0; k < nr; k++) w[k] = load_part(W + k * wst + j, n - j);
        for (int t = 0; t < nt; t++) {
            vf xv = load_part(x + t * xst + j, n - j);
            for (int k = 0; k < nr; k++) acc[k][t] += w[k] * xv;
        }
    }
    for (int t = 0; t < nt; t++) {
        if (nr == 4) add_sums4(y + t * yst, acc[0][t], acc[1][t], acc[2][t], acc[3][t]);
        else y[t * yst] += hsum(acc[0][t]);
    }
}
/* Y[T, rows] += X[T, n] W[rows, n]' */
static void mul(const float *W, int64_t wst, int rows, const float *x, int64_t xst, int T, int n,
                float *y, int64_t yst) {
    for (int k = 0; k < rows;) {
        int nr = rows - k >= 4 ? 4 : 1;
        for (int t = 0; t < T;) {
            int left = T - t, nt = left >= NT_MAX ? NT_MAX : left >= 2 ? 2 : 1;
            const float *w = W + k * wst, *xx = x + t * xst;
            float *yy = y + t * yst + k;
            if (nr == 4) {
                if (nt == NT_MAX) dot_block(w, wst, xx, xst, n, yy, yst, 4, NT_MAX);
                else if (nt == 2) dot_block(w, wst, xx, xst, n, yy, yst, 4, 2);
                else dot_block(w, wst, xx, xst, n, yy, yst, 4, 1);
            } else {
                if (nt == NT_MAX) dot_block(w, wst, xx, xst, n, yy, yst, 1, NT_MAX);
                else if (nt == 2) dot_block(w, wst, xx, xst, n, yy, yst, 1, 2);
                else dot_block(w, wst, xx, xst, n, yy, yst, 1, 1);
            }
            t += nt;
        }
        k += nr;
    }
}
/* out[..] += sum_k d[k] W[k, ..] for nv vectors side by side; the last one may be partly used */
INL void tmul_block(const float *W, int64_t wst, int rows, const float *d, float *out, const int nv, const int part) {
    vf a[4], b[4];       /* two running sums each, so the CPU never waits for the last add */
    for (int i = 0; i < nv; i++) { a[i] = (vf){0}; b[i] = (vf){0}; }
#define PIECE(p, i) (part && (i) == nv - 1 ? load_part((p) + (i) * VL, part) : *(const vf *)((p) + (i) * VL))
    int k = 0;
    for (; k + 2 <= rows; k += 2) {
        const float *w = W + k * wst, *u = w + wst;
        for (int i = 0; i < nv; i++) { a[i] += d[k] * PIECE(w, i); b[i] += d[k + 1] * PIECE(u, i); }
    }
    if (k < rows) for (int i = 0; i < nv; i++) a[i] += d[k] * PIECE(W + k * wst, i);
    for (int i = 0; i < nv; i++) {
        vf sum = PIECE(out, i) + a[i] + b[i];
        if (part && i == nv - 1) store_part(out + i * VL, sum, part);
        else *(vf *)(out + i * VL) = sum;
    }
#undef PIECE
}
/* out[n] += sum_k d[k] W[k, :]   (backwards through a layer) */
static void tmul(const float *W, int64_t wst, int rows, const float *d, int n, float *restrict out) {
    int j = 0;
    for (; j + 4 * VL <= n; j += 4 * VL) tmul_block(W + j, wst, rows, d, out + j, 4, 0);
    for (; j + VL <= n; j += VL) tmul_block(W + j, wst, rows, d, out + j, 1, 0);
    if (j < n) tmul_block(W + j, wst, rows, d, out + j, 1, n - j);
}

/* ------------------------------------------------------------------ gradient size and Adam */
#define T_MAX 128
/* G[t,s] += x_t . x_s (lower half) */
static void gram(const float *x, int64_t st, int T, int n, float *G) {
    for (int t = 0; t < T; t++) mul(x, st, t + 1, x + t * st, st, 1, n, G + (int64_t)t * T, T);
}
/* |sum_t d_t (x_t, 1)'|^2 */
static double grad_norm2(const float *Gd, const float *Gx, int T) {
    double s = 0;
    for (int t = 0; t < T; t++) {
        for (int u = 0; u < t; u++) s += 2.0 * Gd[t * T + u] * (Gx[t * T + u] + 1.0);
        s += (double)Gd[t * T + t] * (Gx[t * T + t] + 1.0);
    }
    return s;
}

typedef struct { float scale, c1, c2; } Adam;
INL void adam_span(float *restrict p, float *restrict m, float *restrict v, const float *restrict g, int n, Adam a) {
    for (int i = 0; i < n; i++) {
        float gi = g[i] * a.scale;
        float mi = 0.9f * m[i] + 0.1f * gi;
        float vi = 0.999f * v[i] + 0.001f * (gi * gi);
        m[i] = mi;
        v[i] = vi;
        p[i] -= a.c1 * mi / (__builtin_sqrtf(vi * a.c2) + 1e-8f);
    }
}
#define CHUNK (4 * VL)
/* row weights p[n] with gradient sum_t c[t] x[t,:] */
static void row_update(float *p, float *m, float *v, const float *c, const float *x, int64_t xst,
                       int T, int n, Adam a) {
    float g[CHUNK] __attribute__((aligned(64)));
    int j = 0;
    for (; j + CHUNK <= n; j += CHUNK) {
        vf g0 = {0}, g1 = {0}, g2 = {0}, g3 = {0};
        for (int t = 0; t < T; t++) {
            const float *xx = x + t * xst + j;
            g0 += c[t] * *(const vf *)xx; g1 += c[t] * *(const vf *)(xx + VL);
            g2 += c[t] * *(const vf *)(xx + 2 * VL); g3 += c[t] * *(const vf *)(xx + 3 * VL);
        }
        *(vf *)g = g0; *(vf *)(g + VL) = g1; *(vf *)(g + 2 * VL) = g2; *(vf *)(g + 3 * VL) = g3;
        adam_span(p + j, m + j, v + j, g, CHUNK, a);
    }
    for (; j < n; j += VL) {
        int left = n - j < VL ? n - j : VL;
        vf g0 = {0};
        if (left == VL) for (int t = 0; t < T; t++) g0 += c[t] * *(const vf *)(x + t * xst + j);
        else for (int t = 0; t < T; t++) g0 += c[t] * load_part(x + t * xst + j, left);
        *(vf *)g = g0;
        if (left == VL) adam_span(p + j, m + j, v + j, g, VL, a);
        else {
            /* the last few weights: step them in a full-width copy */
            float P[VL] = {0}, Mm[VL] = {0}, V[VL] = {0};
            store_part(P, load_part(p + j, left), left);
            store_part(Mm, load_part(m + j, left), left);
            store_part(V, load_part(v + j, left), left);
            adam_span(P, Mm, V, g, VL, a);
            store_part(p + j, *(vf *)P, left);
            store_part(m + j, *(vf *)Mm, left);
            store_part(v + j, *(vf *)V, left);
        }
    }
}
typedef struct { float *p, *m, *v; } Wts;
/* one layer: weights at W (rows x cols), biases at b; d[T, rows] (deltas), x[T, cols] (inputs) */
static void layer_update(Wts w, int64_t W, int64_t wst, int64_t b, int rows, const float *d, int64_t dst,
                         const float *x, int64_t xst, int T, const Runs *cols, Adam a) {
    float c[T_MAX], gb;
    for (int q = 0; q < cols->n; q++)
        for (int s = cols->a[q]; s < cols->b[q]; s += 512) {      /* keeps x in the nearest cache */
            int n = cols->b[q] - s < 512 ? cols->b[q] - s : 512;
            for (int k = 0; k < rows; k++) {
                for (int t = 0; t < T; t++) c[t] = d[t * dst + k];
                int64_t o = W + k * wst + s;
                row_update(w.p + o, w.m + o, w.v + o, c, x + s, xst, T, n, a);
            }
        }
    for (int k = 0; k < rows; k++) {
        gb = 0;
        for (int t = 0; t < T; t++) gb += d[t * dst + k];
        adam_span(w.p + b + k, w.m + b + k, w.v + b + k, &gb, 1, a);
    }
}

/* Rare path: something was NaN or infinite. Build the gradient, zero the broken entries,
 * then clip and step, exactly like the numpy version. */
static double broken_update(const Brain *B, Wts w, const Off *o, int T, const float *const d[7],
                            const int64_t dst[7], const float *const x[7], const int64_t xst[7],
                            const float *dls, float clip, Adam a, float seeing_rate) {
    int64_t F = B->H + B->M;
    const int64_t W[7] = {o->W1, o->Wz, o->Wr, o->Wc, o->wv, o->Wp, o->Wf};
    const int64_t b[7] = {o->b1, o->bz, o->br, o->bc, o->bv, o->bp, o->bf};
    const int64_t rows[7] = {B->H, B->M, B->M, B->M, 1, B->A, B->D};
    const int64_t cols[7] = {B->D, F, F, F, F, F, F + B->A};
    float *g = calloc(o->R, sizeof(float));
    if (!g) return NAN;
    for (int l = 0; l < 7; l++)
        for (int64_t k = 0; k < rows[l]; k++)
            for (int t = 0; t < T; t++) {
                float c = d[l][t * dst[l] + k];
                if (c == 0.0f) continue;
                for (int64_t j = 0; j < cols[l]; j++) g[W[l] + k * cols[l] + j] += c * x[l][t * xst[l] + j];
                g[b[l] + k] += c;
            }
    memcpy(g + o->logstd, dls, B->A * sizeof(float));
    double n2 = 0;
    for (int64_t i = 0; i < o->R; i++) {
        if (!__builtin_isfinite(g[i])) g[i] = 0;
        n2 += (double)g[i] * g[i];
    }
    double norm = sqrt(n2);
    a.scale = (float)fmin(1.0, clip / (norm + 1e-8));
    Adam slow = a;
    slow.c1 *= seeing_rate;
    const int see = (int)o->Wp;      /* W1 .. bc come before Wp */
    adam_span(w.p, w.m, w.v, g, see, slow);
    adam_span(w.p + see, w.m + see, w.v + see, g + see, (int)o->R - see, a);
    free(g);
    return norm;
}

/* ------------------------------------------------------------------ thinking */
/* z, r, c and new memory for one tick. h = [e, m], h2 gets [e, r*m]. */
static void gru(const Brain *B, const Off *o, const float *p, const float *mm, int mu_, const float *h,
                float *h2, float *z, float *r, float *c, float *m_new) {
    int H = B->H, M = B->M, F = H + M;
    const float *m = h + H;
    memcpy(z, p + o->bz, M * 4); memcpy(r, p + o->br, M * 4); memcpy(c, p + o->bc, M * 4);
    mul(p + o->Wz, F, mu_, h, F, 1, F, z, M);
    mul(p + o->Wr, F, M, h, F, 1, F, r, M);
    for (int i = 0; i < M; i++) { z[i] = sigf(z[i]); r[i] = sigf(r[i]); }
    memcpy(h2, h, H * 4);
    for (int i = 0; i < M; i++) h2[H + i] = r[i] * m[i];
    mul(p + o->Wc, F, mu_, h2, F, 1, F, c, M);
    for (int i = 0; i < M; i++) {
        c[i] = tanhf_fast(c[i]);
        m_new[i] = ((1.0f - z[i]) * m[i] + z[i] * c[i]) * mm[i];
    }
}

/* One tick for the `n` agents in `who`. Other rows of the outputs are left alone.
 * Agents with forced[i] != 0 do override[i] instead of what they picked. */
void fb_act(const Brain *B, int64_t n, const int64_t *who, const float *x_all, const float *noise,
            const float *noise_scale, const float *override, const float *forced, float *memory, float *act, float *mu, float *logp, float *value,
            float *pred, int threads) {
    const Off o = offsets(B);
    const int D = B->D, H = B->H, M = B->M, A = B->A, F = H + M;
#pragma omp parallel num_threads(threads)
    {
        unsigned csr = flush_tiny_on();
        float *buf = aligned_alloc(64, ((size_t)(D + 3 * F + 3 * M + A) * 4 + 127) / 64 * 64);
        float *xm = buf, *h = xm + D, *h2 = h + F, *g = h2 + F, *z = g + F + A, *r = z + M, *c = r + M;
#pragma omp for schedule(dynamic, 2)
        for (int64_t q = 0; q < n; q++) {
            const int64_t i = who[q];
            const float *p = B->params + i * B->P, *x = x_all + i * D, *im = B->in_mask + i * D;
            const float *hm = B->h_mask + i * H;
            Runs in;
            find_runs(im, D, &in);
            for (int j = 0; j < D; j++) xm[j] = x[j] * im[j];
            memcpy(h, p + o.b1, H * 4);
            float *u = mu + i * A;
            memcpy(u, p + o.bp, A * 4);
            const int hu = last_on(hm, H), mc = last_on(B->m_mask + i * M, M);
            for (int s = 0; s < in.n; s++) {
                int a = in.a[s], len = in.b[s] - a;
                mul(p + o.W1 + a, D, hu, xm + a, D, 1, len, h, H);
                mul(p + o.R + a, D, A, xm + a, D, 1, len, u, A);
            }
            for (int j = 0; j < H; j++) h[j] = tanhf_fast(h[j]) * hm[j];
            memcpy(h + H, memory + i * M, M * 4);
            memcpy(g, h, H * 4);
            gru(B, &o, p, B->m_mask + i * M, mc, h, h2, z, r, c, g + H);
            memcpy(memory + i * M, g + H, M * 4);
            mul(p + o.Wp, F, A, g, F, 1, F, u, A);
            float v = p[o.bv];
            mul(p + o.wv, F, 1, g, F, 1, F, &v, 1);
            value[i] = v;
            for (int k = 0; k < A; k++) {
                float ls = p[o.logstd + k];
                ls = ls < B->min_log_std ? B->min_log_std : ls > B->max_log_std ? B->max_log_std : ls;
                float std = expf_fast(ls) * noise_scale[i], a = u[k] + std * noise[i * A + k];
                if (forced[i] != 0.0f) a = override[i * A + k];
                float dd = (a - u[k]) / std;
                logp[i * A + k] = -0.5f * (dd * dd + 2.0f * logf(std) + LOG2PI);
                act[i * A + k] = g[F + k] = a;
            }
            float *pr = pred + i * D;
            for (int s = 0; s < in.n; s++) {
                int a = in.a[s], len = in.b[s] - a;
                memcpy(pr + a, p + o.bf + a, len * 4);
                mul(p + o.Wf + (int64_t)a * (F + A), F + A, len, g, F + A, 1, F + A, pr + a, D);
            }
            for (int j = 0; j < D; j++) pr[j] *= im[j];
        }
        free(buf);
        flush_tiny_restore(csr);
    }
}

/* ------------------------------------------------------------------ learning */
static void read_floats(const void *base, int64_t off, int half, int n, float *out) {
    if (!half) { memcpy(out, (const float *)base + off, n * 4); return; }
    const uint16_t *h = (const uint16_t *)base + off;
    int i = 0;
#if defined(__F16C__)
    for (; i + 8 <= n; i += 8) _mm256_storeu_ps(out + i, _mm256_cvtph_ps(_mm_loadu_si128((const __m128i *)(h + i))));
#endif
    for (; i < n; i++) {
        uint32_t s = (uint32_t)(h[i] & 0x8000) << 16, e = (h[i] >> 10) & 31, f = h[i] & 1023;
        union { uint32_t i; float f; } u;
        if (e == 0) { out[i] = (s ? -1.0f : 1.0f) * (float)f * 5.9604644775390625e-8f; continue; }
        u.i = s | (e == 31 ? 0x7f800000u : (e + 112) << 23) | f << 13;
        out[i] = u.f;
    }
}

/* One learning step for the `n` agents in `who`; row[q] says where agent q's window is stored.
 * stats [n, 4] = value loss, prediction loss, mean advantage, gradient size. Returns 0 if ok. */
int fb_learn(const Brain *B, int64_t n, const int64_t *who, const int64_t *row, const Exp *E, int64_t T64,
             const Hyper *hy, const float *lr, float *stats, int threads) {
    const Off o = offsets(B);
    const int T = (int)T64, D = B->D, H = B->H, M = B->M, A = B->A, F = H + M, FA = F + A, T1 = T + 1;
    if (T > T_MAX) return 2;
    /* what each agent keeps between the two halves of the job */
    const int64_t s_xm = 0, s_h = s_xm + (int64_t)T1 * D, s_h2 = s_h + (int64_t)T1 * F, s_g = s_h2 + (int64_t)T1 * F,
                  s_e = s_g + (int64_t)T1 * FA, s_z = s_e + (int64_t)T1 * H, s_r = s_z + (int64_t)T1 * M,
                  s_c = s_r + (int64_t)T1 * M, s_err = s_c + (int64_t)T1 * M, s_mu = s_err + (int64_t)T * D,
                  s_V = s_mu + (int64_t)T * A, s_adv = s_V + T1, s_rho = s_adv + T, s_end = s_rho + (int64_t)T * A;
    const int64_t room = (s_end + 31) / 16 * 16;
    static float *mem = NULL;
    static int64_t mem_size = 0;
    if (room * n > mem_size) {
        free(mem);
        mem = aligned_alloc(64, (size_t)(room * n) * 4);
        mem_size = mem ? room * n : 0;
        if (!mem) return 1;
    }
#pragma omp parallel num_threads(threads)
    {
        unsigned csr = flush_tiny_on();
        /* ---- first half: replay the window forwards, how good did it turn out? */
#pragma omp for schedule(dynamic, 1)
        for (int64_t q = 0; q < n; q++) {
            const int64_t i = who[q], rw = row[q];
            const float *p = B->params + i * B->P, *im = B->in_mask + i * D, *hm = B->h_mask + i * H;
            const float *mm = B->m_mask + i * M;
            float *S = mem + q * room, *xm = S + s_xm, *h = S + s_h, *g = S + s_g, *er = S + s_e;
            float *V = S + s_V, *mu = S + s_mu, *err = S + s_err, *adv = S + s_adv, *rho = S + s_rho;
            const float *R = E->R + rw * E->r_n, *act = E->active + rw * E->r_n, *res = E->reset + rw * E->reset_n;
            const int hu = last_on(hm, H), mc = last_on(mm, M);
            Runs in;
            find_runs(im, D, &in);
            for (int t = 0; t < T1; t++) {
                float *xt = xm + (int64_t)t * D;
                read_floats(E->X, t * E->X_t + rw * E->X_n, E->half, D, xt);
                for (int j = 0; j < D; j++) xt[j] *= im[j];
                memcpy(er + t * H, p + o.b1, H * 4);
                if (t < T) {
                    read_floats(E->Acts, t * E->A_t + rw * E->A_n, E->half, A, g + t * FA + F);
                    memcpy(mu + t * A, p + o.bp, A * 4);
                }
                V[t] = p[o.bv];
            }
            for (int s = 0; s < in.n; s++) {
                int a = in.a[s], len = in.b[s] - a;
                mul(p + o.W1 + a, D, hu, xm + a, D, T1, len, er, H);
                mul(p + o.R + a, D, A, xm + a, D, T, len, mu, A);
            }
            for (int j = 0; j < T1 * H; j++) er[j] = tanhf_fast(er[j]);
            float m[M];
            memcpy(m, E->m0 + rw * E->m0_n, M * 4);
            for (int t = 0; t < T1; t++) {
                float *ht = h + t * F, *ft = g + t * FA, keep = 1.0f - res[t * E->s_t];
                for (int j = 0; j < H; j++) ht[j] = ft[j] = er[t * H + j] * hm[j];
                for (int j = 0; j < M; j++) ht[H + j] = m[j] * keep;
                gru(B, &o, p, mm, mc, ht, S + s_h2 + t * F, S + s_z + t * M, S + s_r + t * M, S + s_c + t * M, ft + H);
                memcpy(m, ft + H, M * 4);
            }
            mul(p + o.wv, F, 1, g, FA, T1, F, V, 1);
            mul(p + o.Wp, F, A, g, FA, T, F, mu, A);
            /* guess of the next senses, and how wrong it was */
            float d_eff = 0, floss = 0;
            for (int j = 0; j < D; j++) d_eff += im[j] * B->surprise[j];
            d_eff = d_eff < 1 ? 1 : d_eff;
            memset(err, 0, (size_t)T * D * 4);
            for (int s = 0; s < in.n; s++)
                for (int a = in.a[s]; a < in.b[s]; a += 64) {
                    int len = in.b[s] - a < 64 ? in.b[s] - a : 64;
                    for (int t = 0; t < T; t++) memcpy(err + (int64_t)t * D + a, p + o.bf + a, len * 4);
                    mul(p + o.Wf + (int64_t)a * FA, FA, len, g, FA, T, FA, err + a, D);
                }
            for (int t = 0; t < T; t++) {
                float valid = 1.0f - res[(t + 1) * E->s_t], *et = err + (int64_t)t * D, *xn = xm + (int64_t)(t + 1) * D;
                for (int j = 0; j < D; j++) { et[j] = (et[j] - xn[j]) * im[j] * valid; floss += et[j] * et[j] * B->surprise[j]; }
            }
            /* advantages (GAE); a reset at t+1 means that life ended */
            float last = 0, vloss = 0, madv = 0;
            for (int t = T - 1; t >= 0; t--) {
                float cont = 1.0f - res[(t + 1) * E->s_t];
                float delta = R[t * E->s_t] + hy->gamma * cont * V[t + 1] - V[t];
                last = delta + hy->gamma * hy->lam * cont * last;
                adv[t] = last;
                vloss += 0.5f * last * last;
                madv += last;
                for (int k = 0; k < A; k++) rho[t * A + k] = 1.0f;
                if (E->use_logp) {
                    /* a memory: each part of the move counts until its lesson has been learned, see brain.py */
                    const float *blp = E->logp + t * E->A_t + rw * E->A_n;
                    for (int k = 0; k < A; k++) {
                        float ls = p[o.logstd + k];
                        ls = ls < B->min_log_std ? B->min_log_std : ls > B->max_log_std ? B->max_log_std : ls;
                        float dd = (g[t * FA + F + k] - mu[t * A + k]) * expf_fast(-ls);
                        float df = -0.5f * (dd * dd + 2.0f * ls + LOG2PI) - blp[k];
                        float likelier = expf_fast(df < -20 ? -20.0f : df > 20 ? 20.0f : df);
                        const int learned = last > 0 ? likelier > 1.0f + hy->enough : likelier < 1.0f - hy->enough;
                        rho[t * A + k] = learned ? 0.0f : likelier < 1.0f ? likelier : 1.0f;
                    }
                }
            }
            stats[q * 4] = vloss / T;
            stats[q * 4 + 1] = 0.5f * floss / T / d_eff;
            stats[q * 4 + 2] = madv / T;
        }
        /* ---- second half: backwards through time, then change the weights */
        float *w_ = aligned_alloc(64, ((size_t)(T * (H + 3 * M + 1 + A + F) + 2 * A + 13 * T * T) * 4 + 127) / 64 * 64);
        float *DA1 = w_, *DAZ = DA1 + T * H, *DAR = DAZ + T * M, *DAC = DAR + T * M, *DV = DAC + T * M,
              *DMU = DV + T, *DF = DMU + T * A, *dls = DF + T * F, *istd = dls + A, *G = istd + A;
#pragma omp for schedule(dynamic, 1)
        for (int64_t q = 0; q < n; q++) {
            const int64_t i = who[q], rw = row[q];
            Wts w = {B->params + i * B->P, B->adam_m + i * B->P, B->adam_v + i * B->P};
            const float *p = w.p, *im = B->in_mask + i * D, *hm = B->h_mask + i * H, *mm = B->m_mask + i * M;
            float *S = mem + q * room, *xm = S + s_xm, *h = S + s_h, *h2 = S + s_h2, *g = S + s_g, *er = S + s_e;
            float *mu = S + s_mu, *err = S + s_err, *adv = S + s_adv, *rho = S + s_rho;
            const float *act = E->active + rw * E->r_n, *res = E->reset + rw * E->reset_n;
            const int hu = last_on(hm, H), mc = last_on(mm, M);
            /* how big is this lesson next to its usual ones? (see brain.py) */
            float now = 0, seen = 0, usual = B->stakes[i];
            for (int t = 0; t < T; t++) if (act[t * E->s_t] > 0) { now += adv[t] * adv[t]; seen++; }
            now /= seen < 1 ? 1 : seen;
            if (!isfinite(now)) now = 0;
            else if (!E->use_logp && seen > 0) {
                usual += hy->stakes_fade * (now - usual);
                B->stakes[i] = usual = usual > now ? usual : now;
            }
            float most = usual > now ? usual : now, floor2 = hy->quiet * hy->quiet;
            const float yard = 1.0f / sqrtf(most > floor2 ? most : floor2);
            float n_act = 0, d_eff = 0;
            for (int t = 0; t < T; t++) n_act += act[t * E->s_t];
            for (int j = 0; j < D; j++) d_eff += im[j] * B->surprise[j];
            d_eff = d_eff < 1 ? 1 : d_eff;
            const float per = 1.0f / (n_act < 1 ? 1 : n_act);
            for (int k = 0; k < A; k++) {
                float ls = p[o.logstd + k];
                ls = ls < B->min_log_std ? B->min_log_std : ls > B->max_log_std ? B->max_log_std : ls;
                istd[k] = expf_fast(-ls);
                dls[k] = -hy->entropy_coef * n_act;
            }
            for (int t = 0; t < T; t++) {
                for (int k = 0; k < A; k++) {
                    float wt = rho[t * A + k] * (adv[t] * yard) * act[t * E->s_t];
                    float dd = (g[t * FA + F + k] - mu[t * A + k]) * istd[k];
                    /* moves the brain would never pick itself (possession): learn gently, see brain.py */
                    const float lim = hy->surprising_move, near = dd > lim ? lim : dd < -lim ? -lim : dd;
                    const int odd = dd > lim || dd < -lim;
                    const float m = mu[t * A + k], over = m > 1.0f ? m - 1.0f : m < -1.0f ? m + 1.0f : 0.0f;
                    DMU[t * A + k] = (hy->reach * over * act[t * E->s_t]
                                      - (odd && wt < 0 ? 0.0f : wt) * near * istd[k]) * per;
                    if (!odd) dls[k] -= wt * (dd * dd - 1.0f);
                }
                DV[t] = -hy->value_coef * adv[t] / T;
            }
            for (int k = 0; k < A; k++) {
                float raw = p[o.logstd + k];
                dls[k] = raw >= B->min_log_std && raw <= B->max_log_std ? dls[k] * per : 0.0f;
            }
            Runs in, all_f = {1, {0}, {F}}, all_g = {1, {0}, {FA}};
            find_runs(im, D, &in);
            const float fs = hy->forward_coef / (d_eff * T);
            for (int t = 0; t < T; t++)
                for (int j = 0; j < D; j++) err[(int64_t)t * D + j] *= fs * B->surprise[j];
            /* pushes on the thoughts [e, m] from the value, action and prediction parts */
            for (int t = 0; t < T; t++) {
                for (int j = 0; j < F; j++) DF[t * F + j] = DV[t] * p[o.wv + j];
                tmul(p + o.Wp, F, A, DMU + t * A, F, DF + t * F);
            }
            for (int s = 0; s < in.n; s++)
                for (int a = in.a[s]; a < in.b[s]; a += 64) {
                    int len = in.b[s] - a < 64 ? in.b[s] - a : 64;
                    for (int t = 0; t < T; t++)
                        tmul(p + o.Wf + (int64_t)a * FA, FA, len, err + (int64_t)t * D + a, F, DF + t * F);
                }
            /* backwards through memory */
            float carry[M], dh2[F], dhc[F];
            memset(carry, 0, sizeof carry);
            for (int t = T - 1; t >= 0; t--) {
                const float *z = S + s_z + t * M, *r = S + s_r + t * M, *c = S + s_c + t * M, *m = h + t * F + H;
                float *daz = DAZ + t * M, *dar = DAR + t * M, *dac = DAC + t * M, *df = DF + t * F, dm[M];
                for (int j = 0; j < M; j++) {
                    float dn = (df[H + j] + carry[j]) * mm[j];
                    daz[j] = dn * (c[j] - m[j]) * z[j] * (1.0f - z[j]);
                    dm[j] = dn * (1.0f - z[j]);
                    dac[j] = dn * z[j] * (1.0f - c[j] * c[j]);
                }
                memset(dh2, 0, sizeof dh2); memset(dhc, 0, sizeof dhc);
                tmul(p + o.Wc, F, mc, dac, F, dh2);
                for (int j = 0; j < M; j++) {
                    dm[j] += dh2[H + j] * r[j];
                    dar[j] = dh2[H + j] * m[j] * r[j] * (1.0f - r[j]);
                }
                tmul(p + o.Wz, F, mc, daz, F, dhc);
                tmul(p + o.Wr, F, M, dar, F, dhc);
                float keep = 1.0f - res[t * E->s_t];
                for (int j = 0; j < M; j++) carry[j] = (dm[j] + dhc[H + j]) * keep;
                for (int j = 0; j < H; j++) {
                    float e = er[t * H + j];
                    DA1[t * H + j] = (df[j] + dh2[j] + dhc[j]) * hm[j] * (1.0f - e * e);
                }
            }
            /* size of the whole gradient, without building it */
            const int TT = T * T;
            memset(G, 0, (size_t)13 * TT * 4);
            for (int s = 0; s < in.n; s++) {
                gram(xm + in.a[s], D, T, in.b[s] - in.a[s], G);
                gram(err + in.a[s], D, T, in.b[s] - in.a[s], G + TT);
            }
            gram(DA1, H, T, H, G + 2 * TT); gram(DAZ, M, T, M, G + 3 * TT); gram(DAR, M, T, M, G + 4 * TT);
            gram(DAC, M, T, M, G + 5 * TT); gram(DMU, A, T, A, G + 6 * TT); gram(DV, 1, T, 1, G + 7 * TT);
            gram(h, F, T, F, G + 8 * TT); gram(h2, F, T, F, G + 9 * TT); gram(g, FA, T, F, G + 10 * TT);
            memcpy(G + 11 * TT, G + 10 * TT, (size_t)TT * 4);
            gram(g + F, FA, T, A, G + 11 * TT);
            double n2 = grad_norm2(G + 2 * TT, G, T) + grad_norm2(G + 3 * TT, G + 8 * TT, T)
                      + grad_norm2(G + 4 * TT, G + 8 * TT, T) + grad_norm2(G + 5 * TT, G + 9 * TT, T)
                      + grad_norm2(G + 7 * TT, G + 10 * TT, T) + grad_norm2(G + 6 * TT, G + 10 * TT, T)
                      + grad_norm2(G + TT, G + 11 * TT, T);
            for (int k = 0; k < A; k++) n2 += (double)dls[k] * dls[k];
            int64_t at = ++B->adam_t[i];
            Adam a = {1.0f, (float)(lr[q] / (1.0 - pow(0.9, (double)at))), (float)(1.0 / (1.0 - pow(0.999, (double)at)))};
            double norm;
            if (!__builtin_isfinite(n2)) {
                const float *const ds[7] = {DA1, DAZ, DAR, DAC, DV, DMU, err};
                const float *const xs[7] = {xm, h, h, h2, g, g, g};
                const int64_t dst[7] = {H, M, M, M, 1, A, D}, xst[7] = {D, F, F, F, FA, FA, FA};
                norm = broken_update(B, w, &o, T, ds, dst, xs, xst, dls, hy->grad_clip, a, hy->seeing_rate);
            } else {
                norm = sqrt(n2 > 0 ? n2 : 0);
                a.scale = (float)fmin(1.0, hy->grad_clip / (norm + 1e-8));
                Adam slow = a;      /* seeing and remembering change slower than acting, see brain.py */
                slow.c1 *= hy->seeing_rate;
                layer_update(w, o.W1, D, o.b1, hu, DA1, H, xm, D, T, &in, slow);
                layer_update(w, o.Wz, F, o.bz, mc, DAZ, M, h, F, T, &all_f, slow);
                layer_update(w, o.Wr, F, o.br, M, DAR, M, h, F, T, &all_f, slow);
                layer_update(w, o.Wc, F, o.bc, mc, DAC, M, h2, F, T, &all_f, slow);
                layer_update(w, o.Wp, F, o.bp, A, DMU, A, g, FA, T, &all_f, a);
                layer_update(w, o.wv, F, o.bv, 1, DV, 1, g, FA, T, &all_f, a);
                for (int s = 0; s < in.n; s++)
                    layer_update(w, o.Wf + (int64_t)in.a[s] * FA, FA, o.bf + in.a[s], in.b[s] - in.a[s],
                                 err + in.a[s], D, g, FA, T, &all_g, a);
                adam_span(w.p + o.logstd, w.m + o.logstd, w.v + o.logstd, dls, A, a);
            }
            stats[q * 4 + 3] = (float)norm;
        }
        free(w_);
        flush_tiny_restore(csr);
    }
    return 0;
}

/* ------------------------------------------------------------------ sleep tidy-up */
int64_t fb_tidy(const Brain *B, int64_t n, const int64_t *who, float decay, int threads) {
    const Off o = offsets(B);
    int64_t bad = 0;
#pragma omp parallel for num_threads(threads) schedule(static) reduction(+ : bad)
    for (int64_t q = 0; q < n; q++) {
        float *p = B->params + who[q] * B->P;
        const float *birth = B->birth + who[q] * B->P;
        for (int64_t s = 0; s < B->P; s += 1024) {
            int64_t e = s + 1024 < B->P ? s + 1024 : B->P;
            int32_t broken = 0;
            for (int64_t i = s; i < e; i++) broken += !(__builtin_fabsf(p[i]) <= 50.0f);   /* also true for NaN */
            if (broken) {
                bad += broken;
                for (int64_t i = s; i < e; i++) if (!(__builtin_fabsf(p[i]) <= 50.0f)) p[i] = birth[i];
            }
            int64_t stop = e < o.R ? e : o.R;      /* instincts don't fade */
            for (int64_t i = s; i < stop; i++) p[i] -= decay * p[i];
        }
    }
    return bad;
}

/* ------------------------------------------------------------------ the eye nerve */
/* As EyeNerve in eyenerve.py. home [dots, 2], place [dots, 2, 2]; x rows are x_st apart. */
void fb_squeeze(int64_t n, const int64_t *who, int64_t dots, int64_t patches, const int32_t *home, const float *place,
                const float *turn, const float *x, int64_t x_st, const float *share, float *out, int64_t out_st,
                float distance_counts, float grey, float louder, float quiet, float clear, int threads) {
#pragma omp parallel for num_threads(threads) schedule(static)
    for (int64_t q = 0; q < n; q++) {
        const float *d = x + who[q] * x_st;
        float *o = out + who[q] * out_st, best[patches];
        int count[patches];
        memset(o, 0, (size_t)patches * 40);
        for (int p = 0; p < patches; p++) { count[p] = 0; best[p] = -1.0f; }
        for (int i = 0; i < dots; i++) {
            float *a = o + 10 * home[2 * i + (turn[i] < share[who[q]])];
            for (int k = 0; k < 4; k++) a[k] += d[4 * i + k];
            count[(a - o) / 10]++;
        }
        for (int p = 0; p < patches; p++) {
            if (count[p]) for (int k = 0; k < 4; k++) o[p * 10 + k] /= count[p];
        }
        for (int i = 0; i < dots; i++) {
            const float *e = d + 4 * i;
            if (!(e[0] < 1.0f)) continue;
            const int lent = turn[i] < share[who[q]], p = home[2 * i + lent];
            float *a = o + 10 * p, odd = distance_counts * (e[0] - a[0]) * (e[0] - a[0]);
            for (int k = 1; k < 4; k++) odd += (e[k] - a[k]) * (e[k] - a[k]);
            if (odd > best[p]) {
                best[p] = odd;
                a[4] = place[4 * i + 2 * lent]; a[5] = place[4 * i + 2 * lent + 1];
                memcpy(a + 6, e, 16);
            }
        }
        for (int p = 0; p < patches; p++) {
            float *a = o + 10 * p;
            if (best[p] < 0) { memset(a, 0, 40); continue; }      /* nothing within sight here */
            float c = (sqrtf(best[p]) - quiet) / (clear - quiet);
            c = c < 0 ? 0.0f : c > 1 ? 1.0f : c;
            a[4] *= c; a[5] *= c;
            for (int k = 0; k < 4; k++) a[6 + k] = c * louder * (a[6 + k] - a[k]);
            a[0] = 1.0f - a[0];
            for (int k = 1; k < 4; k++) a[k] -= grey;
        }
    }
}
