/* Hades I command transport: the x86_64 game-side hook and Lua payload around
 * the Core mailbox (Native/CommandMailbox). Protocol entry points are compiled
 * for both arm64 (producer) and x86_64 (target consumer under Rosetta 2), so
 * every shared-memory transition uses the same C11 ABI. The target hook
 * replaces sgg::HadesApp::Update(float) via its writable __DATA vtable slot
 * with zero __TEXT patching. */
#if !defined(__APPLE__) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#include "MailboxExports.h"
#include "SupportedBuildIdentity.h"

#if defined(MGT_MAILBOX_RUNTIME_TEST) || (defined(__APPLE__) && defined(__x86_64__) && !defined(MGT_MAILBOX_PORTABLE_TEST))
#include <math.h>
#if !defined(MGT_MAILBOX_RUNTIME_TEST) && defined(__APPLE__) && defined(__x86_64__) && !defined(MGT_MAILBOX_PORTABLE_TEST)
#include <dlfcn.h>
#include <dispatch/dispatch.h>
#include <stdlib.h>
#define MGT_MAILBOX_RENDEZVOUS_ENABLED 1
#define MGT_MAILBOX_HAS_CONTROL 1
#endif

/* Exact Lua 5.2 API and supported x86_64 Game.macOS image. */
#define LUA_APIS(X) \
    X(int, gettop, (lua_State *), 0x27ad, "554889e5488b4710488b4f20482b0148") \
    X(void, settop, (lua_State *, int), 0x27c6, "554889e585f67836488b4710488b4f20") \
    X(int, checkstack, (lua_State *, int), 0x2634, "554889e54157415653508975e4488b47") \
    X(int, type, (lua_State *, int), 0x2a08, "554889e5e84afeffff483b05085a5200") \
    X(const char *, tolstring, (lua_State *, int, size_t *), 0x2cdd, "554889e54157415653504989d64189f7") \
    X(const char *, pushlstring, (lua_State *, const char *, size_t), 0x2efd, "554889e54157415653504989d64989f7") \
    X(void, pushcclosure, (lua_State *, LuaCFunction, int), 0x30d0, "554889e54157415653504989f74889fb") \
    X(void, pushlightuserdata, (lua_State *, void *), 0x3190, "554889e5488b4710488930c740080200") \
    X(void, rawget, (lua_State *, int), 0x32ca, "554889e553504889fbe883f5ffff488b") \
    X(void, rawset, (lua_State *, int), 0x356d, "554889e54157415653504989ffe8dcf2") \
    X(int, loadbufferx, (lua_State *, const char *, size_t, const char *, const char *), 0x191e1, "554889e54883ec10488d45f048893048") \
    X(int, pcallk, (lua_State *, int, int, int, int, LuaCFunction), 0x37e8, "554889e54157415641554154534883ec")

#define HADES_APP_UPDATE_RVA ((uintptr_t)UINT64_C(0x0c4b80))
#define HADES_APP_VTABLE_RVA ((uintptr_t)UINT64_C(0x52e2c8))
#define HADES_APP_UPDATE_VSLOT_RVA ((uintptr_t)UINT64_C(0x52e2f8))
#define LUA_INTERFACE_RVA ((uintptr_t)UINT64_C(0x5430a8))
/* Engine clock symbols from runtime/symbols.json for this supported image. */
#define APP_INSTANCE_RVA ((uintptr_t)UINT64_C(0x2281ca8))
#define AUTO_RESET_TIME_SCALE_RVA ((uintptr_t)UINT64_C(0x22813c4))
#define NO_FIXED_STEP_RVA ((uintptr_t)UINT64_C(0x1b4aeb4))
#define APP_USE_FIXED_STEP_OFFSET ((uintptr_t)0x1A)
#define APP_ACCUMULATOR_OFFSET ((uintptr_t)0x90)
#define APP_TIME_SCALE_OFFSET ((uintptr_t)0x94)
#define H1_FIXED_STEP_MAXIMUM 5.0f
#define HADES_APP_UPDATE_PREFIX "554889e54157415641554154534883ec"

#define MGT_MAILBOX_IMAGE_NAME "Hades"
#define MGT_LUA_CHUNK_NAME "MacGamingTrainer.Hades"
/* The resident names these outcomes by their localization key. */
#include "LuaMailboxExecutor.h"

