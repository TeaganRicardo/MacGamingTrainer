/* Hades II direct control receiver. Included after the image and lease owner. */
enum {
    MGT_H2_TW_CURRENT = 1u,
    MGT_H2_TW_SET_SPEED = 2u,
    MGT_H2_TW_RESET = 3u
};

enum {
    TW_RES_OK = 0u,
    TW_RES_ABI_MISMATCH = 1u,
    TW_RES_INSTALL_ERR = 2u,
    TW_RES_STATE_UNKNOWN = 3u,
    TW_RES_NO_CLOCK_BINDINGS = 4u,
    TW_RES_SET_FAILED = 5u,
    TW_RES_HELPER_MISSING = 6u,
    TW_RES_LOAD_FAILED = 7u,
    TW_RES_LOADED_SYMBOLS_MISSING = 8u
};

typedef struct {
    double speed;
    uint8_t helper_uuid[16];
} MGTH2TimeWarpControlHeader;

_Static_assert(sizeof(MGTH2TimeWarpControlHeader) == 24, "Hades II TimeWarp control payload mismatch");

static const uint8_t time_warp_helper_uuid[16] = { MGT_PROCESS_TIME_WARP_UUID_BYTES };

static struct {
    void *handle;
    uint32_t (*abi)(void);
    uint32_t (*hook_mask)(void);
    int (*install_state)(const char *, size_t);
    double (*get_speed)(void);
    int (*set_speed)(double);
    int (*install)(const char *, size_t, double);
} tw_ctrl;

static int mgtRdvReadFileUuid(const char *path, uint32_t cputype, uint32_t filetype, uint8_t out_uuid[16]);
static int mgtRdvReadImageUuid(uintptr_t base, uint8_t out_uuid[16]);

static int timeWarpHelperPath(char path[PATH_MAX]) {
    Dl_info mailbox_image;
    if (!dladdr((const void *)timeWarpHelperPath, &mailbox_image) || mailbox_image.dli_fname == NULL
        || mailbox_image.dli_fname[0] != '/') return 0;
    const char *separator = strrchr(mailbox_image.dli_fname, '/');
    if (separator == NULL) return 0;
    /* Both the App and checkout place the Core helper beside the Modules tree. */
    int length = snprintf(path, PATH_MAX, "%.*s/../../../Backend/core/native/libMGTTimeWarp.dylib",
                          (int)(separator - mailbox_image.dli_fname), mailbox_image.dli_fname);
    return length > 0 && length < PATH_MAX;
}

static int bindTimeWarpExports(void *handle) {
    tw_ctrl.abi = (uint32_t (*)(void))dlsym(handle, "MGTTimeWarpABI");
    tw_ctrl.hook_mask = (uint32_t (*)(void))dlsym(handle, "MGTTimeWarpHookMask");
    tw_ctrl.install_state = (int (*)(const char *, size_t))dlsym(handle, "MGTTimeWarpInstallState");
    tw_ctrl.get_speed = (double (*)(void))dlsym(handle, "MGTTimeWarpGetSpeed");
    tw_ctrl.set_speed = (int (*)(double))dlsym(handle, "MGTTimeWarpSetSpeed");
    tw_ctrl.install = (int (*)(const char *, size_t, double))dlsym(handle, "MGTTimeWarpInstall");
    if (!tw_ctrl.abi || !tw_ctrl.hook_mask || !tw_ctrl.install_state
        || !tw_ctrl.get_speed || !tw_ctrl.set_speed || !tw_ctrl.install)
        return -1;
    Dl_info loaded_info;
    uint8_t loaded_uuid[16];
    if (!dladdr((const void *)tw_ctrl.abi, &loaded_info) || loaded_info.dli_fbase == NULL
        || !mgtRdvReadImageUuid((uintptr_t)loaded_info.dli_fbase, loaded_uuid)
        || memcmp(loaded_uuid, time_warp_helper_uuid, sizeof(loaded_uuid)) != 0)
        return -2;
    return 0;
}

/* Resolve only the executable header verified by this mailbox lease. A
 * preloaded library can precede it in dyld or even share its basename. */
static const char *timeWarpExecutablePath(uintptr_t base) {
    Dl_info executable;
    if (base == 0 || !dladdr((const void *)base, &executable) || executable.dli_fbase != (const void *)base
        || ((const struct mach_header *)executable.dli_fbase)->filetype != MH_EXECUTE
        || executable.dli_fname == NULL || executable.dli_fname[0] != '/' || strchr(executable.dli_fname, '\n') != NULL)
        return NULL;
    return executable.dli_fname;
}

