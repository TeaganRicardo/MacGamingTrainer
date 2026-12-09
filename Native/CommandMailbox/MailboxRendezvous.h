/* Private per-process local rendezvous for warm reconnect and direct control.
 *
 * Included by MailboxConsumer.h when MGT_MAILBOX_RENDEZVOUS_ENABLED is defined
 * on Apple targets. Core owns the AF_UNIX listener, peer UID/PID checks,
 * Mach-O self-UUID verification, SCM_RIGHTS slot/wake fd transfer, and the
 * listener <-> MainThread handoff. Modules supply image verification, ready
 * checks, slot installation, and optional native control handlers. */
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
#define MGT_RDV_MAX_PAYLOAD 4096u
#define MGT_RDV_MAX_DIAG 1024u

enum {
    MGT_RDV_PING = 1u,
    MGT_RDV_INSTALL_SLOT = 2u,
    MGT_RDV_CONTROL = 3u
};

enum {
    MGT_RDV_FLAG_MAIN_THREAD = 1u << 0
};

enum {
    MGT_RDV_OK = 0,
    MGT_RDV_FAILURE = MGT_MAILBOX_INSTALL_FAILURE,
    MGT_RDV_RESTART_REQUIRED = MGT_MAILBOX_INSTALL_RESTART_REQUIRED,
    MGT_RDV_WAITING = -3,
    MGT_RDV_MISMATCH = -4,
    MGT_RDV_UNSUPPORTED = -5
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
    uint32_t flags;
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
    uint32_t opcode;
    uint32_t subop;
    uint32_t flags;
    uint32_t payload_len;
    uint32_t peer_pid;
    uint64_t hi;
    uint64_t lo;
    int fd0;
    int fd1;
    uint8_t payload[MGT_RDV_MAX_PAYLOAD];
    int32_t status;
    uint32_t u32_value;
    double f64_value;
    char diag[MGT_RDV_MAX_DIAG];
} MGTRdvMainWork;

static pthread_mutex_t mgt_rdv_state_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t mgt_rdv_work_lock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t mgt_rdv_work_done = PTHREAD_COND_INITIALIZER;
static MGTRdvMainWork mgt_rdv_work;
static _Atomic int mgt_rdv_listen_fd = -1;
static pid_t mgt_rdv_owner_pid = 0;
static int mgt_rdv_atexit_registered = 0;
static char mgt_rdv_socket_path[sizeof(((struct sockaddr_un *)0)->sun_path)];
static uint8_t mgt_rdv_self_uuid[16];
static uint8_t mgt_rdv_game_uuid[16];
static int mgt_rdv_uuids_cached = 0;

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
    if (mgt_rdv_uuids_cached) return 1;
    Dl_info info;
    if (!dladdr((const void *)&mgtRdvEnsureUuids, &info) || info.dli_fbase == NULL) return 0;
    if (!mgtRdvReadImageUuid((uintptr_t)info.dli_fbase, mgt_rdv_self_uuid)) return 0;
    mgtMailboxExpectedGameUuid(mgt_rdv_game_uuid);
    mgt_rdv_uuids_cached = 1;
    return 1;
}

static void mgtRdvAtExit(void) {
    if (getpid() == mgt_rdv_owner_pid && mgt_rdv_socket_path[0] != 0) unlink(mgt_rdv_socket_path);
}

