#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

struct Hades2InstalledSourceStamp: Equatable {
    let device: dev_t
    let inode: ino_t
    let mode: mode_t
    let size: off_t
    let modified: Int
    let changed: Int

    init?(_ path: String) {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
        mode = info.st_mode
        size = info.st_size
        #if canImport(Darwin)
        let (mtime, ctime) = (info.st_mtimespec, info.st_ctimespec)
        #else
        let (mtime, ctime) = (info.st_mtim, info.st_ctim)
        #endif
        modified = mtime.tv_sec &* 1_000_000_000 &+ mtime.tv_nsec
        changed = ctime.tv_sec &* 1_000_000_000 &+ ctime.tv_nsec
    }
}
