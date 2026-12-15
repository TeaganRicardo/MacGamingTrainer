/*
 * Hot-reload spike helper (Linux x86_64 stand-in for the Dead Cells Direct dylib).
 *
 * Built against the headers of upstream HashLink 1.10
 * (HaxeFoundation/hashlink bcbaaddc7433341b1e4813e2c6b8d913db2a02b1), the
 * release inside the range whose launcher exports match the game.
 * LD_PRELOADed into an `hl` that was started normally (no --hot-reload).
 * It interposes gettimeofday(), which the HL program reaches through the
 * native hl_sys_time() once per loop iteration: a non-blocking native call on
 * the HL main thread, like sdl.hdll's win_swap_window -> SDL_GL_SwapWindow.
 *
 * SPIKE_MODE
 *   stock-raw  call the launcher's hl_module_patch(m1, c2) as is
 *   stock      first rebuild the state hl_module_init(m, hot_reload=false)
 *              dropped (jit_ctx, function signs/hashes), then call it
 *   own        recommended: compile only the listed functions against the
 *              running module (shared globals, aliased types, unchanged
 *              callees resolved to the running code) and redirect the old
 *              entries with hl_jit_patch_method; reversible
 * SPIKE_OVERLAY   patched bytecode file (a temporary file, never game files)
 * SPIKE_ORIGINAL  stock bytecode (read only; "stock" mode hashes)
 * SPIKE_FINDEXES  comma-separated findex list to replace ("own" mode)
 * SPIKE_PATCH_AT / SPIKE_REVERT_AT   frame numbers (revert: "own" only)
 *
 * Everything the launcher has is resolved at run time: exported symbols with
 * dlsym, locals (cur_modules, call_jit_c2hl, ...) from the executable's
 * symbol table. On macOS the same is done with dlsym and the Mach-O
 * LC_SYMTAB of the main image plus _dyld_get_image_vmaddr_slide(0).
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <elf.h>
#include <fcntl.h>
#include <link.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/time.h>
#include <time.h>
#include <unistd.h>

#include <hl.h>
#include <hlmodule.h>

#define LOG(...) (fprintf(stderr, "[spike] " __VA_ARGS__), fflush(stderr))

/* ---- launcher API, resolved at run time ------------------------------- */
typedef hl_code *(*code_read_t)(const unsigned char *, int, char **);
typedef hl_module *(*module_alloc_t)(hl_code *);
typedef h_bool (*module_patch_t)(hl_module *, hl_code *);
typedef jit_ctx *(*jit_alloc_t)(void);
typedef void (*jit_init_t)(jit_ctx *, hl_module *);
typedef int (*jit_function_t)(jit_ctx *, hl_module *, hl_function *);
typedef void *(*jit_code_t)(jit_ctx *, hl_module *, int *, hl_debug_infos **, hl_module *);
typedef void (*jit_patch_t)(void *, void **);
typedef int (*hash_fun_sign_t)(hl_function *);
typedef int (*hash_native_t)(hl_native *);
typedef int (*hash_fun_t)(hl_code *, hl_function *, int *, int *);
typedef int (*type_size_t)(hl_type *);
typedef void (*ptr_fn_t)(void *);

static struct {
	code_read_t code_read;
	module_alloc_t module_alloc;
	module_patch_t module_patch;
	jit_alloc_t jit_alloc;
	jit_init_t jit_init;
	jit_function_t jit_function;
	jit_code_t jit_code;
	jit_patch_t jit_patch_method;
	hash_fun_sign_t hash_fun_sign;
	hash_native_t hash_native;
	hash_fun_t hash_fun;
	type_size_t type_size;
	ptr_fn_t add_root;
	ptr_fn_t flush_proto;
	hl_module ***cur_modules; /* local */
	int *modules_count;       /* local */
	void **call_jit_c2hl;     /* local */
	void **call_jit_hl2c;     /* local */
} api;

/* Local (non-exported) symbol of the main executable, via its .symtab. */
static uintptr_t exe_bias;
static int phdr_cb(struct dl_phdr_info *info, size_t size, void *data) {
	(void)size; (void)data;
	exe_bias = info->dlpi_addr; /* first entry is the main program */
	return 1;
}
static void *local_symbol(const char *name) {
	int fd = open("/proc/self/exe", O_RDONLY);
	struct stat st;
	void *result = NULL;
	if (fd < 0 || fstat(fd, &st) != 0) return NULL;
	unsigned char *img = mmap(NULL, st.st_size, PROT_READ, MAP_PRIVATE, fd, 0);
	close(fd);
	if (img == MAP_FAILED) return NULL;
	Elf64_Ehdr *eh = (Elf64_Ehdr *)img;
	Elf64_Shdr *sh = (Elf64_Shdr *)(img + eh->e_shoff);
	for (int i = 0; i < eh->e_shnum && !result; i++) {
		if (sh[i].sh_type != SHT_SYMTAB) continue;
		Elf64_Sym *syms = (Elf64_Sym *)(img + sh[i].sh_offset);
		const char *strs = (const char *)(img + sh[sh[i].sh_link].sh_offset);
		for (size_t j = 0; j < sh[i].sh_size / sizeof(Elf64_Sym); j++)
			if (syms[j].st_value && strcmp(strs + syms[j].st_name, name) == 0) {
				dl_iterate_phdr(phdr_cb, NULL);
				result = (void *)(exe_bias + syms[j].st_value);
				break;
			}
	}
	munmap(img, st.st_size);
	return result;
}

