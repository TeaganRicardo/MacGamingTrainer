/* Owned arm64 Hades II stand-in with an embedded minimal Lua 5.2 ABI stub for
 * end-to-end Direct Connect / session provider testing (#1500) without
 * requiring external liblua5.2 development headers. */
#include <fcntl.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define EXPORT __attribute__((visibility("default")))

typedef struct lua_State {
    int dummy;
} lua_State;

typedef int (*LuaCFunction)(lua_State *);

static lua_State g_lua_state_obj = { 1 };
EXPORT void *g_lua_interface = &g_lua_state_obj;

extern void app_update(float dt) __asm__("__ZN3sgg3App6UpdateEf");
extern uint64_t mgt_fixture_symbol(void);

static _Atomic int g_hook_count;
static int g_hook_reported;

void mgt_session_frame(float dt) {
    (void)dt;
    struct timespec ts;
    (void)clock_gettime(CLOCK_MONOTONIC, &ts);
    if (!g_hook_reported && *(const volatile uint32_t *)(uintptr_t)app_update != UINT32_C(0x6db82beb)) {
        g_hook_reported = 1;
        atomic_fetch_add_explicit(&g_hook_count, 1, memory_order_release);
        puts("hooked");
        fflush(stdout);
    }
}

__asm__(
    ".text\n"
    ".p2align 14\n"
    ".globl __ZN3sgg3App6UpdateEf\n"
    "__ZN3sgg3App6UpdateEf:\n"
    "stp d11, d10, [sp, #-128]!\n"
    "stp d9, d8, [sp, #16]\n"
    "stp x28, x27, [sp, #32]\n"
    "stp x26, x25, [sp, #48]\n"
    "stp x29, x30, [sp, #64]\n"
    "add x29, sp, #64\n"
    "bl _mgt_session_frame\n"
    "ldp x29, x30, [sp, #64]\n"
    "ldp x26, x25, [sp, #48]\n"
    "ldp x28, x27, [sp, #32]\n"
    "ldp d9, d8, [sp, #16]\n"
    "ldp d11, d10, [sp], #128\n"
    "ret\n"
    "\n"
    ".globl _mgt_fixture_symbol\n"
    ".p2align 2\n"
    "_mgt_fixture_symbol:\n"
    "mov x0, #0x1234\n"
    "movk x0, #0x5678, lsl #16\n"
    "movk x0, #0x9abc, lsl #32\n"
    "ret\n"
);

/* Minimal Lua 5.2 stack/registry/eval state (called only on main thread). */
enum {
    STACK_CAP = 32,
    VAL_NIL = 0,
    VAL_LIGHTUSERDATA = 2,
    VAL_STRING = 4,
    VAL_CFUNCTION = 6,
    VAL_CHUNK = 100
};

typedef struct {
    int type;
    void *ptr;
    LuaCFunction fn;
    char *str;
    size_t len;
} StackVal;

static StackVal g_stack[STACK_CAP];
static int g_top = 0;

static void *g_reg_key = NULL;
static char g_reg_val[64];
static size_t g_reg_len = 0;
static int g_reg_has = 0;

static char *g_chunk_buf = NULL;
static size_t g_chunk_len = 0;
static int g_revision = 0;
static char g_generation[32] = "gen-1";

static void clear_slot(StackVal *v) {
    if (v->str != NULL) {
        free(v->str);
        v->str = NULL;
    }
    v->type = VAL_NIL;
    v->ptr = NULL;
    v->fn = NULL;
    v->len = 0;
}

static int resolve_index(int idx) {
    if (idx > 0) return idx - 1;
    if (idx < 0 && idx > -1000000) return g_top + idx;
    return -1;
}

static void push_str_copy(const char *s, size_t len) {
    if (g_top >= STACK_CAP) return;
    StackVal *v = &g_stack[g_top++];
    clear_slot(v);
    v->type = VAL_STRING;
    v->str = (char *)malloc(len + 1);
    if (v->str != NULL) {
        memcpy(v->str, s, len);
        v->str[len] = 0;
        v->len = len;
    }
}

static void read_scene_mode(char *buf, size_t cap) {
    strcpy(buf, "ready");
    FILE *f = fopen("scene.txt", "r");
    if (f == NULL) return;
    if (fgets(buf, (int)cap, f) != NULL) {
        size_t n = strlen(buf);
        while (n > 0 && (buf[n - 1] == '\n' || buf[n - 1] == '\r')) buf[--n] = 0;
    }
    fclose(f);
}