static void mgtRdvCloseFds(int fd0, int fd1) {
    if (fd0 >= 0) close(fd0);
    if (fd1 >= 0) close(fd1);
}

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
    *fd0 = -1;
    *fd1 = -1;
    *nfds = 0;
    uint8_t *dest = (uint8_t *)req;
    size_t total = 0;
    int collected_cmsg = 0;
    while (total < sizeof(*req)) {
        struct iovec iov = { dest + total, sizeof(*req) - total };
        union {
            char buf[CMSG_SPACE(sizeof(int) * 4)];
            struct cmsghdr align;
        } control;
        memset(&control, 0, sizeof(control));
        struct msghdr msg;
        memset(&msg, 0, sizeof(msg));
        msg.msg_iov = &iov;
        msg.msg_iovlen = 1;
        if (!collected_cmsg) {
            msg.msg_control = control.buf;
            msg.msg_controllen = sizeof(control.buf);
        }
        ssize_t n = recvmsg(fd, &msg, 0);
        if (n < 0) {
            if (errno == EINTR) continue;
            mgtRdvCloseFds(*fd0, *fd1);
            *fd0 = *fd1 = -1;
            return 0;
        }
        if (n == 0) {
            mgtRdvCloseFds(*fd0, *fd1);
            *fd0 = *fd1 = -1;
            return 0;
        }
        total += (size_t)n;
        if (!collected_cmsg && msg.msg_controllen > 0) {
            collected_cmsg = 1;
            if (msg.msg_flags & MSG_CTRUNC) {
                for (struct cmsghdr *cm = CMSG_FIRSTHDR(&msg); cm != NULL; cm = CMSG_NXTHDR(&msg, cm)) {
                    if (cm->cmsg_len < CMSG_LEN(0)) continue;
                    if (cm->cmsg_level == SOL_SOCKET && cm->cmsg_type == SCM_RIGHTS) {
                        size_t count = (cm->cmsg_len - CMSG_LEN(0)) / sizeof(int);
                        const int *incoming = (const int *)CMSG_DATA(cm);
                        for (size_t i = 0; i < count; ++i) {
                            if (incoming[i] >= 0) close(incoming[i]);
                        }
                    }
                }
                mgtRdvCloseFds(*fd0, *fd1);
                *fd0 = *fd1 = -1;
                return 0;
            }
            for (struct cmsghdr *cm = CMSG_FIRSTHDR(&msg); cm != NULL; cm = CMSG_NXTHDR(&msg, cm)) {
                if (cm->cmsg_len < CMSG_LEN(0)) continue;
                if (cm->cmsg_level == SOL_SOCKET && cm->cmsg_type == SCM_RIGHTS) {
                    size_t count = (cm->cmsg_len - CMSG_LEN(0)) / sizeof(int);
                    const int *incoming = (const int *)CMSG_DATA(cm);
                    if (count > 2 || (size_t)(*nfds) + count > 2) {
                        for (size_t i = 0; i < count; ++i) {
                            if (incoming[i] >= 0) close(incoming[i]);
                        }
                        mgtRdvCloseFds(*fd0, *fd1);
                        *fd0 = *fd1 = -1;
                        return 0;
                    }
                    for (size_t i = 0; i < count; ++i) {
                        int received_fd = incoming[i];
                        if (received_fd >= 0) fcntl(received_fd, F_SETFD, FD_CLOEXEC);
                        if (*nfds == 0) *fd0 = received_fd;
                        else *fd1 = received_fd;
                        ++(*nfds);
                    }
                }
            }
        }
    }
    return 1;
}

static uint32_t mgtRdvResponseFlags(void) {
    uint32_t flags = 0;
    if (mgtMailboxIsReady()) flags |= MGT_RDV_RESP_READY;
    if (atomic_load_explicit(&process_tainted, memory_order_acquire) != 0) flags |= MGT_RDV_RESP_TAINTED;
    return flags;
}

static void mgtRdvSendReply(int client_fd, int32_t status, uint32_t u32_value, double f64_value,
                            const char *diagnostic) {
    MGTMailboxRdvResponse response;
    memset(&response, 0, sizeof(response));
    response.magic = MGT_RDV_MAGIC;
    response.version = MGT_RDV_VERSION;
    response.status = status;
    response.flags = mgtRdvResponseFlags();
    response.u32_value = u32_value;
    response.f64_value = f64_value;
    if (mgt_rdv_uuids_cached) {
        memcpy(response.dylib_uuid, mgt_rdv_self_uuid, sizeof(response.dylib_uuid));
        memcpy(response.game_uuid, mgt_rdv_game_uuid, sizeof(response.game_uuid));
    }
    size_t diag_len = diagnostic != NULL ? strnlen(diagnostic, MGT_RDV_MAX_DIAG - 1) : 0;
    response.diag_len = (uint32_t)diag_len;
    if (mgtRdvWriteExact(client_fd, &response, sizeof(response)) && diag_len > 0) {
        (void)mgtRdvWriteExact(client_fd, diagnostic, diag_len);
    }
}