#if !defined(MGT_MAILBOX_RUNTIME_TEST)
#include "MailboxPatch.h"

typedef void (*HadesAppUpdateFn)(void *self, float delta_time);
static HadesAppUpdateFn original_hades_app_update;

static void mgtHadesCheckExitedClockOwner(void);

static void mgtHadesAppUpdateHook(void *self, float delta_time) {
    if (pthread_main_np()) mgtHadesCheckExitedClockOwner();
    mgtCommandMailboxPump();
    if (original_hades_app_update != NULL) {
        original_hades_app_update(self, delta_time);
    }
}
#endif

#if !defined(MGT_MAILBOX_RUNTIME_TEST)
static int verifyImage(uintptr_t base, char *output, size_t capacity) {
    uintptr_t max_rva = LUA_INTERFACE_RVA > HADES_APP_UPDATE_VSLOT_RVA
        ? LUA_INTERFACE_RVA : HADES_APP_UPDATE_VSLOT_RVA;
    static const uint8_t expected_uuid[16] = { MGT_SUPPORTED_GAME_UUID_BYTES };
    int verified = mgtMailboxVerifyImage(base, UINT32_C(0x01000007), max_rva, expected_uuid,
                                         "Mailbox requires " MGT_SUPPORTED_GAME_DESCRIPTION, output, capacity);
    if (verified != 0) return verified;
    LuaAPI candidate;
    verified = resolveLua(base, &candidate, output, capacity);
    if (verified != 0) return verified;
    if (!prefixMatches(base + HADES_APP_UPDATE_RVA, HADES_APP_UPDATE_PREFIX))
        return failure(output, capacity, INSTALL_FAILURE, "HadesApp::Update entry prologue mismatch");
    uintptr_t current_vslot = 0;
    if (!readSelf(base + HADES_APP_UPDATE_VSLOT_RVA, &current_vslot, sizeof(current_vslot)))
        return failure(output, capacity, INSTALL_FAILURE, "Cannot read HadesApp::Update vtable slot");
    if (atomic_load_explicit(&hook_installed, memory_order_acquire)) {
        if (base != image_base || current_vslot != (uintptr_t)mgtHadesAppUpdateHook)
            return failure(output, capacity, INSTALL_RESTART_REQUIRED, "Existing mailbox hook has changed");
    } else if (current_vslot != base + HADES_APP_UPDATE_RVA) {
        return failure(output, capacity, INSTALL_RESTART_REQUIRED,
                       "HadesApp::Update vtable slot is already modified or incompatible with this mailbox");
    }
    lua = candidate;
    return 0;
}

/* Installation runs only at a verified main-thread debugger boundary. Other
 * threads may run; only the main thread uses this writable __DATA vtable slot. */
static int installHook(uintptr_t base, char *output, size_t capacity) {
    if (atomic_load_explicit(&hook_installed, memory_order_acquire)) return 0;
    original_hades_app_update = (HadesAppUpdateFn)(base + HADES_APP_UPDATE_RVA);
    int result = mgtPatchDataSlot(base + HADES_APP_UPDATE_VSLOT_RVA, base + HADES_APP_UPDATE_RVA,
                                  (uintptr_t)mgtHadesAppUpdateHook);
    if (result != 0)
        return failure(output, capacity, result,
                       result == INSTALL_FAILURE ? "Cannot write the HadesApp::Update vtable slot"
                                                 : "HadesApp::Update vtable slot changed or could not be restored");
    image_base = base;
    atomic_store_explicit(&hook_installed, 1, memory_order_release);
    return 0;
}
#endif

/* Whether an exited worker's last command allows the game to reset the speed
 * that worker set. A new worker can settle a finished command and keep this
 * game, so the speed must not outlive its owner. After a Lua error the game
 * needs a restart, so change nothing more. */
static int mgtHadesExitAllowsSpeedReset(const MGTMailboxSlot *slot) {
    uint32_t state = mgt_mailbox_state(slot);
    return state == MGT_MAILBOX_IDLE
        || (state == MGT_MAILBOX_COMPLETE
            && (slot->outcome != MGT_MAILBOX_ERROR || mgtMailboxStatusProvesUnevaluated(slot->status)));
}