static void write_scene_mode(const char *mode) {
    FILE *f = fopen("scene.txt", "w");
    if (f == NULL) return;
    fputs(mode, f);
    fclose(f);
}

static void append_event(int had_bootstrap, const char *mode, int rev) {
    FILE *f = fopen("eval.log", "a");
    if (f == NULL) return;
    fprintf(f, "eval bootstrap=%d mode=%s rev=%d\n", had_bootstrap, mode, rev);
    fclose(f);
}

EXPORT int mgt_fixture_lua_gettop(lua_State *L) {
    (void)L;
    return g_top;
}

EXPORT void mgt_fixture_lua_settop(lua_State *L, int idx) {
    (void)L;
    int target = idx >= 0 ? idx : g_top + idx + 1;
    if (target < 0) target = 0;
    if (target > STACK_CAP) target = STACK_CAP;
    while (g_top > target) {
        clear_slot(&g_stack[--g_top]);
    }
    while (g_top < target) {
        clear_slot(&g_stack[g_top++]);
    }
}

EXPORT int mgt_fixture_lua_checkstack(lua_State *L, int extra) {
    (void)L;
    return (g_top + extra) <= STACK_CAP ? 1 : 0;
}

EXPORT int mgt_fixture_lua_type(lua_State *L, int idx) {
    (void)L;
    int pos = resolve_index(idx);
    if (pos < 0 || pos >= g_top) return VAL_NIL;
    return g_stack[pos].type;
}

EXPORT const char *mgt_fixture_lua_tolstring(lua_State *L, int idx, size_t *len) {
    (void)L;
    int pos = resolve_index(idx);
    if (pos < 0 || pos >= g_top || g_stack[pos].type != VAL_STRING) {
        if (len != NULL) *len = 0;
        return NULL;
    }
    if (len != NULL) *len = g_stack[pos].len;
    return g_stack[pos].str;
}

EXPORT const char *mgt_fixture_lua_pushlstring(lua_State *L, const char *s, size_t len) {
    (void)L;
    push_str_copy(s, len);
    return g_top > 0 ? g_stack[g_top - 1].str : NULL;
}

EXPORT void mgt_fixture_lua_pushcclosure(lua_State *L, LuaCFunction fn, int n) {
    (void)L;
    (void)n;
    if (g_top >= STACK_CAP) return;
    StackVal *v = &g_stack[g_top++];
    clear_slot(v);
    v->type = VAL_CFUNCTION;
    v->fn = fn;
}

EXPORT void mgt_fixture_lua_pushlightuserdata(lua_State *L, void *p) {
    (void)L;
    if (g_top >= STACK_CAP) return;
    StackVal *v = &g_stack[g_top++];
    clear_slot(v);
    v->type = VAL_LIGHTUSERDATA;
    v->ptr = p;
}

EXPORT void mgt_fixture_lua_rawget(lua_State *L, int idx) {
    (void)L;
    (void)idx;
    if (g_top <= 0) return;
    StackVal *key = &g_stack[g_top - 1];
    int match = (key->type == VAL_LIGHTUSERDATA && g_reg_has && key->ptr == g_reg_key);
    clear_slot(key);
    if (match) {
        g_top--;
        push_str_copy(g_reg_val, g_reg_len);
    }
}

EXPORT void mgt_fixture_lua_rawset(lua_State *L, int idx) {
    (void)L;
    (void)idx;
    if (g_top < 2) return;
    StackVal *val = &g_stack[g_top - 1];
    StackVal *key = &g_stack[g_top - 2];
    if (key->type == VAL_LIGHTUSERDATA && val->type == VAL_STRING && val->len <= sizeof(g_reg_val)) {
        g_reg_key = key->ptr;
        memcpy(g_reg_val, val->str, val->len);
        g_reg_len = val->len;
        g_reg_has = 1;
    }
    clear_slot(&g_stack[--g_top]);
    clear_slot(&g_stack[--g_top]);
}

EXPORT int mgt_fixture_lua_loadbufferx(lua_State *L, const char *buff, size_t sz, const char *name, const char *mode) {
    (void)L;
    (void)name;
    (void)mode;
    free(g_chunk_buf);
    g_chunk_buf = (char *)malloc(sz + 1);
    if (g_chunk_buf == NULL) return 4;
    memcpy(g_chunk_buf, buff, sz);
    g_chunk_buf[sz] = 0;
    g_chunk_len = sz;
    if (g_top >= STACK_CAP) return 4;
    StackVal *v = &g_stack[g_top++];
    clear_slot(v);
    v->type = VAL_CHUNK;
    return 0;
}