static int mgtMailboxRendezvousControl(uint32_t subop, uint32_t flags, const uint8_t *payload,
                                       uint32_t payload_len, uint32_t *u32_out, double *f64_out,
                                       char *output, size_t capacity) {
    (void)flags;
    if (atomic_load_explicit(&process_tainted, memory_order_acquire))
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "Hades II target is tainted");
    if (subop != MGT_H2_TW_CURRENT && subop != MGT_H2_TW_SET_SPEED && subop != MGT_H2_TW_RESET)
        return failure(output, capacity, -5, "Unsupported Hades II control sub-operation");
    if (payload_len != sizeof(MGTH2TimeWarpControlHeader))
        return failure(output, capacity, INSTALL_FAILURE, "Invalid Time Warp control payload");
    MGTH2TimeWarpControlHeader request;
    memcpy(&request, payload, sizeof(request));
    if (memcmp(request.helper_uuid, time_warp_helper_uuid, sizeof(request.helper_uuid)) != 0) {
        *u32_out = TW_RES_LOAD_FAILED;
        return failure(output, capacity, INSTALL_FAILURE, "Time Warp request UUID does not match this build");
    }

    if (tw_ctrl.handle == NULL) {
        char helper_path[PATH_MAX];
        struct stat helper_stat;
        if (!timeWarpHelperPath(helper_path)
            || lstat(helper_path, &helper_stat) != 0 || !S_ISREG(helper_stat.st_mode)) {
            *u32_out = TW_RES_HELPER_MISSING;
            return failure(output, capacity, INSTALL_FAILURE, "Packaged Time Warp helper is unavailable");
        }
        uint8_t disk_uuid[16];
        if (!mgtRdvReadFileUuid(helper_path, CPU_TYPE_ARM64, 6u, disk_uuid)
            || memcmp(disk_uuid, time_warp_helper_uuid, sizeof(disk_uuid)) != 0) {
            *u32_out = TW_RES_LOAD_FAILED;
            return failure(output, capacity, INSTALL_FAILURE,
                           "Packaged Time Warp helper UUID does not match expected image");
        }
        void *helper = dlopen(helper_path, RTLD_NOLOAD | RTLD_FIRST);
        if (helper == NULL) {
            if (subop != MGT_H2_TW_SET_SPEED || request.speed == 1.0) {
                *f64_out = 1.0;
                return 0;
            }
            helper = dlopen(helper_path, RTLD_NOW | RTLD_LOCAL | RTLD_FIRST);
            if (helper == NULL) {
                const char *detail = dlerror();
                *u32_out = TW_RES_LOAD_FAILED;
                return failure(output, capacity, INSTALL_FAILURE,
                               detail != NULL ? detail : "Cannot load packaged Time Warp helper");
            }
        }
        int bound = bindTimeWarpExports(helper);
        if (bound != 0) {
            dlclose(helper);
            *u32_out = bound == -2 ? TW_RES_LOAD_FAILED : TW_RES_LOADED_SYMBOLS_MISSING;
            return failure(output, capacity, INSTALL_FAILURE,
                           bound == -2 ? "Loaded Time Warp helper UUID does not match packaged image"
                                       : "Loaded Time Warp helper lacks required exports");
        }
        tw_ctrl.handle = helper;
    }

    uint32_t abi = tw_ctrl.abi();
    if (abi != 2u) {
        *u32_out = TW_RES_ABI_MISMATCH;
        *f64_out = (double)abi;
        return failure(output, capacity, INSTALL_FAILURE, "Time Warp ABI mismatch");
    }

    const char *image_path = timeWarpExecutablePath(image_base);
    if (image_path == NULL)
        return failure(output, capacity, INSTALL_FAILURE, "Cannot identify the Hades II executable");
    size_t path_length = strlen(image_path);
    int state = tw_ctrl.install_state(image_path, path_length);
    if (state == -4) {
        *u32_out = TW_RES_INSTALL_ERR;
        *f64_out = (double)state;
        return failure(output, capacity, INSTALL_FAILURE, "Time Warp image allowlist mismatch");
    }
    if (state == 2) {
        *u32_out = TW_RES_INSTALL_ERR;
        *f64_out = -7.0;
        atomic_store_explicit(&process_tainted, 1, memory_order_release);
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "Partial Time Warp installation");
    }
    if (state != 0 && state != 1) {
        *u32_out = TW_RES_STATE_UNKNOWN;
        *f64_out = (double)state;
        atomic_store_explicit(&process_tainted, 1, memory_order_release);
        return failure(output, capacity, INSTALL_RESTART_REQUIRED, "Time Warp install state is unusable");
    }

    if (subop == MGT_H2_TW_CURRENT || (subop == MGT_H2_TW_RESET && state == 0)) {
        *f64_out = state == 1 ? tw_ctrl.get_speed() : 1.0;
        return 0;
    }
    double target_speed = subop == MGT_H2_TW_RESET ? 1.0 : request.speed;
    int rc = state == 0 ? tw_ctrl.install(image_path, path_length, target_speed)
                        : tw_ctrl.set_speed(target_speed);
    if (rc != 0) {
        *u32_out = state == 0 || rc == -7 ? TW_RES_INSTALL_ERR : TW_RES_SET_FAILED;
        *f64_out = (double)rc;
        if (rc == -7) atomic_store_explicit(&process_tainted, 1, memory_order_release);
        return failure(output, capacity, rc == -7 ? INSTALL_RESTART_REQUIRED : INSTALL_FAILURE,
                       state == 0 ? "Time Warp install failed" : "Time Warp set_speed failed");
    }
    if (state == 0 && tw_ctrl.hook_mask() == 0u) {
        *u32_out = TW_RES_NO_CLOCK_BINDINGS;
        return failure(output, capacity, INSTALL_FAILURE, "Time Warp found no clock bindings");
    }
    *f64_out = tw_ctrl.get_speed();
    return 0;
}