// Only after confirming the current owner's exit, before retiring it.
// The frame pump would cancel an unclaimed request too late for this reset.
static int mgtHadesPrepareExitReset(int acknowledged) {
    MGTMailboxSlot *slot = active_lease.slot;
    if (!acknowledged || process_tainted || !slot ||
        (mgt_mailbox_flags(slot) & MGT_MAILBOX_POISONED_FLAG)) return 0;
    if (mgt_mailbox_state(slot) == MGT_MAILBOX_POSTED &&
        mgt_mailbox_close(slot, active_lease.hi, active_lease.lo) != MGT_MAILBOX_OK) return 0;
    return !(mgt_mailbox_flags(slot) & MGT_MAILBOX_POISONED_FLAG) && mgtHadesExitAllowsSpeedReset(slot);
}

#if !defined(MGT_MAILBOX_RUNTIME_TEST)
static int mgtMailboxRendezvousInstallSlot(int slot_fd, int wake_fd, uint64_t hi, uint64_t lo,
                                           uint32_t producer_pid, char *output, size_t capacity) {
    int result = mgtMailboxBeginInstall(output, capacity);
    if (result == 0) result = verifyImage(image_base, output, capacity);
    if (result == 0) return installLuaSlot(slot_fd, wake_fd, hi, lo, producer_pid, output, capacity);
    if (slot_fd >= 0) close(slot_fd);
    if (wake_fd >= 0) close(wake_fd);
    return result;
}

enum {
    MGT_H1_TS_CURRENT = 1u,
    MGT_H1_TS_SET = 2u,
    MGT_H1_TS_RESET = 3u,
    MGT_H1_TS_ACK_SPEED = 4u
};

enum {
    H1_TS_RES_OK = 0u,
    H1_TS_RES_INCOMPATIBLE = 1u,
    H1_TS_RES_RUNTIME_NOT_READY = 2u,
    H1_TS_RES_VERIFY_FAILED = 3u,
    H1_TS_RES_OUTCOME_UNKNOWN = 4u,
    H1_TS_RES_INVALID_VALUE = 5u,
    H1_TS_RES_TAINTED = 6u
};

static float normalizeH1Speed(float value) {
    return value == 0.0f ? 0.0f : value;
}

static int writeSelfChecked(uintptr_t address, const void *source, size_t size) {
    if (address == 0 || address > UINTPTR_MAX - size) return 0;
    return mach_vm_write(mach_task_self(), address, (vm_offset_t)source, (mach_msg_type_number_t)size)
        == KERN_SUCCESS;
}

/* Only a speed receipt durably acknowledged by its producer authorizes
 * cleanup on that process's exit. The DISPATCH_SOURCE_TYPE_PROC watch
 * identifies the original process even after its numeric PID is reused. */
typedef struct { uint64_t epoch; } H1ClockExitCtx;

static struct {
    dispatch_source_t exit_source;
    uint64_t epoch;
    uint32_t pid;
    uint64_t hi;
    uint64_t lo;
    uint32_t pending_receipt;
    int acknowledged;
} h1_clock_owner;
static uint32_t h1_clock_receipt;
static uint64_t h1_clock_next_epoch;
static atomic_uint_fast64_t h1_clock_active_epoch, h1_clock_exited_epoch;

static void h1NoteExitedEpoch(uint64_t epoch) {
    uint64_t prior = atomic_load_explicit(&h1_clock_exited_epoch, memory_order_relaxed);
    while (prior < epoch && !atomic_compare_exchange_weak_explicit(
               &h1_clock_exited_epoch, &prior, epoch, memory_order_release, memory_order_relaxed)) {}
}

static void h1ClockExitEventHandler(void *context) {
    H1ClockExitCtx *ctx = (H1ClockExitCtx *)context;
    h1NoteExitedEpoch(ctx->epoch);
}

static void h1ClockExitCancelHandler(void *context) {
    free(context);
}

static void releaseH1ClockOwner(void) {
    atomic_store_explicit(&h1_clock_active_epoch, 0, memory_order_release);
    if (h1_clock_owner.exit_source) {
        dispatch_source_cancel(h1_clock_owner.exit_source);
        dispatch_release(h1_clock_owner.exit_source);
        h1_clock_owner.exit_source = NULL;
    }
    h1_clock_owner.epoch = 0;
    h1_clock_owner.pid = 0;
    h1_clock_owner.acknowledged = 0;
    h1_clock_owner.pending_receipt = 0;
}

