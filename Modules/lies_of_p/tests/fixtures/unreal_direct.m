#import <Foundation/Foundation.h>
#include <Block.h>
#include <assert.h>
#include <spawn.h>
#include <sys/wait.h>
#include <mach-o/loader.h>
#include "SwiftClient/MailboxClient.h"
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-function"
#define MGT_LOP_DIRECT_FIXTURE 1
#include "../../native/CommandMailbox.c"
#pragma clang diagnostic pop

// Owned synthetic process. No game binary, debugger, remote thread or saved
// player is involved. The same explicit resident entry creates the real
// private rendezvous listener and schedules the actual UE task bridge.
typedef struct { struct mach_header_64 header; struct uuid_command uuid; } FixtureImage;
static FixtureImage image;
static uint32_t ue_thread;
static uint8_t ue_initialized, ue_running = 1, ue_exiting, ue_collecting;
static void *nil_engine;
static unsigned bind_calls;
static atomic_bool allow_delivery, stop_engine;
static pthread_mutex_t queue_lock = PTHREAD_MUTEX_INITIALIZER;
static bool (^pending)(void);

@interface FAppleAsyncTask : NSObject
+ (void)CreateTaskWithBlock:(bool (^)(void))task;
@end
@implementation FAppleAsyncTask
+ (void)CreateTaskWithBlock:(bool (^)(void))task {
    pthread_mutex_lock(&queue_lock);
    assert(!pending);
    pending = Block_copy(task);
    pthread_mutex_unlock(&queue_lock);
}
@end

bool fixtureLopBind(MGTUnrealImage base, LOPFunctions *bound) {
    ++bind_calls;
    if (base != (uintptr_t)&image) return false;
    *bound = (LOPFunctions){.ue = {
        .task_class = [FAppleAsyncTask class], .thread_id = &ue_thread,
        .thread_initialized = &ue_initialized, .running = &ue_running,
        .exit_requested = &ue_exiting, .collecting = &ue_collecting, .engine = &nil_engine
    }};
    return true;
}

static bool has_pending(void) {
    pthread_mutex_lock(&queue_lock);
    bool exists = pending != NULL;
    pthread_mutex_unlock(&queue_lock);
    return exists;
}

static bool deliver(void) {
    pthread_mutex_lock(&queue_lock);
    bool (^block)(void) = pending;
    pending = NULL;
    pthread_mutex_unlock(&queue_lock);
    if (!block) return false;
    assert(block());
    Block_release(block);
    return true;
}

static void *engine_thread(void *unused) {
    (void)unused;
    assert(!pthread_main_np());
    __atomic_store_n(&ue_thread, pthread_mach_thread_np(pthread_self()), __ATOMIC_RELAXED);
    __atomic_store_n(&ue_initialized, 1, __ATOMIC_RELEASE);
    while (!atomic_load(&stop_engine)) {
        if (!atomic_load(&allow_delivery) || !deliver()) usleep(1000);
    }
    return NULL;
}

static void wait_for(bool (*condition)(void)) {
    uint64_t end = mgt_mailbox_monotonic_ns() + UINT64_C(2000000000);
    while (!condition()) {
        assert(mgt_mailbox_monotonic_ns() < end);
        usleep(1000);
    }
}
static bool engine_initialized(void) { return __atomic_load_n(&ue_initialized, __ATOMIC_ACQUIRE); }
static bool ready(void) { return mgtMailboxIsReady(); }
static bool not_queued(void) { return !atomic_load(&events.queued); }

// The shared rendezvous requires a different peer PID. Launch this same
// owned fixture in a ping-only mode to verify the real authenticated socket.
extern char **environ;
static void ping_child(const char *self, const char *path, bool want_ready, bool wrong_uuid) {
    char pid[32];
    snprintf(pid,sizeof pid,"%d",getpid());
    char *args[] = {(char *)self, "--ping", (char *)path, pid, want_ready ? "ready" : "waiting", wrong_uuid ? "wrong" : "match", NULL};
    pid_t child = 0;
    assert(posix_spawn(&child, self, NULL, NULL, args, environ) == 0 && child > 0);
    int status = 0;
    assert(waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 0);
}

