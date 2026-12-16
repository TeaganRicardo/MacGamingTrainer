/* Offline HashLink 1.10 (bcbaadd) bytecode & JIT compiler smoke validator.
 *
 * Links directly against upstream HashLink 1.10 (code.c, module.c, jit.c,
 * libhl) to prove that a slim Direct overlay:
 *   1. Parses cleanly via hl_code_read with zero errors;
 *   2. Preserves exact table parity (ntypes, nnatives, nfunctions, function
 *      order/findex/signatures, and stock global types) when a stock bytecode
 *      reference is supplied;
 *   3. Compiles EVERY patched function via hl_jit_function and links final
 *      x86_64 machine code via hl_jit_code (with stubbed natives & unchanged
 *      callees) with zero hl_fatal.
 *
 * Usage:
 *   hl110_jit_smoke <overlay.hl> <findex1,findex2,...> [stock_hlboot.dat]
 */
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include <hl.h>
#include <hlmodule.h>

static double monotonic_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec * 1000.0 + (double)ts.tv_nsec / 1000000.0;
}

static unsigned char *read_file_all(const char *path, int *out_size) {
    FILE *fp = fopen(path, "rb");
    if (!fp) {
        fprintf(stderr, "hl110_jit_smoke: cannot open %s: %s\n", path, strerror(errno));
        return NULL;
    }
    if (fseek(fp, 0, SEEK_END) != 0) {
        fclose(fp);
        return NULL;
    }
    long len = ftell(fp);
    if (len <= 0 || len > 512L * 1024L * 1024L) {
        fprintf(stderr, "hl110_jit_smoke: invalid file size %ld for %s\n", len, path);
        fclose(fp);
        return NULL;
    }
    rewind(fp);
    unsigned char *buf = (unsigned char *)malloc((size_t)len);
    if (!buf) {
        fclose(fp);
        return NULL;
    }
    if (fread(buf, 1, (size_t)len, fp) != (size_t)len) {
        fprintf(stderr, "hl110_jit_smoke: short read for %s\n", path);
        free(buf);
        fclose(fp);
        return NULL;
    }
    fclose(fp);
    *out_size = (int)len;
    return buf;
}

static void stub_native(void) {
    /* Never executed; satisfies native function pointer slots during JIT. */
}

static int parse_findexes(const char *spec, int **out_list, int *out_count) {
    int cap = 64;
    int count = 0;
    int *list = (int *)malloc((size_t)cap * sizeof(int));
    if (!list) return 0;
    char *copy = strdup(spec);
    if (!copy) {
        free(list);
        return 0;
    }
    char *save = NULL;
    for (char *tok = strtok_r(copy, ",", &save); tok != NULL; tok = strtok_r(NULL, ",", &save)) {
        if (*tok == '\0') continue;
        char *end = NULL;
        long val = strtol(tok, &end, 10);
        if (!end || *end != '\0' || val < 0 || val > INT32_MAX) {
            fprintf(stderr, "hl110_jit_smoke: invalid findex token '%s'\n", tok);
            free(copy);
            free(list);
            return 0;
        }
        if (count == cap) {
            cap *= 2;
            int *grown = (int *)realloc(list, (size_t)cap * sizeof(int));
            if (!grown) {
                free(copy);
                free(list);
                return 0;
            }
            list = grown;
        }
        list[count++] = (int)val;
    }
    free(copy);
    if (count == 0) {
        fprintf(stderr, "hl110_jit_smoke: empty findex list\n");
        free(list);
        return 0;
    }
    *out_list = list;
    *out_count = count;
    return 1;
}

