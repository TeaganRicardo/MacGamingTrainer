/* Private per-process local rendezvous for warm reconnect.
 *
 * Core owns peer verification, descriptor transfer and the main-thread handoff.
 * Modules supply game identity, readiness and slot installation. */
#ifndef MGT_MAILBOX_RENDEZVOUS_H
#define MGT_MAILBOX_RENDEZVOUS_H

#if defined(MGT_MAILBOX_RENDEZVOUS_ENABLED) && defined(__APPLE__) && !defined(MGT_MAILBOX_RUNTIME_TEST) && !defined(MGT_MAILBOX_PORTABLE_TEST)

#include <dlfcn.h>
#include <libkern/OSByteOrder.h>
#include <limits.h>
#include <pthread.h>
#include <sys/socket.h>
#include <sys/time.h>
#include <sys/un.h>

#define MGT_RDV_MAGIC UINT32_C(0x4d475452)
#define MGT_RDV_VERSION UINT32_C(1)
#define MGT_RDV_MAX_DIAG 1024u
#define MGT_RDV_MAX_PAYLOAD 24u

enum {
    MGT_RDV_PING = 1u,
    MGT_RDV_INSTALL_SLOT = 2u,
    MGT_RDV_CONTROL = 3u
};

enum {
    MGT_RDV_OK = 0,
    MGT_RDV_FAILURE = MGT_MAILBOX_INSTALL_FAILURE,
    MGT_RDV_WAITING = -3,
    MGT_RDV_MISMATCH = -4,
    MGT_RDV_UNSUPPORTED = -5,
    MGT_RDV_UNAUTHORIZED = -6
};

enum {
    MGT_RDV_RESP_READY = 1u << 0,
    MGT_RDV_RESP_TAINTED = 1u << 1
};

typedef struct {
    uint32_t magic;
    uint32_t version;
    uint32_t opcode;
    uint32_t subop;
    uint32_t payload_len;
    uint32_t reserved;
    uint64_t hi;
    uint64_t lo;
    uint8_t dylib_uuid[16];
    uint8_t game_uuid[16];
} MGTMailboxRdvRequest;

typedef struct {
    uint32_t magic;
    uint32_t version;
    int32_t status;
    uint32_t flags;
    uint32_t u32_value;
    uint32_t diag_len;
    double f64_value;
    uint8_t dylib_uuid[16];
    uint8_t game_uuid[16];
} MGTMailboxRdvResponse;

_Static_assert(sizeof(MGTMailboxRdvRequest) == 72, "Rendezvous request ABI mismatch");
_Static_assert(sizeof(MGTMailboxRdvResponse) == 64, "Rendezvous response ABI mismatch");

typedef enum {
    MGT_RDV_WORK_NONE = 0,
    MGT_RDV_WORK_QUEUED = 1,
    MGT_RDV_WORK_RUNNING = 2,
    MGT_RDV_WORK_DONE = 3
} MGTRdvWorkState;

typedef struct {
    MGTRdvWorkState state;
#if defined(MGT_MAILBOX_HAS_CONTROL) && !defined(MGT_MAILBOX_CONTROL_ON_LISTENER)
    uint32_t opcode;
    uint32_t subop;
    uint32_t payload_len;
    uint8_t payload[MGT_RDV_MAX_PAYLOAD];
    uint32_t u32_value;
    double f64_value;
#endif
    uint32_t peer_pid;
    uint64_t hi;
    uint64_t lo;
    int slot_fd;
    int wake_fd;
    int32_t status;
    char diag[MGT_RDV_MAX_DIAG];
} MGTRdvMainWork;

static pthread_mutex_t mgt_rdv_work_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t mgt_rdv_work_done = PTHREAD_COND_INITIALIZER;
static MGTRdvMainWork mgt_rdv_work;
static pid_t mgt_rdv_owner_pid = 0;
static char mgt_rdv_socket_path[sizeof(((struct sockaddr_un *)0)->sun_path)];
static uint8_t mgt_rdv_self_uuid[16];
static const uint8_t mgt_rdv_game_uuid[16] = { MGT_SUPPORTED_GAME_UUID_BYTES };