static int ping_mode(const char *path, int target, bool want_ready, bool wrong_uuid) {
    assert(mgtRdvEnsureUuids());
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    assert(fd >= 0);
    struct timeval timeout = {2, 0};
    assert(setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof timeout) == 0);
    assert(setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof timeout) == 0);
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    assert(strlen(path) < sizeof addr.sun_path);
    memcpy(addr.sun_path, path, strlen(path)+1);
    assert(connect(fd, (const struct sockaddr *)&addr, sizeof addr) == 0);
    MGTMailboxRdvRequest req = {.magic = MGT_RDV_MAGIC, .version = MGT_RDV_VERSION, .opcode = MGT_RDV_PING};
    memcpy(req.dylib_uuid, mgt_rdv_self_uuid, sizeof req.dylib_uuid);
    memcpy(req.game_uuid, mgt_rdv_game_uuid, sizeof req.game_uuid);
    if (wrong_uuid) req.dylib_uuid[0] ^= 1;
    assert(mgtRdvWriteExact(fd, &req, sizeof req));
    MGTMailboxRdvResponse answer;
    size_t copied = 0;
    while (copied < sizeof answer) {
        ssize_t n = recv(fd, (unsigned char *)&answer + copied, sizeof answer - copied, 0);
        assert(n > 0); copied += (size_t)n;
    }
    assert(answer.magic == MGT_RDV_MAGIC && answer.version == MGT_RDV_VERSION);
    if (wrong_uuid) assert(answer.status == MGT_RDV_MISMATCH);
    else {
        assert(answer.status == MGT_RDV_OK && answer.u32_value == (uint32_t)target);
        assert((answer.flags & MGT_RDV_RESP_READY) == (want_ready ? MGT_RDV_RESP_READY : 0));
        assert(!(answer.flags & MGT_RDV_RESP_TAINTED));
        assert(!memcmp(answer.dylib_uuid,mgt_rdv_self_uuid,16) && !memcmp(answer.game_uuid,mgt_rdv_game_uuid,16));
    }
    close(fd);
    return 0;
}