static void mgtRdvExecuteWork(MGTRdvMainWork *work) {
    work->diag[0] = 0;
    work->u32_value = 0;
    work->f64_value = 0.0;
    if (work->opcode == MGT_RDV_INSTALL_SLOT) {
        int slot_fd = work->fd0;
        int wake_fd = work->fd1;
        work->fd0 = -1;
        work->fd1 = -1;
        work->status = mgtMailboxRendezvousInstallSlot(
            slot_fd, wake_fd, work->hi, work->lo, work->peer_pid, work->diag, sizeof(work->diag));
        return;
    }
#if defined(MGT_MAILBOX_HAS_CONTROL)
    if (work->opcode == MGT_RDV_CONTROL) {
        work->status = mgtMailboxRendezvousControl(
            work->subop, work->flags, work->payload, work->payload_len,
            &work->u32_value, &work->f64_value, work->diag, sizeof(work->diag));
        return;
    }
#endif
    work->status = MGT_RDV_UNSUPPORTED;
    snprintf(work->diag, sizeof(work->diag), "Unsupported rendezvous opcode");
}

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

    mgtRdvExecuteWork(&mgt_rdv_work);

    pthread_mutex_lock(&mgt_rdv_work_lock);
    mgt_rdv_work.state = MGT_RDV_WORK_DONE;
    pthread_cond_signal(&mgt_rdv_work_done);
    pthread_mutex_unlock(&mgt_rdv_work_lock);
}