static int resolve_api(void) {
#define EXP(field, sym) if (!(api.field = dlsym(RTLD_DEFAULT, sym))) { LOG("missing export %s\n", sym); return 0; }
#define LOC(field, sym) if (!(api.field = local_symbol(sym))) { LOG("missing local %s\n", sym); return 0; }
	EXP(code_read, "hl_code_read") EXP(module_alloc, "hl_module_alloc") EXP(module_patch, "hl_module_patch")
	EXP(jit_alloc, "hl_jit_alloc") EXP(jit_init, "hl_jit_init") EXP(jit_function, "hl_jit_function")
	EXP(jit_code, "hl_jit_code") EXP(jit_patch_method, "hl_jit_patch_method")
	EXP(hash_fun_sign, "hl_code_hash_fun_sign") EXP(hash_native, "hl_code_hash_native")
	EXP(hash_fun, "hl_code_hash_fun") EXP(type_size, "hl_type_size")
	EXP(add_root, "hl_add_root") EXP(flush_proto, "hl_flush_proto")
	LOC(cur_modules, "cur_modules") LOC(modules_count, "modules_count")
	LOC(call_jit_c2hl, "call_jit_c2hl") LOC(call_jit_hl2c, "call_jit_hl2c")
	return 1;
#undef EXP
#undef LOC
}

static hl_code *read_code(const char *path) {
	FILE *f = path ? fopen(path, "rb") : NULL;
	if (!f) { LOG("cannot open %s\n", path ? path : "(unset)"); return NULL; }
	fseek(f, 0, SEEK_END);
	long size = ftell(f);
	fseek(f, 0, SEEK_SET);
	unsigned char *data = malloc(size);
	if (fread(data, 1, size, f) != (size_t)size) { fclose(f); free(data); return NULL; }
	fclose(f);
	char *err = NULL;
	hl_code *c = api.code_read(data, (int)size, &err);
	free(data); /* hl_code_read copies what it keeps */
	if (!c) LOG("hl_code_read failed: %s\n", err ? err : "?");
	return c;
}

/* hl_jit_code converts the context's static helpers (null-access, assert
 * trampolines) to absolute addresses only on the first JIT of the process
 * (when call_jit_c2hl is NULL). A fresh context therefore needs that branch
 * again; the previous c2hl/hl2c pointers are put back afterwards. */
static void *jit_code_fresh_ctx(jit_ctx *ctx, hl_module *m2, hl_module *m1) {
	void *old_c2hl = *api.call_jit_c2hl, *old_hl2c = *api.call_jit_hl2c;
	*api.call_jit_c2hl = NULL;
	void *code = api.jit_code(ctx, m2, &m2->codesize, &m2->jit_debug, m1);
	*api.call_jit_c2hl = old_c2hl;
	*api.call_jit_hl2c = old_hl2c;
	return code;
}

/* ---- stock: rebuild what hl_module_init(hot_reload=false) dropped ----- */
static int stock_prepare(hl_module *m1) {
	hl_code *orig = read_code(getenv("SPIKE_ORIGINAL"));
	if (!orig) return 0;
	hl_code *c1 = m1->code; /* ops/regs were freed by hl_code_free (falloc) */
	int n = c1->nfunctions, nn = c1->nnatives;
	m1->functions_signs = malloc(sizeof(int) * (n + nn));
	m1->functions_hashes = malloc(sizeof(int) * n);
	/* signs need f->obj/field set by hl_module_init_indexes: use m1's own
	 * function records (type/obj/name survive); bodies come from the file */
	for (int i = 0; i < n; i++) m1->functions_signs[i] = api.hash_fun_sign(c1->functions + i);
	for (int i = 0; i < nn; i++) m1->functions_signs[i + n] = api.hash_native(c1->natives + i);
	for (int i = 0; i < n; i++)
		m1->functions_hashes[i] = api.hash_fun(orig, orig->functions + i, m1->functions_indexes, m1->functions_signs);
	jit_ctx *ctx = api.jit_alloc();
	api.jit_init(ctx, m1);
	m1->jit_ctx = ctx;
	return 1;
}