static int currentH1ClockOwner(void) {
    return h1_clock_owner.pid != 0 && active_lease.slot != NULL
        && h1_clock_owner.pid == mgt_rdv_control_owner_pid
        && h1_clock_owner.hi == active_lease.hi && h1_clock_owner.lo == active_lease.lo;
}

static void prepareH1ClockOwner(void) {
    if (currentH1ClockOwner()) return;
    uint32_t pid = mgt_rdv_control_owner_pid;
    uint64_t epoch = h1_clock_next_epoch < UINT64_MAX ? ++h1_clock_next_epoch : 0;
    dispatch_source_t source = NULL;
    if (pid != 0 && epoch != 0) {
        H1ClockExitCtx *ctx = (H1ClockExitCtx *)malloc(sizeof(*ctx));
        if (ctx) {
            source = dispatch_source_create(
                DISPATCH_SOURCE_TYPE_PROC,
                (uintptr_t)pid,
                DISPATCH_PROC_EXIT,
                dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0)
            );
            if (source) {
                ctx->epoch = epoch;
                dispatch_set_context(source, ctx);
                dispatch_source_set_cancel_handler_f(source, h1ClockExitCancelHandler);
                dispatch_source_set_event_handler_f(source, h1ClockExitEventHandler);
            } else {
                free(ctx);
            }
        }
    }
    releaseH1ClockOwner();
    h1_clock_owner.exit_source = source;
    h1_clock_owner.epoch = source ? epoch : 0;
    h1_clock_owner.pid = pid;
    h1_clock_owner.hi = active_lease.hi;
    h1_clock_owner.lo = active_lease.lo;
    if (source) {
        atomic_store_explicit(&h1_clock_active_epoch, epoch, memory_order_release);
        dispatch_resume(source);
        if (!producerAlive(pid)) h1NoteExitedEpoch(epoch);
    }
}