#if defined(MGT_MAILBOX_CONTROL_ON_LISTENER)
static int mgtRdvReadFileSliceUuid(int fd, uint64_t offset, uint64_t slice_size,
                                   uint32_t cputype, uint32_t filetype, uint8_t out_uuid[16]) {
    uint32_t header[8];
    if (slice_size < sizeof(header) || pread(fd, header, sizeof(header), (off_t)offset) != (ssize_t)sizeof(header))
        return 0;
    if (header[0] != UINT32_C(0xfeedfacf) || header[1] != cputype || header[3] != filetype
        || header[5] > 65536 || header[5] > slice_size - sizeof(header) || header[4] > header[5] / 8)
        return 0;
    uint64_t cursor = offset + sizeof(header);
    uint64_t end = cursor + header[5];
    for (uint32_t index = 0; index < header[4]; ++index) {
        uint32_t command[2];
        if (cursor > end || end - cursor < sizeof(command)
            || pread(fd, command, sizeof(command), (off_t)cursor) != (ssize_t)sizeof(command)
            || command[1] < sizeof(command) || command[1] > end - cursor)
            return 0;
        if (command[0] == UINT32_C(0x1b)) {
            return command[1] == sizeof(command) + 16
                && pread(fd, out_uuid, 16, (off_t)(cursor + sizeof(command))) == 16;
        }
        cursor += command[1];
    }
    return 0;
}

__attribute__((unused)) static int mgtRdvReadFileUuid(const char *path, uint32_t cputype, uint32_t filetype,
                                                      uint8_t out_uuid[16]) {
    if (path == NULL || path[0] != '/') return 0;
    int fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return 0;
    struct stat st;
    int ok = 0;
    uint32_t fat[2];
    if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_size >= 8
        && pread(fd, fat, sizeof(fat), 0) == (ssize_t)sizeof(fat)) {
        uint32_t be_magic = OSSwapBigToHostInt32(fat[0]);
        uint32_t nfat = OSSwapBigToHostInt32(fat[1]);
        uint64_t file_size = (uint64_t)st.st_size;
        if (be_magic == UINT32_C(0xcafebabe) || be_magic == UINT32_C(0xcafebabf)) {
            size_t entry_size = be_magic == UINT32_C(0xcafebabe) ? 20u : 32u;
            if (nfat > 0 && nfat <= 16 && 8u + (uint64_t)nfat * entry_size <= file_size) {
                for (uint32_t i = 0; i < nfat; ++i) {
                    off_t pos = (off_t)(8u + (uint64_t)i * entry_size);
                    if (entry_size == 20u) {
                        uint32_t row[5];
                        if (pread(fd, row, sizeof(row), pos) != (ssize_t)sizeof(row)) break;
                        if (OSSwapBigToHostInt32(row[0]) == cputype) {
                            uint64_t slice_off = OSSwapBigToHostInt32(row[2]);
                            uint64_t slice_sz = OSSwapBigToHostInt32(row[3]);
                            if (slice_off <= file_size && slice_sz <= file_size - slice_off)
                                ok = mgtRdvReadFileSliceUuid(fd, slice_off, slice_sz, cputype, filetype, out_uuid);
                            break;
                        }
                    } else {
                        uint32_t head[2];
                        uint64_t span[2];
                        if (pread(fd, head, sizeof(head), pos) != (ssize_t)sizeof(head)
                            || pread(fd, span, sizeof(span), pos + 8) != (ssize_t)sizeof(span)) break;
                        if (OSSwapBigToHostInt32(head[0]) == cputype) {
                            uint64_t slice_off = OSSwapBigToHostInt64(span[0]);
                            uint64_t slice_sz = OSSwapBigToHostInt64(span[1]);
                            if (slice_off <= file_size && slice_sz <= file_size - slice_off)
                                ok = mgtRdvReadFileSliceUuid(fd, slice_off, slice_sz, cputype, filetype, out_uuid);
                            break;
                        }
                    }
                }
            }
        } else {
            ok = mgtRdvReadFileSliceUuid(fd, 0, file_size, cputype, filetype, out_uuid);
        }
    }
    close(fd);
    return ok;
}

#endif