static int verify_against_stock(const hl_code *c1, const hl_code *c2) {
    if (c2->version != c1->version ||
        c2->ntypes != c1->ntypes ||
        c2->nnatives != c1->nnatives ||
        c2->nfunctions != c1->nfunctions ||
        c2->nfloats != c1->nfloats ||
        c2->nconstants != c1->nconstants ||
        c2->entrypoint != c1->entrypoint) {
        fprintf(stderr, "hl110_jit_smoke: header count mismatch vs stock\n");
        return 0;
    }
    if (c2->nglobals < c1->nglobals || c2->nints < c1->nints || c2->nstrings < c1->nstrings) {
        fprintf(stderr, "hl110_jit_smoke: overlay shrank ints/strings/globals vs stock\n");
        return 0;
    }
    for (int i = 0; i < c1->ntypes; i++) {
        const hl_type *t1 = c1->types + i;
        const hl_type *t2 = c2->types + i;
        if (t1->kind != t2->kind) {
            fprintf(stderr, "hl110_jit_smoke: type %d kind changed (%d -> %d)\n", i, t1->kind, t2->kind);
            return 0;
        }
        if (t1->kind == HFUN || t1->kind == HMETHOD) {
            if (t1->fun->nargs != t2->fun->nargs ||
                (t1->fun->ret - c1->types) != (t2->fun->ret - c2->types)) {
                fprintf(stderr, "hl110_jit_smoke: function type %d signature changed\n", i);
                return 0;
            }
            for (int a = 0; a < t1->fun->nargs; a++) {
                if ((t1->fun->args[a] - c1->types) != (t2->fun->args[a] - c2->types)) {
                    fprintf(stderr, "hl110_jit_smoke: function type %d arg %d changed\n", i, a);
                    return 0;
                }
            }
        } else if (t1->kind == HENUM) {
            if (t1->tenum->nconstructs != t2->tenum->nconstructs) {
                fprintf(stderr, "hl110_jit_smoke: enum type %d construct count changed\n", i);
                return 0;
            }
            for (int k = 0; k < t1->tenum->nconstructs; k++) {
                const hl_enum_construct *k1 = t1->tenum->constructs + k;
                const hl_enum_construct *k2 = t2->tenum->constructs + k;
                if (k1->nparams != k2->nparams) {
                    fprintf(stderr, "hl110_jit_smoke: enum type %d construct %d nparams changed (%d -> %d)\n",
                            i, k, k1->nparams, k2->nparams);
                    return 0;
                }
                for (int p = 0; p < k1->nparams; p++) {
                    if ((k1->params[p] - c1->types) != (k2->params[p] - c2->types)) {
                        fprintf(stderr, "hl110_jit_smoke: enum type %d construct %d param %d changed\n", i, k, p);
                        return 0;
                    }
                }
            }
        } else if (t1->kind == HOBJ || t1->kind == HSTRUCT) {
            if (t1->obj->nfields != t2->obj->nfields ||
                t1->obj->nproto != t2->obj->nproto ||
                t1->obj->nbindings != t2->obj->nbindings) {
                fprintf(stderr, "hl110_jit_smoke: object type %d layout changed\n", i);
                return 0;
            }
        }
    }
    for (int i = 0; i < c1->nglobals; i++) {
        if ((c1->globals[i] - c1->types) != (c2->globals[i] - c2->types)) {
            fprintf(stderr, "hl110_jit_smoke: stock global %d type changed\n", i);
            return 0;
        }
    }
    for (int i = 0; i < c1->nfunctions; i++) {
        const hl_function *f1 = c1->functions + i;
        const hl_function *f2 = c2->functions + i;
        if (f1->findex != f2->findex ||
            (f1->type - c1->types) != (f2->type - c2->types)) {
            fprintf(stderr, "hl110_jit_smoke: function slot %d findex or signature changed\n", i);
            return 0;
        }
    }
    return 1;
}