static int mgtMailboxRendezvousControl(uint32_t subop, uint32_t flags, const uint8_t *payload,
                                       uint32_t payload_len, uint32_t *u32_out, double *f64_out,
                                       char *output, size_t capacity) {
    (void)flags;
    if (subop != MGT_H1_TS_CURRENT && subop != MGT_H1_TS_SET
        && subop != MGT_H1_TS_RESET && subop != MGT_H1_TS_ACK_SPEED) {
        return failure(output, capacity, -5, "Unsupported Hades TimeScale control sub-operation");
    }
    if (atomic_load_explicit(&process_tainted, memory_order_acquire) != 0) {
        *u32_out = H1_TS_RES_TAINTED;
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "Hades target is tainted");
    }
    if (subop == MGT_H1_TS_ACK_SPEED) {
        uint32_t receipt = 0;
        if (payload_len == sizeof(receipt)) memcpy(&receipt, payload, sizeof(receipt));
        if (receipt == 0 || receipt != h1_clock_owner.pending_receipt || !currentH1ClockOwner())
            return failure(output, capacity, INSTALL_FAILURE, "Hades speed receipt is not current");
        h1_clock_owner.pending_receipt = 0;
        h1_clock_owner.acknowledged = 1;
        return 0;
    }
    uintptr_t base = image_base;
    if (atomic_load_explicit(&hook_installed, memory_order_acquire) == 0 || base == 0) {
        *u32_out = H1_TS_RES_INCOMPATIBLE;
        return failure(output, capacity, INSTALL_FAILURE, "Hades mailbox hook is not installed");
    }
    uintptr_t app_ptr = 0;
    uint8_t auto_reset = 0xffu;
    uintptr_t auto_reset_addr = base + AUTO_RESET_TIME_SCALE_RVA;
    uintptr_t no_fixed_step_addr = base + NO_FIXED_STEP_RVA;
    if (!readSelf(base + APP_INSTANCE_RVA, &app_ptr, sizeof(app_ptr))
        || !readSelf(auto_reset_addr, &auto_reset, sizeof(auto_reset))) {
        *u32_out = H1_TS_RES_INCOMPATIBLE;
        return failure(output, capacity, INSTALL_FAILURE, "Cannot read Hades App::INSTANCE or AUTO_RESET_TIME_SCALE");
    }
    if (auto_reset > 1u) {
        *u32_out = H1_TS_RES_INCOMPATIBLE;
        return failure(output, capacity, INSTALL_FAILURE, "Unexpected sgg::Debug::AUTO_RESET_TIME_SCALE flag byte");
    }
    int skip_if_clean = subop == MGT_H1_TS_RESET;
    if (app_ptr == 0) {
        if (skip_if_clean && auto_reset == 0u) {
            releaseH1ClockOwner();
            *u32_out = H1_TS_RES_OK;
            *f64_out = 1.0;
            return 0;
        }
        *u32_out = H1_TS_RES_RUNTIME_NOT_READY;
        return failure(output, capacity, INSTALL_FAILURE, "sgg::App::INSTANCE is null");
    }
    uint8_t no_fixed_step = 0xffu;
    uint8_t use_fixed_step = 0xffu;
    uint32_t raw_scale_bits = 0;
    if (app_ptr > UINTPTR_MAX - APP_TIME_SCALE_OFFSET - sizeof(uint32_t)
        || !readSelf(no_fixed_step_addr, &no_fixed_step, 1)
        || !readSelf(app_ptr + APP_USE_FIXED_STEP_OFFSET, &use_fixed_step, 1)
        || !readSelf(app_ptr + APP_TIME_SCALE_OFFSET, &raw_scale_bits, sizeof(raw_scale_bits))) {
        *u32_out = H1_TS_RES_INCOMPATIBLE;
        return failure(output, capacity, INSTALL_FAILURE, "Cannot inspect sgg::App fixed-step or TimeScale memory");
    }
    if (no_fixed_step > 1u || use_fixed_step > 1u) {
        *u32_out = H1_TS_RES_INCOMPATIBLE;
        return failure(output, capacity, INSTALL_FAILURE, "Unexpected sgg::App fixed-step flag byte");
    }
    float current_scale = 0.0f;
    memcpy(&current_scale, &raw_scale_bits, sizeof(current_scale));
    current_scale = normalizeH1Speed(current_scale);

    uint8_t baseline_step = (no_fixed_step == 1u) ? 0u : 1u;
    if (subop == MGT_H1_TS_CURRENT) {
        if (!isfinite(current_scale) || current_scale < 0.0f || current_scale > 10.0f) {
            *u32_out = H1_TS_RES_VERIFY_FAILED;
            *f64_out = isfinite(current_scale) ? (double)current_scale : 0.0;
            return failure(output, capacity, INSTALL_FAILURE, "Observed sgg::App::TimeScale is invalid");
        }
        uint8_t exp_fixed_step = (current_scale == 0.0f || current_scale > H1_FIXED_STEP_MAXIMUM) ? 0u : baseline_step;
        uint8_t exp_auto_reset = (current_scale == 1.0f) ? 0u : 1u;
        if (auto_reset != exp_auto_reset || use_fixed_step != exp_fixed_step) {
            *u32_out = H1_TS_RES_VERIFY_FAILED;
            *f64_out = (double)current_scale;
            if (output != NULL && capacity != 0) {
                snprintf(
                    output,
                    capacity,
                    "sgg::App::TimeScale=%g has inconsistent engine clock control flags: expected autoReset=%u, fixedStep=%u, observed autoReset=%u, fixedStep=%u",
                    (double)current_scale,
                    (unsigned)exp_auto_reset,
                    (unsigned)exp_fixed_step,
                    (unsigned)auto_reset,
                    (unsigned)use_fixed_step);
                output[capacity - 1] = 0;
            }
            return INSTALL_FAILURE;
        }
        *u32_out = H1_TS_RES_OK;
        *f64_out = (double)current_scale;
        return 0;
    }

    float target_speed = 1.0f;
    if (subop == MGT_H1_TS_SET) {
        if (payload_len != sizeof(float)) {
            *u32_out = H1_TS_RES_INVALID_VALUE;
            return failure(output, capacity, INSTALL_FAILURE, "Hades TimeScale set requires a float32 speed");
        }
        float requested = 0.0f;
        memcpy(&requested, payload, sizeof(requested));
        if (!isfinite(requested) || requested < 0.0f || requested > 10.0f) {
            *u32_out = H1_TS_RES_INVALID_VALUE;
            return failure(output, capacity, INSTALL_FAILURE, "TimeScale speed out of range");
        }
        target_speed = normalizeH1Speed(requested);
    }

    if (!isfinite(current_scale) || current_scale < 0.0f) {
        *u32_out = H1_TS_RES_VERIFY_FAILED;
        *f64_out = (double)target_speed;
        return failure(output, capacity, INSTALL_FAILURE, "Observed sgg::App::TimeScale before mutation is invalid");
    }

    uint32_t packed_speed_bits = 0;
    memcpy(&packed_speed_bits, &target_speed, sizeof(packed_speed_bits));
    if (skip_if_clean && raw_scale_bits == packed_speed_bits && auto_reset == 0u && use_fixed_step == baseline_step) {
        releaseH1ClockOwner();
        *u32_out = H1_TS_RES_OK;
        *f64_out = 1.0;
        return 0;
    }

    uint8_t target_fixed_step = (target_speed == 0.0f || target_speed > H1_FIXED_STEP_MAXIMUM) ? 0u : baseline_step;
    uint8_t target_auto_reset = (target_speed == 1.0f) ? 0u : 1u;
    int switch_step_mode = (use_fixed_step != target_fixed_step);
    int clear_accumulator = switch_step_mode || target_speed == 0.0f || target_speed == 1.0f;
    uint32_t zero_f32 = 0u;
    uintptr_t acc_addr = app_ptr + APP_ACCUMULATOR_OFFSET;
    uintptr_t fixed_step_addr = app_ptr + APP_USE_FIXED_STEP_OFFSET;
    uintptr_t scale_addr = app_ptr + APP_TIME_SCALE_OFFSET;

    // A new write retires the previous acknowledgement before touching the clock.
    if (target_speed == 1.0f) releaseH1ClockOwner();
    else {
        prepareH1ClockOwner();
        h1_clock_owner.acknowledged = 0;
        h1_clock_owner.pending_receipt = 0;
    }
    int write_ok = 1;
    if (target_speed == 1.0f) {
        if (clear_accumulator && !writeSelfChecked(acc_addr, &zero_f32, sizeof(zero_f32))) write_ok = 0;
        if (write_ok && switch_step_mode && !writeSelfChecked(fixed_step_addr, &target_fixed_step, 1)) write_ok = 0;
        if (write_ok && !writeSelfChecked(scale_addr, &packed_speed_bits, sizeof(packed_speed_bits))) write_ok = 0;
        if (write_ok && !writeSelfChecked(auto_reset_addr, &target_auto_reset, 1)) write_ok = 0;
    } else {
        if (!writeSelfChecked(auto_reset_addr, &target_auto_reset, 1)) write_ok = 0;
        if (write_ok && !writeSelfChecked(scale_addr, &packed_speed_bits, sizeof(packed_speed_bits))) write_ok = 0;
        if (write_ok && clear_accumulator && !writeSelfChecked(acc_addr, &zero_f32, sizeof(zero_f32))) write_ok = 0;
        if (write_ok && switch_step_mode && !writeSelfChecked(fixed_step_addr, &target_fixed_step, 1)) write_ok = 0;
    }
    if (!write_ok) {
        process_tainted = 1;
        *u32_out = H1_TS_RES_OUTCOME_UNKNOWN;
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "Cannot write Hades App TimeScale state");
    }

    uint8_t obs_auto_reset = 0xffu;
    uint8_t obs_fixed_step = 0xffu;
    uint32_t obs_scale_bits = 0;
    uint32_t obs_acc_bits = 0;
    if (!readSelf(auto_reset_addr, &obs_auto_reset, 1)
        || !readSelf(fixed_step_addr, &obs_fixed_step, 1)
        || !readSelf(scale_addr, &obs_scale_bits, sizeof(obs_scale_bits))
        || obs_auto_reset != target_auto_reset
        || obs_fixed_step != target_fixed_step
        || obs_scale_bits != packed_speed_bits) {
        process_tainted = 1;
        *u32_out = H1_TS_RES_OUTCOME_UNKNOWN;
        return failure(output, capacity, INSTALL_RESTART_REQUIRED,
                       "Hades App clock readback did not match written TimeScale state");
    }
    if (clear_accumulator && (!readSelf(acc_addr, &obs_acc_bits, sizeof(obs_acc_bits)) || obs_acc_bits != zero_f32)) {
        process_tainted = 1;
        *u32_out = H1_TS_RES_OUTCOME_UNKNOWN;
        return failure(output, capacity, INSTALL_RESTART_REQUIRED,
                       "Hades App accumulator readback did not clear to zero");
    }

    float observed_speed = 0.0f;
    memcpy(&observed_speed, &obs_scale_bits, sizeof(observed_speed));
    if (target_speed == 1.0f) *u32_out = H1_TS_RES_OK;
    else {
        if (++h1_clock_receipt == 0) ++h1_clock_receipt;
        h1_clock_owner.pending_receipt = h1_clock_receipt;
        *u32_out = h1_clock_receipt;
    }
    *f64_out = (double)normalizeH1Speed(observed_speed);
    return 0;
}