/* ---- own: compile listed functions against the running module -------- */
#define MAX_PATCH 64
static struct {
	int count;
	int findex[MAX_PATCH];
	void *old_entry[MAX_PATCH];
	unsigned char saved[MAX_PATCH][16];
} applied;

static int same_type_index(hl_code *a, hl_type *ta, hl_code *b, hl_type *tb) {
	return (ta - a->types) == (tb - b->types);
}

static int own_patch(hl_module *m1, hl_code *c2, const int *findexes, int nf) {
	hl_code *c1 = m1->code;
	/* 1. the overlay must keep the stock tables and only append */
	if (c2->nfunctions != c1->nfunctions || c2->nnatives != c1->nnatives || c2->ntypes != c1->ntypes ||
	    c2->nglobals < c1->nglobals) { LOG("overlay tables differ in shape\n"); return 0; }
	for (int i = 0; i < c1->nglobals; i++)
		if (!same_type_index(c1, c1->globals[i], c2, c2->globals[i])) { LOG("global %d retyped\n", i); return 0; }
	for (int i = 0; i < c1->nfunctions; i++)
		if (c1->functions[i].findex != c2->functions[i].findex) { LOG("function order differs\n"); return 0; }

	hl_module *m2 = api.module_alloc(c2);
	if (!m2) return 0;

	/* 2. share globals: stock globals live in m1's block, new ones in a
	 *    block the helper owns; offsets must fit globals_indexes' int. */
	int extra = 0, *gidx = malloc(sizeof(int) * c2->nglobals);
	memcpy(gidx, m1->globals_indexes, sizeof(int) * c1->nglobals);
	for (int i = c1->nglobals; i < c2->nglobals; i++) {
		hl_type *t = c2->globals[i]; /* hl_pad_size, without linking libhl */
		extra += t->kind == HVOID ? 0 : ((-extra) & (api.type_size(t) - 1));
		gidx[i] = extra;
		extra += api.type_size(c2->globals[i]);
	}
	unsigned char *block = calloc(1, extra ? extra : 1);
	intptr_t delta = block - m1->globals_data;
	if (delta + extra > INT32_MAX || delta < INT32_MIN) { LOG("new globals too far from module globals\n"); return 0; }
	for (int i = c1->nglobals; i < c2->nglobals; i++) {
		gidx[i] += (int)delta;
		if (hl_is_ptr(c2->globals[i])) api.add_root(m1->globals_data + gidx[i]);
	}
	free(m2->globals_data);
	free(m2->globals_indexes);
	m2->globals_data = m1->globals_data;
	m2->globals_indexes = gidx;

	/* 3. alias types: same index -> same runtime type (layout, vtables,
	 *    class global, Std.is identity through ->obj). A changed type would
	 *    need its own init (hl_init_enum / hl_init_virtual) instead. */
	for (int i = 0; i < c1->ntypes; i++) c2->types[i] = c1->types[i];

	/* 4. indexes, natives (already loaded), unchanged functions -> m1 */
	m2->functions_hashes = malloc(sizeof(int) * c2->nfunctions);
	for (int i = 0; i < c2->nfunctions; i++) {
		hl_function *f = c2->functions + i;
		m2->functions_indexes[f->findex] = i;
		m2->ctx.functions_types[f->findex] = f->type;
		m2->functions_hashes[i] = m1->functions_indexes[f->findex]; /* "previous" index */
	}
	for (int i = 0; i < c2->nnatives; i++) {
		hl_native *n = c2->natives + i;
		m2->functions_indexes[n->findex] = i + c2->nfunctions;
		m2->ctx.functions_types[n->findex] = n->t;
		m2->functions_ptrs[n->findex] = m1->functions_ptrs[n->findex];
	}

	/* 5. JIT only the listed functions; nothing visible changes yet */
	jit_ctx *ctx = api.jit_alloc();
	api.jit_init(ctx, m2);
	for (int k = 0; k < nf; k++) {
		int i = m2->functions_indexes[findexes[k]];
		if (i < 0 || i >= c2->nfunctions) { LOG("findex %d is not a function\n", findexes[k]); return 0; }
		hl_function *f = c2->functions + i;
		if (!same_type_index(c1, c1->functions[i].type, c2, f->type)) { LOG("findex %d changed signature\n", f->findex); return 0; }
		int pos = api.jit_function(ctx, m2, f);
		if (pos < 0) return 0;
		m2->functions_ptrs[f->findex] = (void *)(intptr_t)pos;
	}
	void *code = jit_code_fresh_ctx(ctx, m2, m1);
	if (!code) { LOG("hl_jit_code failed\n"); return 0; }

	/* 6. commit: slot first, then the 12-byte `mov rax,&slot; jmp [rax]`
	 *    over the old entry so direct calls, vtables and closures follow. */
	for (int k = 0; k < nf && applied.count < MAX_PATCH; k++) {
		int fi = findexes[k];
		void *old = m1->functions_ptrs[fi];
		applied.findex[applied.count] = fi;
		applied.old_entry[applied.count] = old;
		memcpy(applied.saved[applied.count], old, 12);
		applied.count++;
		m1->functions_ptrs[fi] = (unsigned char *)code + (intptr_t)m2->functions_ptrs[fi];
		api.jit_patch_method(old, m1->functions_ptrs + fi);
		LOG("findex %d: %p -> %p\n", fi, old, m1->functions_ptrs[fi]);
	}
	for (int i = 0; i < c1->ntypes; i++)
		if (c1->types[i].kind == HOBJ || c1->types[i].kind == HSTRUCT) api.flush_proto(c1->types + i);
	return 1;
}

