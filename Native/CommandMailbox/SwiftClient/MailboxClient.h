/* Swift uses the same inline C11 transitions as MailboxExports.h. */
#ifndef MGT_MAILBOX_CLIENT_H
#define MGT_MAILBOX_CLIENT_H
#include "../MailboxRendezvousProtocol.h"
#include "../MailboxImageUUID.h"
#include <sys/socket.h>

enum {
    MGTClientSourceCapacity = MGT_MAILBOX_SOURCE_CAPACITY,
    MGTClientResultCapacity = MGT_MAILBOX_RESULT_CAPACITY,
    MGTClientMagic = MGT_RDV_MAGIC,
    MGTClientVersion = MGT_RDV_VERSION
};

/* Swift cannot import Darwin's CMSG macros. Send both descriptors exactly
 * once, even when the socket accepts only a prefix of the install header. */
static inline ssize_t mgtSendInstall(int socket, const void *bytes, size_t count, int slot, int wake) {
    int descriptors[] = {slot, wake};
    struct iovec iov = { (void *)bytes, count };
    union { struct cmsghdr alignment; char bytes[CMSG_SPACE(sizeof(descriptors))]; } control = {0};
    struct msghdr msg = {
        .msg_iov = &iov, .msg_iovlen = 1,
        .msg_control = control.bytes, .msg_controllen = sizeof(control.bytes)
    };
    struct cmsghdr *header = CMSG_FIRSTHDR(&msg);
    header->cmsg_level = SOL_SOCKET;
    header->cmsg_type = SCM_RIGHTS;
    header->cmsg_len = CMSG_LEN(sizeof(descriptors));
    memcpy(CMSG_DATA(header), descriptors, sizeof(descriptors));
    return sendmsg(socket, &msg, 0);
}
#endif