static void mgtHadesCheckExitedClockOwner(void) {
    if (h1_clock_owner.pid == 0 || in_pump || installing) return;
    if (!currentH1ClockOwner() || process_tainted
        || (mgt_mailbox_flags(active_lease.slot) & MGT_MAILBOX_POISONED_FLAG)) {
        releaseH1ClockOwner();
        return;
    }
    if (h1_clock_owner.exit_source != NULL) {
        if (atomic_load_explicit(&h1_clock_exited_epoch, memory_order_acquire) < h1_clock_owner.epoch)
            return;
    } else if (producerAlive(h1_clock_owner.pid)) {
        // Fallback only if DISPATCH_SOURCE_TYPE_PROC creation failed: require a
        // confirmed absent PID rather than guessing on a reused PID.
        return;
    }
    int can_reset = mgtHadesPrepareExitReset(h1_clock_owner.acknowledged);
    releaseH1ClockOwner();
    if (can_reset) {
        uint32_t result = 0;
        double speed = 0;
        // The same verified native setter checks and reads back the clock.
        // There is no retry if cleanup cannot be confirmed.
        (void)mgtMailboxRendezvousControl(MGT_H1_TS_RESET, 0, NULL, 0, &result, &speed, NULL, 0);
    }
}

#include "MailboxRendezvous.h"