static int mgtRdvReadImageUuid(uintptr_t base, uint8_t out_uuid[16]) {
    uint32_t header[8];
    if (base == 0 || !readSelf(base, header, sizeof(header)) || header[0] != UINT32_C(0xfeedfacf)
        || header[5] > 65536 || header[4] > header[5] / 8)
        return 0;
    uintptr_t cursor = base + sizeof(header), end = cursor + header[5];
    for (uint32_t index = 0; index < header[4]; ++index) {
        uint32_t command[2];
        if (cursor > end || end - cursor < sizeof(command)
            || !readSelf(cursor, command, sizeof(command))
            || command[1] < sizeof(command) || command[1] > end - cursor)
            return 0;
        if (command[0] == UINT32_C(0x1b)) {
            return command[1] == sizeof(command) + 16
                && readSelf(cursor + sizeof(command), out_uuid, 16);
        }
        cursor += command[1];
    }
    return 0;
}

static int mgtRdvEnsureUuids(void) {
    Dl_info info;
    if (!dladdr((const void *)&mgtRdvEnsureUuids, &info) || info.dli_fbase == NULL) return 0;
    if (!mgtRdvReadImageUuid((uintptr_t)info.dli_fbase, mgt_rdv_self_uuid)) return 0;
    return 1;
}

static void mgtRdvAtExit(void) {
    if (getpid() == mgt_rdv_owner_pid && mgt_rdv_socket_path[0] != 0) unlink(mgt_rdv_socket_path);
}

static void mgtRdvCloseFds(int fd0, int fd1) {
    if (fd0 >= 0) close(fd0);
    if (fd1 >= 0) close(fd1);
}

#if defined(MGT_MAILBOX_HAS_CONTROL)
static int mgtRdvReadExact(int fd, void *buffer, size_t size) {
    uint8_t *cursor = buffer;
    size_t received = 0;
    while (received < size) {
        ssize_t n = recv(fd, cursor + received, size - received, 0);
        if (n > 0) {
            received += (size_t)n;
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            return 0;
        }
    }
    return 1;
}

#endif

static int mgtRdvWriteExact(int fd, const void *buffer, size_t size) {
    const uint8_t *cursor = buffer;
    size_t sent = 0;
    while (sent < size) {
        ssize_t n = send(fd, cursor + sent, size - sent, 0);
        if (n > 0) {
            sent += (size_t)n;
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            return 0;
        }
    }
    return 1;
}

static int mgtRdvRecvHeaderAndFds(int fd, MGTMailboxRdvRequest *req, int *fd0, int *fd1, int *nfds) {
    int fds[2] = { -1, -1 };
    int count = 0;
    size_t total = 0;
    while (total < sizeof(*req)) {
        struct iovec iov = { (uint8_t *)req + total, sizeof(*req) - total };
        union {
            char bytes[CMSG_SPACE(sizeof(fds))];
            struct cmsghdr alignment;
        } control;
        struct msghdr msg = {
            .msg_iov = &iov, .msg_iovlen = 1,
            .msg_control = control.bytes, .msg_controllen = sizeof(control.bytes),
        };
        ssize_t received = recvmsg(fd, &msg, 0);
        if (received < 0 && errno == EINTR) continue;
        if (received <= 0) break;
        int invalid = (msg.msg_flags & MSG_CTRUNC) != 0;
        for (struct cmsghdr *cm = CMSG_FIRSTHDR(&msg); cm != NULL; cm = CMSG_NXTHDR(&msg, cm)) {
            if (cm->cmsg_len < CMSG_LEN(0) || cm->cmsg_level != SOL_SOCKET || cm->cmsg_type != SCM_RIGHTS)
                continue;
            size_t incoming_count = (cm->cmsg_len - CMSG_LEN(0)) / sizeof(int);
            const int *incoming = (const int *)CMSG_DATA(cm);
            for (size_t i = 0; i < incoming_count; ++i) {
                if (count == 2 || fcntl(incoming[i], F_SETFD, FD_CLOEXEC) < 0) {
                    close(incoming[i]);
                    invalid = 1;
                } else {
                    fds[count++] = incoming[i];
                }
            }
        }
        if (invalid) break;
        total += (size_t)received;
    }
    if (total != sizeof(*req)) {
        mgtRdvCloseFds(fds[0], fds[1]);
        return 0;
    }
    *fd0 = fds[0];
    *fd1 = fds[1];
    *nfds = count;
    return 1;
}

