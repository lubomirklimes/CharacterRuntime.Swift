// CharacterRuntime.Swift — Copyright (c) 2026 Lubomir Klimes. MIT License.
// Translated from CharacterRuntime.NET (MIT).

import Foundation

/// A failure of the package input itself (not a problem in the package): the input was closed, or the file could not be read.
public enum PackInputError: Error, Sendable, CustomStringConvertible {
    /// The pack (and its input) was closed before the read.
    case closed
    /// The file or file handle could not be read (`errno`), or became shorter while the pack was open.
    case io(String)
    public var description: String {
        switch self {
        case .closed: return "The CharacterPack was closed."
        case .io(let message): return "The package input cannot be read: \(message)"
        }
    }
}

/// Random access to the bytes of an archive (CharacterPack.md §12: file, byte buffer, file handle). Reads are thread-safe; nothing is
/// written anywhere. `dispose()` releases the input; later reads throw `PackInputError.closed`.
class PackInput: @unchecked Sendable {
    /// Archive size in bytes (fixed when the input is created).
    let length: Int
    init(length: Int) { self.length = length }
    /// Fills `count` bytes at `offset` into `destination`. The range must lie inside `length` (callers check it).
    func read(_ offset: Int, _ count: Int, into destination: UnsafeMutableRawPointer) throws { fatalError("abstract") }
    func dispose() {}

    /// `count` bytes at `offset` (the range is checked against `length`; a range outside it is a programming error reported as I/O).
    final func bytes(_ offset: Int, _ count: Int) throws -> [UInt8] {
        guard offset >= 0, count >= 0, offset <= length, count <= length - offset else {
            throw PackInputError.io("A read outside the archive (offset \(offset), \(count) bytes).")
        }
        if count == 0 { return [] }
        var result = [UInt8](repeating: 0, count: count)
        try result.withUnsafeMutableBytes { try read(offset, count, into: $0.baseAddress!) }
        return result
    }
}

/// Bytes in memory (`[UInt8]` or `Data`), never copied. A read racing `dispose()` sees either the whole buffer or none.
final class MemoryInput: PackInput, @unchecked Sendable {
    private enum Storage { case bytes([UInt8]), data(Data) }
    private let gate = NSLock()
    private var storage: Storage?

    init(_ bytes: [UInt8]) { storage = .bytes(bytes); super.init(length: bytes.count) }
    init(_ data: Data) { storage = .data(data); super.init(length: data.count) }

    override func read(_ offset: Int, _ count: Int, into destination: UnsafeMutableRawPointer) throws {
        gate.lock(); let s = storage; gate.unlock()
        guard let s else { throw PackInputError.closed }
        if count == 0 { return }
        switch s {
        case .bytes(let b):
            b.withUnsafeBytes { destination.copyMemory(from: $0.baseAddress! + offset, byteCount: count) }
        case .data(let d):
            d.withUnsafeBytes { destination.copyMemory(from: $0.baseAddress! + offset, byteCount: count) }
        }
    }
    override func dispose() { gate.lock(); storage = nil; gate.unlock() }
}

/// A file descriptor read with positional I/O (`pread`): a file opened from a URL (closed by the pack), or a seekable `FileHandle`
/// whose bytes from its offset at open to its end are the archive (closed by the pack only when asked).
final class DescriptorInput: PackInput, @unchecked Sendable {
    private let gate = NSLock()
    private var fd: Int32
    private let start: Int
    private let handle: FileHandle?
    private let closeOnDispose: Bool

    private init(fd: Int32, start: Int, length: Int, handle: FileHandle?, closeOnDispose: Bool) {
        self.fd = fd; self.start = start; self.handle = handle; self.closeOnDispose = closeOnDispose
        super.init(length: length)
    }

    static func errnoText(_ code: Int32) -> String { String(cString: strerror(code)) }