EXPORT int MGTCommandMailboxInstall(void *state_pointer, uintptr_t base, const char *path,
                                    uint64_t hi, uint64_t lo, volatile unsigned char *phase,
                                    char *output, size_t capacity) {
    int result = mgtMailboxBeginInstall(output, capacity);
    if (result != 0) return result;
    result = verifyImage(base, output, capacity);
    if (result != 0) return result;
    lua_State *current = NULL;
    if (state_pointer == NULL || !readSelf(base + LUA_INTERFACE_RVA, &current, sizeof(current))
        || current != state_pointer)
        return failure(output, capacity, INSTALL_FAILURE, "LuaInterface changed before mailbox installation");
    MGTMailboxSlot *slot = NULL;
    result = mgtMailboxMapSlot(path, hi, lo, &slot, output, capacity);
    if (result != 0) return result;
    MailboxLease candidate = { slot, current, hi, lo };
    if (phase != NULL) *phase = 1;
    result = beginLuaLease(&candidate, output, capacity);
    if (phase != NULL) *phase = 2;
    if (result == 0) result = installHook(base, output, capacity);
    return mgtMailboxFinishInstall(&candidate, result);
}

EXPORT int MGTCommandMailboxBootstrap(uintptr_t base, const char *socket_path, char *output, size_t capacity) {
    int result = mgtMailboxBeginInstall(output, capacity);
    if (result != 0) return result;
    result = verifyImage(base, output, capacity);
    if (result != 0) return result;
    if (mgt_mailbox_monotonic_ns() == 0)
        return failure(output, capacity, INSTALL_FAILURE, "Cannot read mailbox monotonic clock");
    result = installHook(base, output, capacity);
    if (result != 0) return result;
    if (socket_path != NULL && socket_path[0] != 0) {
        int started = mgtRdvStart(socket_path, output, capacity);
        // The hook is installed; only the optional channel is unavailable.
        return started == 0 ? 0 : -3;
    }
    return 0;
}

#endif
#endif