EXPORT int mgt_fixture_lua_pcallk(lua_State *L, int nargs, int nresults, int errfunc, int ctx, LuaCFunction k) {
    (void)nargs;
    (void)errfunc;
    (void)ctx;
    (void)k;
    if (g_top <= 0) return 2;
    StackVal fn_slot = g_stack[--g_top];
    g_stack[g_top].str = NULL;
    g_stack[g_top].type = VAL_NIL;

    if (fn_slot.type == VAL_CFUNCTION && fn_slot.fn != NULL) {
        (void)fn_slot.fn(L);
        return 0;
    }
    if (fn_slot.type != VAL_CHUNK || g_chunk_buf == NULL) {
        if (nresults != 0) push_str_copy("invalid callable", 16);
        return 2;
    }

    int had_bootstrap = (strstr(g_chunk_buf, "local residentRevision = \"") != NULL
                         && strstr(g_chunk_buf, "__MGT_RESIDENT_SOURCE_SHA256__") == NULL)
                            ? 1
                            : 0;
    char mode[64];
    read_scene_mode(mode, sizeof(mode));

    if (strcmp(mode, "booting") == 0) {
        append_event(had_bootstrap, mode, g_revision);
        const char *err = "Unsupported game runtime: missing table SessionState";
        if (nresults != 0) push_str_copy(err, strlen(err));
        return 2;
    }
    if (strcmp(mode, "lua-fail-once") == 0) {
        append_event(had_bootstrap, mode, g_revision);
        write_scene_mode("ready");
        const char *err = "fixture connect error";
        if (nresults != 0) push_str_copy(err, strlen(err));
        return 2;
    }
    if (strcmp(mode, "unknown-once") == 0) {
        append_event(had_bootstrap, mode, g_revision);
        write_scene_mode("ready");
        const char *err = "MGT_OUTCOME_UNKNOWN: simulated ambiguous state";
        if (nresults != 0) push_str_copy(err, strlen(err));
        return 2;
    }
    if (strcmp(mode, "reset-gen-once") == 0) {
        append_event(had_bootstrap, mode, g_revision);
        write_scene_mode("ready");
        snprintf(g_generation, sizeof(g_generation), "gen-2");
        g_revision = 0;
        const char *err = "attempt to index global '__MacGamingTrainerV1' (a nil value)";
        if (nresults != 0) push_str_copy(err, strlen(err));
        return 2;
    }

    if (strcmp(mode, "hang-once") == 0) {
        /* Claimed at once, then still running past the Host's 30 s status deadline. */
        append_event(had_bootstrap, "claim-hang-once", g_revision);
        write_scene_mode("ready");
        sleep(31);
    }

    if (strcmp(mode, "slow-once") == 0) {
        /* Claimed at once, then still running past the worker's 2 s mailbox deadline. */
        write_scene_mode("ready");
        usleep(2600000);
    }

    g_revision += 1;
    append_event(had_bootstrap, mode, g_revision);
    char reply[1024];
    if (strcmp(mode, "waiting") == 0) {
        snprintf(
            reply,
            sizeof(reply),
            "{\"status\":\"waiting\",\"scene\":\"loading\","
            "\"capabilities\":{\"setFeature\":true,\"setResource\":false},"
            "\"__trainerObservation\":{\"generation\":\"%s\",\"revision\":%d,\"retained\":[]}}",
            g_generation,
            g_revision
        );
    } else {
        snprintf(
            reply,
            sizeof(reply),
            "{\"status\":\"ready\",\"scene\":\"run\",\"health\":88,"
            "\"runtimeDiagnostics\":{\"revision\":\"fixture\"},"
            "\"capabilities\":{\"setFeature\":true,\"setResource\":true},"
            "\"__trainerObservation\":{\"generation\":\"%s\",\"revision\":%d,\"retained\":[]}}",
            g_generation,
            g_revision
        );
    }
    if (nresults != 0) push_str_copy(reply, strlen(reply));
    return 0;
}

static int g_fake_lua_state_2 = 0x5678;

int main(void) {
    setvbuf(stdout, NULL, _IONBF, 0);
    puts("started");
    while (access("stop", F_OK) != 0) {
        if (access("reload_lua", F_OK) == 0) {
            unlink("reload_lua");
            g_lua_interface = &g_fake_lua_state_2;
            g_reg_has = 0;
            snprintf(g_generation, sizeof(g_generation), "gen-3");
            g_revision = 0;
            puts("reloaded");
        }
        app_update(0.016f);
        usleep(500);
    }
    free(g_chunk_buf);
    return 0;
}