static int mgtRdvSubmitMainThread(uint32_t opcode, uint32_t subop, uint32_t flags,
                                  uint64_t hi, uint64_t lo, uint32_t peer_pid,
                                  int fd0, int fd1, const uint8_t *payload, uint32_t payload_len,
                                  uint32_t *u32_out, double *f64_out, char *diag_out, size_t diag_cap) {
    pthread_mutex_lock(&mgt_rdv_work_lock);
    while (mgt_rdv_work.state != MGT_RDV_WORK_NONE) {
        pthread_cond_wait(&mgt_rdv_work_done, &mgt_rdv_work_lock);
    }
    memset(&mgt_rdv_work, 0, sizeof(mgt_rdv_work));
    mgt_rdv_work.state = MGT_RDV_WORK_QUEUED;
    mgt_rdv_work.opcode = opcode;
    mgt_rdv_work.subop = subop;
    mgt_rdv_work.flags = flags;
    mgt_rdv_work.payload_len = payload_len;
    mgt_rdv_work.peer_pid = peer_pid;
    mgt_rdv_work.hi = hi;
    mgt_rdv_work.lo = lo;
    mgt_rdv_work.fd0 = fd0;
    mgt_rdv_work.fd1 = fd1;
    if (payload_len > 0 && payload != NULL) memcpy(mgt_rdv_work.payload, payload, payload_len);
    atomic_store_explicit(&mgt_rdv_pending, 1, memory_order_release);

    struct timespec deadline;
    clock_gettime(CLOCK_REALTIME, &deadline);
    deadline.tv_sec += 2;

    while (mgt_rdv_work.state == MGT_RDV_WORK_QUEUED || mgt_rdv_work.state == MGT_RDV_WORK_RUNNING) {
        int wait_rc = pthread_cond_timedwait(&mgt_rdv_work_done, &mgt_rdv_work_lock, &deadline);
        if (wait_rc == ETIMEDOUT) {
            if (mgt_rdv_work.state == MGT_RDV_WORK_QUEUED) {
                atomic_store_explicit(&mgt_rdv_pending, 0, memory_order_release);
                int c0 = mgt_rdv_work.fd0;
                int c1 = mgt_rdv_work.fd1;
                mgt_rdv_work.fd0 = -1;
                mgt_rdv_work.fd1 = -1;
                mgt_rdv_work.state = MGT_RDV_WORK_NONE;
                pthread_mutex_unlock(&mgt_rdv_work_lock);
                mgtRdvCloseFds(c0, c1);
                snprintf(diag_out, diag_cap, "Game main thread did not reach an update frame before timeout");
                return MGT_RDV_WAITING;
            }
            while (mgt_rdv_work.state == MGT_RDV_WORK_RUNNING) {
                pthread_cond_wait(&mgt_rdv_work_done, &mgt_rdv_work_lock);
            }
        }
    }

    int status = mgt_rdv_work.status;
    *u32_out = mgt_rdv_work.u32_value;
    *f64_out = mgt_rdv_work.f64_value;
    snprintf(diag_out, diag_cap, "%s", mgt_rdv_work.diag);
    mgt_rdv_work.state = MGT_RDV_WORK_NONE;
    pthread_mutex_unlock(&mgt_rdv_work_lock);
    return status;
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
    if (req.magic != MGT_RDV_MAGIC || req.version != MGT_RDV_VERSION || req.payload_len > MGT_RDV_MAX_PAYLOAD) {
        mgtRdvCloseFds(fd0, fd1);
        mgtRdvSendReply(client_fd, MGT_RDV_FAILURE, 0, 0.0, "Invalid rendezvous request header");
        return;
    }
    uint8_t payload[MGT_RDV_MAX_PAYLOAD];
    if (req.payload_len > 0 && !mgtRdvReadExact(client_fd, payload, req.payload_len)) {
        mgtRdvCloseFds(fd0, fd1);
        return;
    }
    if (!mgtRdvEnsureUuids()) {
        mgtRdvCloseFds(fd0, fd1);
        mgtRdvSendReply(client_fd, MGT_RDV_FAILURE, 0, 0.0, "Native rendezvous image identity unavailable");
        return;
    }
    if (memcmp(req.dylib_uuid, mgt_rdv_self_uuid, 16) != 0
        || memcmp(req.game_uuid, mgt_rdv_game_uuid, 16) != 0) {
        mgtRdvCloseFds(fd0, fd1);
        mgtRdvSendReply(client_fd, MGT_RDV_MISMATCH, 0, 0.0,
                        "Packaged helper or supported game UUID does not match loaded target");
        return;
    }

    char diag[MGT_RDV_MAX_DIAG];
    diag[0] = 0;
    uint32_t u32_out = 0;
    double f64_out = 0.0;
    int32_t status = MGT_RDV_FAILURE;

    if (req.opcode == MGT_RDV_PING) {
        mgtRdvCloseFds(fd0, fd1);
        mgtRdvSendReply(client_fd, MGT_RDV_OK, (uint32_t)getpid(), 0.0, NULL);
        return;
    }
    if (req.opcode == MGT_RDV_INSTALL_SLOT) {
        if ((nfds != 1 && nfds != 2) || fd0 < 0 || (req.hi == 0 && req.lo == 0)) {
            mgtRdvCloseFds(fd0, fd1);
            mgtRdvSendReply(client_fd, MGT_RDV_FAILURE, 0, 0.0, "Slot installation requires valid fd and lease");
            return;
        }
        if (fd1 >= 0) {
            int wake_flags = fcntl(fd1, F_GETFL, 0);
            if (wake_flags >= 0) (void)fcntl(fd1, F_SETFL, wake_flags | O_NONBLOCK);
        }
        status = mgtRdvSubmitMainThread(req.opcode, req.subop, req.flags, req.hi, req.lo,
                                        (uint32_t)peer_pid, fd0, fd1, NULL, 0,
                                        &u32_out, &f64_out, diag, sizeof(diag));
        mgtRdvSendReply(client_fd, status, u32_out, f64_out, diag);
        return;
    }
    if (req.opcode == MGT_RDV_CONTROL) {
        mgtRdvCloseFds(fd0, fd1);
#if defined(MGT_MAILBOX_HAS_CONTROL)
        if (req.flags & MGT_RDV_FLAG_MAIN_THREAD) {
            status = mgtRdvSubmitMainThread(req.opcode, req.subop, req.flags, req.hi, req.lo,
                                            (uint32_t)peer_pid, -1, -1, payload, req.payload_len,
                                            &u32_out, &f64_out, diag, sizeof(diag));
        } else {
            status = mgtMailboxRendezvousControl(req.subop, req.flags, payload, req.payload_len,
                                                 &u32_out, &f64_out, diag, sizeof(diag));
        }
        mgtRdvSendReply(client_fd, status, u32_out, f64_out, diag);
#else
        mgtRdvSendReply(client_fd, MGT_RDV_UNSUPPORTED, 0, 0.0, "Control operation is not supported");
#endif
        return;
    }
    mgtRdvCloseFds(fd0, fd1);
    mgtRdvSendReply(client_fd, MGT_RDV_UNSUPPORTED, 0, 0.0, "Unknown rendezvous opcode");
}

static void *mgtRdvListenerLoop(void *unused) {
    (void)unused;
    for (;;) {
        int listen_fd = atomic_load_explicit(&mgt_rdv_listen_fd, memory_order_acquire);
        if (listen_fd < 0) break;
        int client_fd = accept(listen_fd, NULL, NULL);
        if (client_fd < 0) {
            if (errno == EINTR || errno == EAGAIN || errno == ECONNABORTED) continue;
            break;
        }
        fcntl(client_fd, F_SETFD, FD_CLOEXEC);
        mgtRdvHandleClient(client_fd);
        close(client_fd);
    }
    return NULL;
}

