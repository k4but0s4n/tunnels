import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The receiver's identity on Linux: a file that only its user can read,
/// like the keys that Connect makes for connecting out. The desktop's keyring
/// is locked until someone logs in at the screen, and many servers have none.
public final class FileIdentityStore: ReceiverIdentityStore {
    enum Problem: Error, Equatable {
        /// Others could read or have changed it.
        case notPrivate
        case damaged
    }

    let url: URL
    public init(directory: URL = AppPaths.directory) { url = directory.appendingPathComponent("connect/receiver.key") }

    public func load() throws -> ReceiverIdentity? {
        // Opened first and then looked at, so that it can't be swapped in
        // between.
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw Problem.notPrivate
        }
        let f = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_uid == geteuid(), st.st_mode & 0o077 == 0 else { throw Problem.notPrivate }
        guard let text = try f.read(upToCount: 256), let seed = Data(base64Encoded: String(decoding: text, as: UTF8.self).trimmingCharacters(in: .newlines)),
              let i = ReceiverIdentity(seed: seed, publicKey: nil) else { throw Problem.damaged }
        return i
    }

    public func create() throws -> ReceiverIdentity {
        let i = ReceiverIdentity(seed: Secret.random(32).bytes, publicKey: nil)!
        let dir = url.deletingLastPathComponent()
        try AppPaths.makePrivateFolder(dir)
        chmod(dir.path, 0o700)
        // Private from its first moment, and there in full or not at all.
        let new = url.path + ".new"
        unlink(new)
        let fd = open(new, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let f = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            try f.write(contentsOf: Data((i.seed.bytes.base64EncodedString() + "\n").utf8))
            guard fsync(fd) == 0, rename(new, url.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        } catch {
            unlink(new)
            throw error
        }
        guard try load() == i else { throw Problem.damaged }
        return i
    }

    public func remove() throws {
        guard unlink(url.path) == 0 || errno == ENOENT else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }
}