// A separate owned producer goes through the real authenticated listener,
// transfers the shared slot and bidirectional wake socket exactly as Swift
// does, and proves that publication alone no longer invokes the game thread.
static bool fixture_read_exact(int fd, void *output, size_t size) {
    uint8_t *bytes = output;
    while (size) {
        ssize_t n = recv(fd, bytes, size, 0);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return false;
        size -= (size_t)n; bytes += n;
    }
    return true;
}
static int lease_mode(const char *path, int target, bool abandon) {
    assert(mgtRdvEnsureUuids());
    char slot_path[] = "/tmp/mgt-lop-event-slot-XXXXXX";
    int slot_fd = mkstemp(slot_path), pair[2];
    assert(slot_fd >= 0 && unlink(slot_path) == 0 && fchmod(slot_fd, 0600) == 0);
    assert(ftruncate(slot_fd, sizeof(MGTMailboxSlot)) == 0);
    MGTMailboxSlot *slot = mmap(NULL,sizeof(*slot),PROT_READ|PROT_WRITE,MAP_SHARED,slot_fd,0);
    assert(slot != MAP_FAILED && socketpair(AF_UNIX, SOCK_DGRAM, 0, pair) == 0);
    const uint64_t hi = 201, lo = abandon ? 203 : 202;
    assert(mgt_mailbox_init(slot,hi,lo,(uint32_t)getpid(),(uint32_t)target) == MGT_MAILBOX_OK);
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    assert(fd >= 0);
    struct timeval timeout = {2,0};
    assert(setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof timeout) == 0);
    struct sockaddr_un addr = {.sun_family = AF_UNIX};
    assert(strlen(path) < sizeof addr.sun_path);
    memcpy(addr.sun_path,path,strlen(path)+1);
    assert(connect(fd,(struct sockaddr *)&addr,sizeof addr) == 0);
    MGTMailboxRdvRequest req = {.magic=MGT_RDV_MAGIC,.version=MGT_RDV_VERSION,
        .opcode=MGT_RDV_INSTALL_SLOT,.hi=hi,.lo=lo};
    memcpy(req.dylib_uuid,mgt_rdv_self_uuid,16); memcpy(req.game_uuid,mgt_rdv_game_uuid,16);
    ssize_t sent = mgtSendInstall(fd,&req,sizeof req,slot_fd,pair[1]);
    assert(sent > 0 && (size_t)sent <= sizeof req);
    if ((size_t)sent < sizeof req)
        assert(mgtRdvWriteExact(fd,(const uint8_t *)&req+sent,sizeof req-(size_t)sent));
    MGTMailboxRdvResponse reply;
    assert(fixture_read_exact(fd,&reply,sizeof reply));
    if (reply.status != MGT_RDV_OK && reply.diag_len && reply.diag_len < MGT_RDV_MAX_DIAG) {
        char diagnostic[MGT_RDV_MAX_DIAG]={0};
        assert(fixture_read_exact(fd,diagnostic,reply.diag_len));
        fprintf(stderr,"fixture install refused: %s\n",diagnostic);
    }
    assert(reply.status == MGT_RDV_OK);
    close(fd); close(slot_fd); close(pair[1]);
    if (abandon) { munmap(slot,sizeof(*slot)); close(pair[0]); return 0; }
    LOPPacket packet = {.operation=LOP_READ,.speed=1, .ergo_gain=1,.damage=1,.defense=1,.movement=1,.guard=1,.attack_speed=1,.enemy_anim=1};
    uint64_t initial = atomic_load(&slot->heartbeat_count);
    assert(mgt_mailbox_submit(slot,hi,lo,1,&packet,sizeof packet) == MGT_MAILBOX_OK);
    // Negative control: an ordinary posted mmap request is inert until the
    // corresponding explicit producer wake is sent. Not a timing retry.
    usleep(120000);
    assert(mgt_mailbox_state(slot) == MGT_MAILBOX_POSTED && atomic_load(&slot->heartbeat_count) == initial);
    uint8_t hint = 1;
    assert(send(pair[0],&hint,1,0) == 1);
    MGTMailboxReceipt receipt; char output[LOP_REPORT_CAPACITY];
    uint64_t limit = mgt_mailbox_monotonic_ns()+UINT64_C(2000000000);
    while (mgt_mailbox_read(slot,hi,lo,1,&receipt,output,sizeof output) != MGT_MAILBOX_OK) {
        assert(mgt_mailbox_monotonic_ns() < limit); usleep(1000);
    }
    assert(receipt.outcome == MGT_MAILBOX_SUCCESS && !receipt.status);
    assert(atomic_load(&slot->claimed_count) == 1);
    assert(mgt_mailbox_ack(slot,hi,lo,1) == MGT_MAILBOX_OK);
    uint64_t after = atomic_load(&slot->heartbeat_count);
    assert(after == initial+1);
    usleep(150000);
    assert(atomic_load(&slot->heartbeat_count) == after);
    // Cancellation wins before its delayed wake; no follow-up mutation.
    assert(mgt_mailbox_submit(slot,hi,lo,2,&packet,sizeof packet) == MGT_MAILBOX_OK);
    assert(mgt_mailbox_cancel(slot,hi,lo,2) == MGT_MAILBOX_OK);
    assert(send(pair[0],&hint,1,0) == 1);
    assert(mgt_mailbox_read(slot,hi,lo,2,&receipt,output,sizeof output) == MGT_MAILBOX_OK);
    assert(receipt.outcome == MGT_MAILBOX_CANCELLED && atomic_load(&slot->claimed_count)==1);
    assert(mgt_mailbox_ack(slot,hi,lo,2) == MGT_MAILBOX_OK);
    assert(mgt_mailbox_close(slot,hi,lo) == MGT_MAILBOX_OK);
    assert(send(pair[0],&hint,1,0) == 1);
    close(pair[0]); munmap(slot,sizeof(*slot));
    return 0;
}
static void lease_child(const char *self,const char *path,bool abandon) {
    char pid[32]; snprintf(pid,sizeof pid,"%d",getpid());
    char *args[]={(char *)self,"--lease",(char *)path,pid,abandon?"abandon":"close",NULL};
    pid_t child=0; int status=0;
    assert(posix_spawn(&child,self,NULL,NULL,args,environ)==0 && child>0);
    assert(waitpid(child,&status,0)==child && WIFEXITED(status) && WEXITSTATUS(status)==0);
}
static bool lease_retired(void) { return !atomic_load(&leased) && !atomic_load(&active_epoch); }