static void mgtRdvSendReply(int client_fd, int32_t status, uint32_t value, double speed, const char *diagnostic) {
    MGTMailboxRdvResponse response;
    memset(&response, 0, sizeof(response));
    response.magic = MGT_RDV_MAGIC;
    response.version = MGT_RDV_VERSION;
    response.status = status;
    if (mgtMailboxIsReady()) response.flags |= MGT_RDV_RESP_READY;
    if (process_tainted) response.flags |= MGT_RDV_RESP_TAINTED;
    response.u32_value = value;
    response.f64_value = speed;
    memcpy(response.dylib_uuid, mgt_rdv_self_uuid, sizeof(response.dylib_uuid));
    memcpy(response.game_uuid, mgt_rdv_game_uuid, sizeof(response.game_uuid));
    size_t diag_len = diagnostic != NULL ? strnlen(diagnostic, MGT_RDV_MAX_DIAG - 1) : 0;
    response.diag_len = (uint32_t)diag_len;
    if (mgtRdvWriteExact(client_fd, &response, sizeof(response)) && diag_len > 0) {
        (void)mgtRdvWriteExact(client_fd, diagnostic, diag_len);
    }
}

#if defined(MGT_MAILBOX_HAS_CONTROL)
static int mgtRdvExecuteControl(uint32_t peer_pid, uint64_t hi, uint64_t lo, uint32_t subop,
                                const uint8_t *payload, uint32_t payload_len, uint32_t *u32_out,
                                double *f64_out, char *diag, size_t diag_size) {
#if defined(MGT_MAILBOX_CONTROL_ON_LISTENER)
    int control_locked __attribute__((cleanup(mgtMailboxUnlockControl))) =
        pthread_mutex_trylock(&mgt_mailbox_control_lock) == 0;
    if (!control_locked)
        return failure(diag, diag_size, MGT_RDV_WAITING, "Game mailbox owns the current control boundary");
#endif
    /* Ownership is sampled while the main thread owns the lease (Hades I)
     * or under the lock held across install, command completion and control. */
    MGTMailboxSlot *slot = active_lease.slot;
    if (slot == NULL || peer_pid != mgt_rdv_control_owner_pid || peer_pid != slot->producer_pid
        || hi != active_lease.hi || lo != active_lease.lo
        || mgt_mailbox_validate(slot, hi, lo) != MGT_MAILBOX_OK) {
        return failure(diag, diag_size, MGT_RDV_UNAUTHORIZED,
                       "Control request does not belong to the active mailbox lease");
    }
    uint32_t lease_flags = mgt_mailbox_flags(slot);
    if (lease_flags & MGT_MAILBOX_POISONED_FLAG)
        atomic_store_explicit(&process_tainted, 1, memory_order_release);
    if (lease_flags & MGT_MAILBOX_CLOSED_FLAG) {
        int status = (lease_flags & MGT_MAILBOX_POISONED_FLAG)
                         ? INSTALL_RESTART_REQUIRED : MGT_RDV_UNAUTHORIZED;
        return failure(diag, diag_size, status, "Control request belongs to a closed mailbox lease");
    }
    return mgtMailboxRendezvousControl(subop, 0, payload, payload_len, u32_out, f64_out, diag, diag_size);
}
#endif

static void mgtRdvDrainMainThread(void) {
    pthread_mutex_lock(&mgt_rdv_work_lock);
    if (mgt_rdv_work.state != MGT_RDV_WORK_QUEUED) {
        atomic_store_explicit(&mgt_rdv_pending, 0, memory_order_release);
        pthread_mutex_unlock(&mgt_rdv_work_lock);
        return;
    }
    mgt_rdv_work.state = MGT_RDV_WORK_RUNNING;
    atomic_store_explicit(&mgt_rdv_pending, 0, memory_order_release);
    pthread_mutex_unlock(&mgt_rdv_work_lock);

    MGTRdvMainWork *work = &mgt_rdv_work;
#if defined(MGT_MAILBOX_HAS_CONTROL) && !defined(MGT_MAILBOX_CONTROL_ON_LISTENER)
    if (work->opcode == MGT_RDV_CONTROL) {
        work->status = mgtRdvExecuteControl(
            work->peer_pid, work->hi, work->lo, work->subop, work->payload, work->payload_len,
            &work->u32_value, &work->f64_value, work->diag, sizeof(work->diag));
    } else
#endif
    {
        work->status = mgtMailboxRendezvousInstallSlot(
            work->slot_fd, work->wake_fd, work->hi, work->lo, work->peer_pid, work->diag, sizeof(work->diag));
    }

    pthread_mutex_lock(&mgt_rdv_work_lock);
    mgt_rdv_work.state = MGT_RDV_WORK_DONE;
    pthread_cond_signal(&mgt_rdv_work_done);
    pthread_mutex_unlock(&mgt_rdv_work_lock);
}

