import Darwin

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
        modified = info.st_mtimespec.tv_sec &* 1_000_000_000 &+ info.st_mtimespec.tv_nsec
        changed = info.st_ctimespec.tv_sec &* 1_000_000_000 &+ info.st_ctimespec.tv_nsec
    }
}