static void own_revert(hl_module *m1) {
	for (int k = applied.count - 1; k >= 0; k--) {
		memcpy(applied.old_entry[k], applied.saved[k], 12);
		m1->functions_ptrs[applied.findex[k]] = applied.old_entry[k];
	}
	for (int i = 0; i < m1->code->ntypes; i++)
		if (m1->code->types[i].kind == HOBJ || m1->code->types[i].kind == HSTRUCT) api.flush_proto(m1->code->types + i);
	LOG("reverted %d function(s); new code and globals stay allocated\n", applied.count);
	applied.count = 0;
}

/* ---- per-frame hook ------------------------------------------------------ */
static int frame;

static void on_frame(void) {
	const char *mode = getenv("SPIKE_MODE");
	int patch_at = getenv("SPIKE_PATCH_AT") ? atoi(getenv("SPIKE_PATCH_AT")) : 4;
	int revert_at = getenv("SPIKE_REVERT_AT") ? atoi(getenv("SPIKE_REVERT_AT")) : -1;
	frame++;
	if (!mode || (frame != patch_at && frame != revert_at)) return;
	if (!resolve_api()) return;
	hl_module *m1 = (*api.cur_modules)[0];
	LOG("frame %d mode %s: modules %d, jit_ctx %p, signs %p\n", frame, mode, *api.modules_count,
	    (void *)m1->jit_ctx, (void *)m1->functions_signs);
	if (frame == revert_at) { own_revert(m1); return; }
	hl_code *c2 = read_code(getenv("SPIKE_OVERLAY"));
	if (!c2) return;
	if (strcmp(mode, "stock-raw") == 0) {
		LOG("hl_module_patch -> %d\n", api.module_patch(m1, c2));
	} else if (strcmp(mode, "stock") == 0) {
		if (!stock_prepare(m1)) return;
		void *old_c2hl = *api.call_jit_c2hl, *old_hl2c = *api.call_jit_hl2c;
		*api.call_jit_c2hl = NULL; /* see jit_code_fresh_ctx */
		h_bool ok = api.module_patch(m1, c2);
		*api.call_jit_c2hl = old_c2hl;
		*api.call_jit_hl2c = old_hl2c;
		LOG("hl_module_patch -> %d\n", ok);
	} else if (strcmp(mode, "own") == 0) {
		int list[MAX_PATCH], n = 0;
		char *spec = strdup(getenv("SPIKE_FINDEXES") ? getenv("SPIKE_FINDEXES") : "");
		for (char *t = strtok(spec, ","); t && n < MAX_PATCH; t = strtok(NULL, ",")) list[n++] = atoi(t);
		free(spec);
		struct timespec t0, t1;
		clock_gettime(CLOCK_MONOTONIC, &t0);
		int ok = own_patch(m1, c2, list, n);
		clock_gettime(CLOCK_MONOTONIC, &t1);
		LOG("own patch -> %d in %ld us (excluding file read)\n", ok,
		    (long)((t1.tv_sec - t0.tv_sec) * 1000000 + (t1.tv_nsec - t0.tv_nsec) / 1000));
	}
	/* c2 is never freed: types, strings and ops stay referenced. */
}

int gettimeofday(struct timeval *restrict tv, void *restrict tz) {
	static int (*real)(struct timeval *, void *);
	if (!real) real = (int (*)(struct timeval *, void *))dlsym(RTLD_NEXT, "gettimeofday");
	static int busy;
	int r = real(tv, tz);
	if (!busy && syscall(SYS_gettid) == getpid()) { /* main thread only */
		busy = 1;
		on_frame();
		busy = 0;
	}
	return r;
}