static int mgtRdvSubmitMainThread(const MGTMailboxRdvRequest *request, uint32_t peer_pid,
                                  int slot_fd, int wake_fd, const uint8_t *payload,
                                  uint32_t *u32_out, double *f64_out, char *diag_out, size_t diag_cap) {
    pthread_mutex_lock(&mgt_rdv_work_lock);
    mgt_rdv_work = (MGTRdvMainWork){
        .state = MGT_RDV_WORK_QUEUED,
        .peer_pid = peer_pid,
        .hi = request->hi, .lo = request->lo,
        .slot_fd = slot_fd, .wake_fd = wake_fd,
#if defined(MGT_MAILBOX_HAS_CONTROL) && !defined(MGT_MAILBOX_CONTROL_ON_LISTENER)
        .opcode = request->opcode, .subop = request->subop, .payload_len = request->payload_len,
#endif
    };
#if defined(MGT_MAILBOX_HAS_CONTROL) && !defined(MGT_MAILBOX_CONTROL_ON_LISTENER)
    if (request->payload_len != 0) memcpy(mgt_rdv_work.payload, payload, request->payload_len);
#else
    (void)payload;
    (void)u32_out;
    (void)f64_out;
#endif
    atomic_store_explicit(&mgt_rdv_pending, 1, memory_order_release);

    struct timespec deadline;
    clock_gettime(CLOCK_REALTIME, &deadline);
    deadline.tv_sec += 2;

    while (mgt_rdv_work.state == MGT_RDV_WORK_QUEUED) {
        if (pthread_cond_timedwait(&mgt_rdv_work_done, &mgt_rdv_work_lock, &deadline) == ETIMEDOUT
            && mgt_rdv_work.state == MGT_RDV_WORK_QUEUED) {
            atomic_store_explicit(&mgt_rdv_pending, 0, memory_order_release);
            mgt_rdv_work.state = MGT_RDV_WORK_NONE;
            pthread_mutex_unlock(&mgt_rdv_work_lock);
            mgtRdvCloseFds(slot_fd, wake_fd);
            snprintf(diag_out, diag_cap, "Game main thread did not reach an update frame before timeout");
            return MGT_RDV_WAITING;
        }
    }
    /* Only QUEUED work can time out here. The main thread owns this storage
     * through DONE, even if the client's socket deadline has expired. */
    while (mgt_rdv_work.state == MGT_RDV_WORK_RUNNING)
        pthread_cond_wait(&mgt_rdv_work_done, &mgt_rdv_work_lock);

    int status = mgt_rdv_work.status;
#if defined(MGT_MAILBOX_HAS_CONTROL) && !defined(MGT_MAILBOX_CONTROL_ON_LISTENER)
    if (u32_out != NULL) *u32_out = mgt_rdv_work.u32_value;
    if (f64_out != NULL) *f64_out = mgt_rdv_work.f64_value;
#endif
    snprintf(diag_out, diag_cap, "%s", mgt_rdv_work.diag);
    mgt_rdv_work.state = MGT_RDV_WORK_NONE;
    pthread_mutex_unlock(&mgt_rdv_work_lock);
    return status;
}

static int mgtRdvPrepareWakeSocket(int fd) {
    if (fd < 0) return 0;
    int type = 0, yes = 1;
    socklen_t type_len = sizeof(type);
    struct sockaddr_un peer;
    socklen_t peer_len = sizeof(peer);
    return getsockopt(fd, SOL_SOCKET, SO_TYPE, &type, &type_len) == 0 && type == SOCK_DGRAM
        && getpeername(fd, (struct sockaddr *)&peer, &peer_len) == 0 && peer.sun_family == AF_UNIX
        && setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes)) == 0;
}

