/* Read a packaged Mach-O slice identity without loading it. */
#ifndef MGT_MAILBOX_IMAGE_UUID_H
#define MGT_MAILBOX_IMAGE_UUID_H
#include <stddef.h>
#include <stdint.h>

/* One bounded 64-bit Mach-O parser for loaded images and packaged slices.
 * The executable proof scans every load command; simple UUID lookup stops at
 * the first UUID, as required by the existing rendezvous identity contract. */
typedef int (*MGTMachOReader)(const void *, uint64_t, void *, size_t);
enum { MGT_MACHO_OK, MGT_MACHO_HEADER, MGT_MACHO_COMMAND, MGT_MACHO_UUID, MGT_MACHO_MISSING };
static inline int mgtMachOFindUUID(MGTMachOReader read, const void *source, uint64_t size,
                                 const uint32_t identity[2], int full, uint8_t uuid[16]) {
    uint32_t header[8];
    if (size < sizeof(header) || !read(source, 0, header, sizeof(header))
        || header[0] != UINT32_C(0xfeedfacf)
        || (identity && (header[1] != identity[0] || header[3] != identity[1]))
        || header[5] > 65536 || header[5] > size - sizeof(header) || header[4] > header[5] / 8)
        return MGT_MACHO_HEADER;
    uint64_t cursor = sizeof(header), end = cursor + header[5];
    int status = MGT_MACHO_MISSING;
    for (uint32_t index = 0; index < header[4]; ++index) {
        uint32_t command[2];
        if (end - cursor < sizeof(command) || !read(source, cursor, command, sizeof(command))
            || command[1] < sizeof(command) || command[1] > end - cursor)
            return MGT_MACHO_COMMAND;
        if (command[0] == UINT32_C(0x1b)) {
            if (command[1] != sizeof(command) + 16 || !read(source, cursor + sizeof(command), uuid, 16))
                return MGT_MACHO_UUID;
            if (!full) return MGT_MACHO_OK;
            status = MGT_MACHO_OK;
        }
        cursor += command[1];
    }
    return status;
}

#include <arpa/inet.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

typedef struct { int fd; uint64_t offset; } MGTMachOFileSlice;
static inline int mgtReadFileImage(const void *source, uint64_t offset, void *bytes, size_t length) {
    const MGTMachOFileSlice *slice = source;
    return pread(slice->fd, bytes, length, (off_t)(slice->offset + offset)) == (ssize_t)length;
}

static int mgtRdvReadFileSliceUuid(int fd, uint64_t offset, uint64_t slice_size,
                                   uint32_t cputype, uint32_t filetype, uint8_t out_uuid[16]) {
    MGTMachOFileSlice slice = {fd, offset};
    uint32_t identity[] = {cputype, filetype};
    return mgtMachOFindUUID(mgtReadFileImage, &slice, slice_size, identity, 0, out_uuid) == MGT_MACHO_OK;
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
        uint32_t be_magic = ntohl(fat[0]);
        uint32_t nfat = ntohl(fat[1]);
        uint64_t file_size = (uint64_t)st.st_size;
        if (be_magic == UINT32_C(0xcafebabe) || be_magic == UINT32_C(0xcafebabf)) {
            size_t entry_size = be_magic == UINT32_C(0xcafebabe) ? 20u : 32u;
            if (nfat > 0 && nfat <= 16 && 8u + (uint64_t)nfat * entry_size <= file_size) {
                for (uint32_t i = 0; i < nfat; ++i) {
                    off_t pos = (off_t)(8u + (uint64_t)i * entry_size);
                    uint32_t row[6];
                    size_t bytes = entry_size == 20u ? 20u : sizeof(row);
                    if (pread(fd, row, bytes, pos) != (ssize_t)bytes) break;
                    if (ntohl(row[0]) != cputype) continue;
                    uint64_t slice_off = ntohl(row[2]), slice_sz = ntohl(row[3]);
                    if (entry_size == 32u) {
                        slice_off = (slice_off << 32) | slice_sz;
                        slice_sz = ((uint64_t)ntohl(row[4]) << 32) | ntohl(row[5]);
                    }
                    if (slice_off <= file_size && slice_sz <= file_size - slice_off)
                        ok = mgtRdvReadFileSliceUuid(fd, slice_off, slice_sz, cputype, filetype, out_uuid);
                    break;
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