static int mgtRdvStart(const char *socket_path, char *output, size_t capacity) {
    if (socket_path == NULL || socket_path[0] != '/')
        return failure(output, capacity, INSTALL_FAILURE, "Invalid rendezvous socket path");
    size_t path_len = strlen(socket_path);
    struct sockaddr_un address;
    if (path_len == 0 || path_len >= sizeof(address.sun_path))
        return failure(output, capacity, INSTALL_FAILURE, "Rendezvous socket path exceeds sun_path limit");
    const char *slash = strrchr(socket_path, '/');
    if (slash == NULL || slash == socket_path)
        return failure(output, capacity, INSTALL_FAILURE, "Rendezvous socket must reside in a private directory");
    char dir_path[PATH_MAX];
    size_t dir_len = (size_t)(slash - socket_path);
    if (dir_len >= sizeof(dir_path))
        return failure(output, capacity, INSTALL_FAILURE, "Rendezvous directory path too long");
    memcpy(dir_path, socket_path, dir_len);
    dir_path[dir_len] = 0;

    struct stat dir_stat;
    if (lstat(dir_path, &dir_stat) != 0 || !S_ISDIR(dir_stat.st_mode)
        || dir_stat.st_uid != getuid() || (dir_stat.st_mode & 0077) != 0)
        return failure(output, capacity, INSTALL_FAILURE, "Rendezvous directory ownership or mode is unsafe");
    if (!mgtRdvEnsureUuids())
        return failure(output, capacity, INSTALL_FAILURE, "Cannot inspect mailbox dylib UUID for rendezvous");

    pthread_mutex_lock(&mgt_rdv_state_lock);
    if (atomic_load_explicit(&mgt_rdv_listen_fd, memory_order_acquire) >= 0) {
        if (strcmp(mgt_rdv_socket_path, socket_path) == 0) {
            pthread_mutex_unlock(&mgt_rdv_state_lock);
            return 0;
        }
        pthread_mutex_unlock(&mgt_rdv_state_lock);
        return failure(output, capacity, INSTALL_FAILURE, "Rendezvous listener is already active at another path");
    }
    struct stat sock_stat;
    if (lstat(socket_path, &sock_stat) == 0) {
        if (!S_ISSOCK(sock_stat.st_mode) || sock_stat.st_uid != getuid()) {
            pthread_mutex_unlock(&mgt_rdv_state_lock);
            return failure(output, capacity, INSTALL_FAILURE, "Existing rendezvous path is not a user socket");
        }
        if (unlink(socket_path) != 0) {
            pthread_mutex_unlock(&mgt_rdv_state_lock);
            return failure(output, capacity, INSTALL_FAILURE, "Cannot replace existing rendezvous socket");
        }
    }
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) {
        pthread_mutex_unlock(&mgt_rdv_state_lock);
        return failure(output, capacity, INSTALL_FAILURE, "Cannot create rendezvous socket");
    }
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    memset(&address, 0, sizeof(address));
    address.sun_family = AF_UNIX;
    memcpy(address.sun_path, socket_path, path_len);
    if (bind(fd, (const struct sockaddr *)&address, sizeof(address)) != 0
        || chmod(socket_path, 0600) != 0
        || listen(fd, 8) != 0) {
        int saved_errno = errno;
        close(fd);
        unlink(socket_path);
        pthread_mutex_unlock(&mgt_rdv_state_lock);
        if (output != NULL && capacity != 0) {
            snprintf(output, capacity, "Cannot bind rendezvous socket (errno=%d)", saved_errno);
            output[capacity - 1] = 0;
        }
        return INSTALL_FAILURE;
    }
    memcpy(mgt_rdv_socket_path, socket_path, path_len + 1);
    mgt_rdv_owner_pid = getpid();
    atomic_store_explicit(&mgt_rdv_listen_fd, fd, memory_order_release);
    if (!mgt_rdv_atexit_registered) {
        atexit(mgtRdvAtExit);
        mgt_rdv_atexit_registered = 1;
    }
    pthread_t listener_thread;
    if (pthread_create(&listener_thread, NULL, mgtRdvListenerLoop, NULL) != 0) {
        atomic_store_explicit(&mgt_rdv_listen_fd, -1, memory_order_release);
        close(fd);
        unlink(mgt_rdv_socket_path);
        mgt_rdv_socket_path[0] = 0;
        pthread_mutex_unlock(&mgt_rdv_state_lock);
        return failure(output, capacity, INSTALL_FAILURE, "Cannot start rendezvous listener thread");
    }
    pthread_detach(listener_thread);
    pthread_mutex_unlock(&mgt_rdv_state_lock);
    return 0;
}

#endif
#endif