int main(int argc, char **argv) {
    if (argc < 3 || argc > 4) {
        fprintf(stderr, "usage: %s <overlay.hl> <findex1,findex2,...> [stock_hlboot.dat]\n", argv[0]);
        return 64;
    }
    int *findexes = NULL;
    int nfindexes = 0;
    if (!parse_findexes(argv[2], &findexes, &nfindexes)) return 2;

    int overlay_size = 0;
    unsigned char *overlay_buf = read_file_all(argv[1], &overlay_size);
    if (!overlay_buf) {
        free(findexes);
        return 2;
    }

    int stack_top = 0;
    hl_global_init();
    hl_register_thread(&stack_top);

    char *err = NULL;
    double t_read0 = monotonic_ms();
    hl_code *c2 = hl_code_read(overlay_buf, overlay_size, &err);
    double read_ms = monotonic_ms() - t_read0;
    if (!c2 || err) {
        fprintf(stderr, "hl110_jit_smoke: hl_code_read(overlay) failed: %s\n", err ? err : "unknown error");
        return 1;
    }

    hl_code *c1 = NULL;
    unsigned char *stock_buf = NULL;
    if (argc == 4) {
        int stock_size = 0;
        stock_buf = read_file_all(argv[3], &stock_size);
        if (!stock_buf) return 2;
        c1 = hl_code_read(stock_buf, stock_size, &err);
        if (!c1 || err) {
            fprintf(stderr, "hl110_jit_smoke: hl_code_read(stock) failed: %s\n", err ? err : "unknown error");
            return 1;
        }
        if (!verify_against_stock(c1, c2)) return 1;
        /* Verify the 8 Direct Route C bridge globals at stock_nglobals + 0..7. */
        static const hl_type_kind expected_bridge[8] = {
            HI32, HBYTES, HI32, HI32, HI32, HI32, HOBJ, HI32
        };
        if (c2->nglobals < c1->nglobals + 8) {
            fprintf(stderr, "hl110_jit_smoke: missing 8 Direct bridge globals\n");
            return 1;
        }
        for (int b = 0; b < 8; b++) {
            hl_type_kind kind = c2->globals[c1->nglobals + b]->kind;
            if (kind != expected_bridge[b]) {
                fprintf(stderr, "hl110_jit_smoke: bridge global +%d kind mismatch (%d != %d)\n",
                        b, (int)kind, (int)expected_bridge[b]);
                return 1;
            }
        }
    }

    hl_module *m2 = hl_module_alloc(c2);
    if (!m2) {
        fprintf(stderr, "hl110_jit_smoke: hl_module_alloc failed\n");
        return 1;
    }

    /* Populate function/native index tables and stub every native & unchanged
     * callee, mirroring the live hot-patch setup in #1722. */
    int total_slots = c2->nfunctions + c2->nnatives;
    m2->functions_hashes = (int *)calloc((size_t)c2->nfunctions, sizeof(int));
    void **stub_m1_ptrs = (void **)calloc((size_t)total_slots, sizeof(void *));
    if (!m2->functions_hashes || !stub_m1_ptrs) {
        fprintf(stderr, "hl110_jit_smoke: out of memory\n");
        return 1;
    }

    /* Place a tiny stand-in executable page for unchanged callees so
     * hl_jit_code's cross-module rebase check succeeds under x86_64. */
    unsigned char *stub_exec = (unsigned char *)hl_alloc_executable_memory(4096);
    if (!stub_exec) {
        fprintf(stderr, "hl110_jit_smoke: hl_alloc_executable_memory failed\n");
        return 1;
    }
    stub_exec[0] = 0xC3; /* ret */

    for (int i = 0; i < c2->nfunctions; i++) {
        hl_function *f = c2->functions + i;
        m2->functions_indexes[f->findex] = i;
        m2->ctx.functions_types[f->findex] = f->type;
        m2->functions_hashes[i] = i;
        stub_m1_ptrs[f->findex] = (void *)stub_exec;
    }
    for (int i = 0; i < c2->nnatives; i++) {
        hl_native *n = c2->natives + i;
        m2->functions_indexes[n->findex] = i + c2->nfunctions;
        m2->ctx.functions_types[n->findex] = n->t;
        m2->functions_ptrs[n->findex] = (void *)&stub_native;
        stub_m1_ptrs[n->findex] = (void *)&stub_native;
    }

    hl_module m1_stub;
    memset(&m1_stub, 0, sizeof(m1_stub));
    m1_stub.code = c2;
    m1_stub.functions_ptrs = stub_m1_ptrs;

    /* Initialize runtime object layouts for object/struct types (matches
     * live m1 where hl_module_init has already bound m and runtime objects). */
    for (int i = 0; i < c2->ntypes; i++) {
        hl_type *t = c2->types + i;
        if (t->kind == HOBJ || t->kind == HSTRUCT) {
            t->obj->m = &m2->ctx;
            if (t->obj->global_value) {
                t->obj->global_value = (void **)(m2->globals_data + m2->globals_indexes[(int)(intptr_t)t->obj->global_value - 1]);
            }
        } else if (t->kind == HENUM && t->tenum->global_value) {
            t->tenum->global_value = (void **)(m2->globals_data + m2->globals_indexes[(int)(intptr_t)t->tenum->global_value - 1]);
        }
    }

    double t_jit0 = monotonic_ms();
    jit_ctx *ctx = hl_jit_alloc();
    if (!ctx) {
        fprintf(stderr, "hl110_jit_smoke: hl_jit_alloc failed\n");
        return 1;
    }
    hl_jit_init(ctx, m2);

    for (int k = 0; k < nfindexes; k++) {
        int fi = findexes[k];
        if (fi < 0 || fi >= total_slots) {
            fprintf(stderr, "hl110_jit_smoke: findex %d out of range [0, %d)\n", fi, total_slots);
            return 1;
        }
        int idx = m2->functions_indexes[fi];
        if (idx < 0 || idx >= c2->nfunctions) {
            fprintf(stderr, "hl110_jit_smoke: findex %d is not a function\n", fi);
            return 1;
        }
        hl_function *f = c2->functions + idx;
        if (f->nops <= 0) {
            fprintf(stderr, "hl110_jit_smoke: patched findex %d has empty body\n", fi);
            return 1;
        }
        int pos = hl_jit_function(ctx, m2, f);
        if (pos < 0) {
            fprintf(stderr, "hl110_jit_smoke: hl_jit_function failed for findex %d (rc=%d)\n", fi, pos);
            return 1;
        }
        m2->functions_ptrs[fi] = (void *)(intptr_t)pos;
    }

    int codesize = 0;
    hl_debug_infos *debug = NULL;
    void *jit_code = hl_jit_code(ctx, m2, &codesize, &debug, &m1_stub);
    double jit_ms = monotonic_ms() - t_jit0;
    if (!jit_code || codesize <= 0) {
        fprintf(stderr, "hl110_jit_smoke: hl_jit_code failed\n");
        return 1;
    }

    printf(
        "{\"ok\":true,\"compiledCount\":%d,\"codesize\":%d,"
        "\"readMs\":%.2f,\"jitMs\":%.2f,"
        "\"version\":%d,\"nints\":%d,\"nfloats\":%d,\"nstrings\":%d,"
        "\"ntypes\":%d,\"nglobals\":%d,\"nnatives\":%d,\"nfunctions\":%d,"
        "\"stockVerified\":%s}\n",
        nfindexes, codesize, read_ms, jit_ms,
        c2->version, c2->nints, c2->nfloats, c2->nstrings,
        c2->ntypes, c2->nglobals, c2->nnatives, c2->nfunctions,
        c1 ? "true" : "false"
    );
    return 0;
}