static MGTDirectBootstrapArgs request(const char *path) {
    MGTDirectBootstrapArgs args = {.header = {
        .version = MGT_ARM64_BOOTSTRAP_VERSION, .image_base = (uintptr_t)&image,
        .deadline_ns = mgt_mailbox_monotonic_ns() + UINT64_C(1000000000)
    }};
    memcpy(args.header.expected_mailbox_uuid, mgt_rdv_self_uuid, 16);
    assert(snprintf(args.socket_path, sizeof args.socket_path, "%s", path) < (int)sizeof args.socket_path);
    return args;
}

static int invoke(MGTDirectBootstrapArgs *args) {
    pthread_t thread;
    atomic_store(&args->header.done, 0);
    assert(pthread_create(&thread, NULL, MGTCommandMailboxDirectEntry, args) == 0);
    // Entry detaches its owned thread. The release-store transfers the block
    // back to us and is the sole completion witness used by the real loader.
    uint64_t end = mgt_mailbox_monotonic_ns() + UINT64_C(2000000000);
    while (!atomic_load_explicit(&args->header.done, memory_order_acquire)) {
        assert(mgt_mailbox_monotonic_ns() < end); usleep(1000);
    }
    return args->header.status;
}

static void assert_no_resident(const char *path) {
    assert(!atomic_load(&event_service_enabled) && !resident_image && !mgt_rdv_socket_path[0] && !has_pending());
    assert(!atomic_load(&events.ready) && !atomic_load(&leased));
    assert(!api.ue.running && !api.ue.thread_initialized);
    assert(access(path,F_OK) != 0);
}

