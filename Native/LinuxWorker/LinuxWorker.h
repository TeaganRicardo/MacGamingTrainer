#pragma once

#include <fcntl.h>
#include <linux/fs.h>
#include <openssl/evp.h>
#include <stdio.h>

static inline int mgt_renameat(int dir, const char *from, const char *to, int exchange) {
    return renameat2(dir, from, dir, to, exchange ? RENAME_EXCHANGE : RENAME_NOREPLACE);
}