static void mgtRdvHandleClient(int client_fd) {
    int yes = 1;
    (void)setsockopt(client_fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes));
    struct timeval io_timeout = { 1, 0 };
    (void)setsockopt(client_fd, SOL_SOCKET, SO_RCVTIMEO, &io_timeout, sizeof(io_timeout));
    (void)setsockopt(client_fd, SOL_SOCKET, SO_SNDTIMEO, &io_timeout, sizeof(io_timeout));

    uid_t peer_uid = (uid_t)-1;
    gid_t peer_gid = (gid_t)-1;
    pid_t peer_pid = 0;
    socklen_t peer_pid_len = (socklen_t)sizeof(peer_pid);
    if (getpeereid(client_fd, &peer_uid, &peer_gid) != 0 || peer_uid != getuid()
        || getsockopt(client_fd, SOL_LOCAL, LOCAL_PEERPID, &peer_pid, &peer_pid_len) != 0
        || peer_pid <= 0 || peer_pid == getpid()) {
        return;
    }

    MGTMailboxRdvRequest req;
    int fd0 = -1, fd1 = -1, nfds = 0;
    if (!mgtRdvRecvHeaderAndFds(client_fd, &req, &fd0, &fd1, &nfds)) return;
    if (req.magic != MGT_RDV_MAGIC || req.version != MGT_RDV_VERSION
        || req.reserved || req.payload_len > MGT_RDV_MAX_PAYLOAD
        || (req.opcode != MGT_RDV_CONTROL && (req.subop || req.payload_len))) {
        mgtRdvCloseFds(fd0, fd1);
        mgtRdvSendReply(client_fd, MGT_RDV_FAILURE, 0, 0.0, "Invalid rendezvous request header");
        return;
    }
    if (memcmp(req.dylib_uuid, mgt_rdv_self_uuid, 16) != 0
        || memcmp(req.game_uuid, mgt_rdv_game_uuid, 16) != 0) {
        mgtRdvCloseFds(fd0, fd1);
        mgtRdvSendReply(client_fd, MGT_RDV_MISMATCH, 0, 0.0,
                        "Packaged helper or supported game UUID does not match loaded target");
        return;
    }
    if (req.opcode == MGT_RDV_PING && nfds == 0) {
        mgtRdvSendReply(client_fd, MGT_RDV_OK, (uint32_t)getpid(), 0.0, NULL);
        return;
    }
    if (req.opcode == MGT_RDV_INSTALL_SLOT) {
        if ((nfds != 1 && nfds != 2) || fd0 < 0 || (req.hi == 0 && req.lo == 0)
            || (nfds == 2 && !mgtRdvPrepareWakeSocket(fd1))) {
            mgtRdvCloseFds(fd0, fd1);
            mgtRdvSendReply(client_fd, MGT_RDV_FAILURE, 0, 0.0, "Slot installation requires a valid descriptor and lease");
            return;
        }
        char diag[MGT_RDV_MAX_DIAG];
        int status = mgtRdvSubmitMainThread(&req, (uint32_t)peer_pid, fd0, fd1, NULL, NULL, NULL, diag, sizeof(diag));
        mgtRdvSendReply(client_fd, status, 0, 0.0, diag);
        return;
    }
    mgtRdvCloseFds(fd0, fd1);
#if defined(MGT_MAILBOX_HAS_CONTROL)
    if (req.opcode == MGT_RDV_CONTROL && nfds == 0) {
        uint8_t payload[MGT_RDV_MAX_PAYLOAD];
        if (req.payload_len != 0 && !mgtRdvReadExact(client_fd, payload, req.payload_len)) return;
        char diag[MGT_RDV_MAX_DIAG] = {0};
        uint32_t value = 0;
        double speed = 0.0;
#if defined(MGT_MAILBOX_CONTROL_ON_LISTENER)
        int status = mgtRdvExecuteControl((uint32_t)peer_pid, req.hi, req.lo, req.subop, payload,
                                          req.payload_len, &value, &speed, diag, sizeof(diag));
#else
        int status = mgtRdvSubmitMainThread(&req, (uint32_t)peer_pid, -1, -1, payload,
                                            &value, &speed, diag, sizeof(diag));
#endif
        mgtRdvSendReply(client_fd, status, value, speed, diag);
        return;
    }