int main(int argc, char **argv) {
    @autoreleasepool {
        if (argc == 6 && !strcmp(argv[1],"--ping"))
            return ping_mode(argv[2], atoi(argv[3]), !strcmp(argv[4],"ready"), !strcmp(argv[5],"wrong"));
        if (argc == 5 && !strcmp(argv[1],"--lease"))
            return lease_mode(argv[2],atoi(argv[3]),!strcmp(argv[4],"abandon"));
        assert(argc == 1);
        image = (FixtureImage){.header = {.magic = MH_MAGIC_64, .cputype = CPU_TYPE_ARM64, .filetype = MH_EXECUTE,
            .ncmds = 1, .sizeofcmds = sizeof(struct uuid_command)},
            .uuid = {.cmd = LC_UUID, .cmdsize = sizeof(struct uuid_command)}};
        memcpy(image.uuid.uuid, mgt_rdv_game_uuid, 16);
        assert(mgtRdvEnsureUuids());
        char dir[] = "/tmp/mgt-lop-direct-XXXXXX", other[] = "/tmp/mgt-lop-direct-other-XXXXXX";
        assert(mkdtemp(dir) && mkdtemp(other));
        char name[64], path[256], other_path[256];
        assert(mgtRdvSocketName(name,sizeof name,"lop",getpid()));
        assert(snprintf(path,sizeof path,"%s/%s",dir,name) < (int)sizeof path);
        assert(snprintf(other_path,sizeof other_path,"%s/%s",other,name) < (int)sizeof other_path);
        assert_no_resident(path); // no constructor/producer-side listener

        pthread_t engine;
        assert(pthread_create(&engine,NULL,engine_thread,NULL) == 0);
        wait_for(engine_initialized);
        MGTDirectBootstrapArgs args = request(path);
        args.header.version++;
        assert(invoke(&args) == INSTALL_FAILURE); assert_no_resident(path);
        args = request(path); args.header.reserved = 1;
        assert(invoke(&args) == INSTALL_FAILURE); assert_no_resident(path);
        args = request(path); args.header.deadline_ns = 1;
        assert(invoke(&args) == INSTALL_NOT_READY); assert_no_resident(path);
        args = request(path); args.header.expected_mailbox_uuid[0] ^= 1;
        assert(invoke(&args) == INSTALL_FAILURE); assert_no_resident(path);
        args = request(path); args.header.image_base = 0;
        assert(invoke(&args) == INSTALL_FAILURE); assert_no_resident(path);
        args = request(path); image.uuid.uuid[0] ^= 1;
        assert(invoke(&args) == INSTALL_FAILURE); assert_no_resident(path);
        image.uuid.uuid[0] ^= 1;
        args = request("/tmp/wrong-name.sock");
        assert(invoke(&args) == INSTALL_FAILURE); assert_no_resident(path);
        args = request(path); memset(args.socket_path,'x',sizeof args.socket_path);
        assert(invoke(&args) == INSTALL_FAILURE); assert_no_resident(path);
        args = request(path);
        __atomic_store_n(&ue_running, 0, __ATOMIC_RELEASE);
        assert(invoke(&args) == INSTALL_NOT_READY); assert_no_resident(path);
        __atomic_store_n(&ue_running, 1, __ATOMIC_RELEASE);
        args = request(path);
        __atomic_store_n(&ue_initialized, 0, __ATOMIC_RELEASE);
        assert(invoke(&args) == INSTALL_NOT_READY); assert_no_resident(path);
        __atomic_store_n(&ue_initialized, 1, __ATOMIC_RELEASE);
        args = request(path);
        assert(pthread_mutex_lock(&lop_bootstrap_lock) == 0);
        assert(invoke(&args) == INSTALL_NOT_READY); assert_no_resident(path);
        assert(pthread_mutex_unlock(&lop_bootstrap_lock) == 0);

        // Listener setup failure discards the still-suspended timer. It must
        // never enqueue any UE task, and a subsequent independent known-good
        // synthetic start can initialize once. Production retains the shared
        // classified refusal/unknown instead of retrying an ambiguous request.
        assert(chmod(dir,0755) == 0);
        args = request(path); assert(invoke(&args) == MGT_RDV_START_UNAVAILABLE);
        assert_no_resident(path);
        assert(chmod(dir,0700) == 0);
        args = request(path); assert(invoke(&args) == 0);
        assert(atomic_load(&event_service_enabled) && resident_image == (uintptr_t)&image && !strcmp(mgt_rdv_socket_path,path));
        assert(!ready() && !atomic_load(&leased));
        ping_child(argv[0],path,false,false);
        ping_child(argv[0],path,false,true);
        struct stat before, after;
        assert(lstat(path,&before) == 0 && S_ISSOCK(before.st_mode));
        uint64_t original_epoch = atomic_load(&events.requested);
        unsigned original_binds = bind_calls;
        assert(original_epoch > 0);
        args = request(path); assert(invoke(&args) == 0);
        assert(atomic_load(&event_service_enabled) && bind_calls == original_binds && lstat(path,&after) == 0 && before.st_ino == after.st_ino);
        args = request(other_path); assert(invoke(&args) == INSTALL_RESTART_REQUIRED);
        assert(atomic_load(&event_service_enabled) && access(other_path,F_OK) != 0);
        args = request(path); args.header.expected_mailbox_uuid[0] ^= 1;
        assert(invoke(&args) == INSTALL_RESTART_REQUIRED);
        FixtureImage replacement = image;
        args = request(path); args.header.image_base = (uintptr_t)&replacement;
        assert(invoke(&args) == INSTALL_RESTART_REQUIRED);
        assert(atomic_load(&event_service_enabled) && bind_calls == original_binds);

        // A callback delivered to the wrong Cocoa/main thread must not mark
        // the UE worker ready. The dedicated verified UE thread does so.
        wait_for(has_pending);
        assert(deliver() && !ready());
        atomic_store(&allow_delivery,true);
        wait_for(ready);
        ping_child(argv[0],path,true,false);
        args = request(path); assert(invoke(&args) == 0 && atomic_load(&event_service_enabled) && bind_calls == original_binds);
        wait_for(not_queued);
        lease_child(argv[0],path,false);
        wait_for(lease_retired);
        assert(!process_tainted);
        lease_child(argv[0],path,true); // authenticated producer exits without close notification
        wait_for(lease_retired);
        assert(!process_tainted);
        puts("lies_of_p_event_mailbox_wake_and_exit_ok");
        atomic_store(&stop_engine,true);
        assert(pthread_join(engine,NULL) == 0);
        atomic_store(&process_tainted,1);
        args = request(path); assert(invoke(&args) == INSTALL_RESTART_REQUIRED);
        assert(atomic_load(&event_service_enabled) && bind_calls == original_binds);
        // Only fixture-owned endpoints removed; the resident stays loaded
        // until this synthetic process exits, just like the real contract.
        assert(unlink(path) == 0 && rmdir(dir) == 0 && rmdir(other) == 0);
        puts("Lies of P explicit Direct resident entry, exact ABI/UUID, authenticated ping, UE readiness and idempotent start passed");
    }
    return 0;
}
