import Darwin
import Foundation

/// Hold a kernel lock for the entire foreground process, including its teardown.
func acquireForegroundLock() throws -> FileHandle {
    let owner = getuid()
    // macOS temporary-directory APIs respect TMPDIR, which can differ across test processes.
    let path = "/private/tmp/asciine-foreground-\(owner).lock"
    let descriptor = open(path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, S_IRUSR | S_IWUSR)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_uid == owner, info.st_mode & S_IFMT == S_IFREG else {
        throw POSIXError(.EACCES)
    }
    guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    return handle
}