#endif
    mgtRdvSendReply(client_fd, MGT_RDV_UNSUPPORTED, 0, 0.0, "Unknown rendezvous opcode");
}

static void *mgtRdvListenerLoop(void *argument) {
    int listen_fd = (int)(intptr_t)argument;
    for (;;) {
        int client_fd = accept(listen_fd, NULL, NULL);
        if (client_fd < 0) {
            if (errno == EINTR || errno == EAGAIN || errno == ECONNABORTED) continue;
            break;
        }
        fcntl(client_fd, F_SETFD, FD_CLOEXEC);
        mgtRdvHandleClient(client_fd);
        close(client_fd);
    }
    close(listen_fd);
    return NULL;
}

enum { MGT_RDV_START_UNAVAILABLE = -3 };

static int mgtRdvStart(const char *socket_path, char *output, size_t capacity) {
    if (!pthread_main_np() || socket_path == NULL || socket_path[0] != '/')
        return failure(output, capacity, INSTALL_FAILURE, "Rendezvous requires main-thread setup and an absolute path");
    if (mgt_rdv_socket_path[0] != 0) {
        if (strcmp(mgt_rdv_socket_path, socket_path) == 0) return 0;
        return failure(output, capacity, MGT_RDV_START_UNAVAILABLE, "Rendezvous listener is already active at another path");
    }
    struct sockaddr_un address = { .sun_family = AF_UNIX };
    size_t path_len = strnlen(socket_path, sizeof(address.sun_path));
    if (path_len == sizeof(address.sun_path))
        return failure(output, capacity, MGT_RDV_START_UNAVAILABLE, "Rendezvous socket path exceeds sun_path limit");
    const char *slash = strrchr(socket_path, '/');
    if (slash == socket_path)
        return failure(output, capacity, MGT_RDV_START_UNAVAILABLE, "Rendezvous socket must reside in a private directory");
    char dir_path[sizeof(address.sun_path)];
    size_t dir_len = (size_t)(slash - socket_path);
    memcpy(dir_path, socket_path, dir_len);
    dir_path[dir_len] = 0;

    struct stat metadata;
    if (lstat(dir_path, &metadata) != 0 || !S_ISDIR(metadata.st_mode)
        || metadata.st_uid != getuid() || (metadata.st_mode & 0077) != 0)
        return failure(output, capacity, MGT_RDV_START_UNAVAILABLE, "Rendezvous directory ownership or mode is unsafe");
    if (!mgtRdvEnsureUuids())
        return failure(output, capacity, INSTALL_FAILURE, "Cannot inspect mailbox dylib UUID for rendezvous");
    if (lstat(socket_path, &metadata) == 0
        && (!S_ISSOCK(metadata.st_mode) || metadata.st_uid != getuid() || unlink(socket_path) != 0))
        return failure(output, capacity, MGT_RDV_START_UNAVAILABLE, "Cannot replace existing rendezvous path");
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0)
        return failure(output, capacity, MGT_RDV_START_UNAVAILABLE, "Cannot create rendezvous socket");
    memcpy(address.sun_path, socket_path, path_len);
    int bound = fcntl(fd, F_SETFD, FD_CLOEXEC) == 0
        && bind(fd, (const struct sockaddr *)&address, sizeof(address)) == 0;
    if (!bound || chmod(socket_path, 0600) != 0 || listen(fd, 8) != 0) {
        close(fd);
        if (bound) unlink(socket_path);
        return failure(output, capacity, MGT_RDV_START_UNAVAILABLE, "Cannot open rendezvous socket");
    }
    pthread_t listener_thread;
    if (pthread_create(&listener_thread, NULL, mgtRdvListenerLoop, (void *)(intptr_t)fd) != 0) {
        close(fd);
        unlink(socket_path);
        return failure(output, capacity, MGT_RDV_START_UNAVAILABLE, "Cannot start rendezvous listener thread");
    }
    pthread_detach(listener_thread);
    memcpy(mgt_rdv_socket_path, socket_path, path_len + 1);
    mgt_rdv_owner_pid = getpid();
    atexit(mgtRdvAtExit);
    return 0;
}

#endif
#endif