    /// Opens a file read-only. Throws `PackInputError.io` when it cannot be opened (for example a missing file or no permission).
    static func open(url: URL) throws -> DescriptorInput {
        let fd = url.withUnsafeFileSystemRepresentation { path -> Int32 in
            guard let path else { return -1 }
            // O_NONBLOCK: opening a FIFO must not wait for a writer; it is rejected below as not a regular file.
            return Darwin.open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        }
        if fd < 0 { throw PackInputError.io("\(url.path): \(errnoText(errno))") }
        var info = stat()
        if fstat(fd, &info) != 0 { let e = errno; Darwin.close(fd); throw PackInputError.io("\(url.path): \(errnoText(e))") }
        if info.st_mode & S_IFMT != S_IFREG { Darwin.close(fd); throw PackInputError.io("\(url.path): not a regular file") }
        let flags = fcntl(fd, F_GETFL)
        if flags < 0 || fcntl(fd, F_SETFL, flags & ~O_NONBLOCK) != 0 { let e = errno; Darwin.close(fd); throw PackInputError.io("\(url.path): \(errnoText(e))") }
        return DescriptorInput(fd: fd, start: 0, length: Int(info.st_size), handle: nil, closeOnDispose: true)
    }

    /// A seekable file handle from its current offset to its end, or nil when the handle is not seekable (a pipe or socket).
    static func seekable(_ handle: FileHandle, closeOnDispose: Bool) -> DescriptorInput? {
        let fd = handle.fileDescriptor
        let position = lseek(fd, 0, SEEK_CUR)
        if position < 0 { return nil }
        var info = stat()
        if fstat(fd, &info) != 0 { return nil }
        let end: off_t
        if info.st_mode & S_IFMT == S_IFREG { end = info.st_size }
        else {
            let e = lseek(fd, 0, SEEK_END)
            if e < 0 { return nil }
            lseek(fd, position, SEEK_SET)
            end = e
        }
        return DescriptorInput(fd: fd, start: Int(position), length: Swift.max(0, Int(end - position)), handle: handle, closeOnDispose: closeOnDispose)
    }

    override func read(_ offset: Int, _ count: Int, into destination: UnsafeMutableRawPointer) throws {
        gate.lock(); defer { gate.unlock() }
        if fd < 0 { throw PackInputError.closed }
        var done = 0
        while done < count {
            let n = pread(fd, destination + done, count - done, off_t(start + offset + done))
            if n < 0 {
                if errno == EINTR { continue }
                throw PackInputError.io(DescriptorInput.errnoText(errno))
            }
            if n == 0 { throw PackInputError.io("The package file became shorter while it was open.") }
            done += n
        }
    }

    override func dispose() {
        gate.lock(); defer { gate.unlock() }
        if fd < 0 { return }
        if let handle { if closeOnDispose { try? handle.close() } }
        else { Darwin.close(fd) }
        fd = -1
    }
}

/// Reads a non-seekable file handle into memory, refusing it once it holds more than `limit` bytes (nil). Never allocates beyond
/// `limit + 1` bytes.
enum BufferedHandle {
    static func read(_ handle: FileHandle, limit: Int) throws -> [UInt8]? {
        let fd = handle.fileDescriptor
        var buffer = [UInt8]()
        var chunk = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
            if n < 0 {
                if errno == EINTR { continue }
                throw PackInputError.io(DescriptorInput.errnoText(errno))
            }
            if n == 0 { return buffer }
            if buffer.count + n > limit { return nil }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }
}

/// Sequential reads of small records through a window (the central directory and the local headers), so that opening a large
/// directory needs few reads of the input.
struct WindowReader {
    let input: PackInput
    private var windowStart = 0
    private var window = [UInt8]()
    let windowBytes: Int
    init(_ input: PackInput, windowBytes: Int) { self.input = input; self.windowBytes = windowBytes }

    /// `count` bytes at `offset`; the caller has checked that the range lies inside the input.
    mutating func bytes(_ offset: Int, _ count: Int) throws -> [UInt8] {
        if count > windowBytes { return try input.bytes(offset, count) }
        if offset < windowStart || offset + count > windowStart + window.count {
            windowStart = offset
            window = try input.bytes(offset, Swift.min(windowBytes, input.length - offset))
        }
        let from = offset - windowStart
        return Array(window[from..<(from + count)])
    }
}
