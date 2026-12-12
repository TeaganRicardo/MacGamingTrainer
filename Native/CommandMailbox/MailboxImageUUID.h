/* Read a packaged Mach-O slice identity without loading it. */
#ifndef MGT_MAILBOX_IMAGE_UUID_H
#define MGT_MAILBOX_IMAGE_UUID_H
#include <fcntl.h>
#include <libkern/OSByteOrder.h>
#include <stdint.h>
#include <sys/stat.h>
#include <unistd.h>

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
