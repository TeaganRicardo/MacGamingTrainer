/* Keep the simulated producer alive through the game-thread claim, then
 * reap it without changing the identity associated with that receipt. */
#ifndef MGT_FIXTURE_PRODUCER_EXIT_H
#define MGT_FIXTURE_PRODUCER_EXIT_H
#include <assert.h>
#include <sys/wait.h>
#include <unistd.h>

static void completeBeforeProducerExit(void) {
    int gate[2];
    assert(pipe(gate) == 0);
    pid_t child = fork();
    assert(child >= 0);
    if (child == 0) {
        close(gate[1]);
        char byte;
        _exit(read(gate[0], &byte, 1) == 0 ? 0 : 1);
    }
    close(gate[0]);
    active_lease.slot->producer_pid = (uint32_t)child;
    mgtCommandMailboxPump();
    assert(mgt_mailbox_state(active_lease.slot) == MGT_MAILBOX_COMPLETE);
    close(gate[1]);
    int status;
    assert(waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 0);
    assert(!producerAlive((uint32_t)child));
}
#endif
