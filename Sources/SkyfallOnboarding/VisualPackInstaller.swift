import Darwin
import Foundation

/// Separate from setup's required downloads. Staging and the final file
/// share a volume so the point worker can only see a complete pack.
enum VisualPackInstaller {
    typealias Failure = VisualPackLayout.Failure
    enum Phase: Equatable, Sendable {
        case idle, checking, downloading(Double), preparing(Double), ready, failed(String)
    }

    private static func regularSize(_ url: URL) throws -> Int64 {
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
            if errno == ENOENT { return 0 }
            throw Failure.unsafeFile
        }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { throw Failure.unsafeFile }
        return info.st_size
    }

    private static func folder(_ url: URL) throws {
        if mkdir(url.path, 0o700) != 0 && errno != EEXIST { throw Failure.unsafeFile }
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
            info.st_uid == getuid() else { throw Failure.unsafeFile }
    }

    // An optional background transfer should use already-free space. The
    // important-usage estimate can include purgeable data or be unavailable.
    struct AvailableSpace: VolumeSpaceProviding {
        func freeBytes(at url: URL) throws -> Int64 {
            var stats = statfs()
            guard statfs(url.path, &stats) == 0 else { throw Failure.space }
            return Int64(stats.f_bavail) * Int64(stats.f_bsize)
        }
    }

    static func run(root: URL, layout: VisualPackLayout,
        space: VolumeSpaceProviding = AvailableSpace(),
        progress: @escaping @Sendable (Phase) -> Void
    ) async throws {
        progress(.checking)
        try Task.checkCancellation()
        let final = root.appendingPathComponent(VisualPackLayout.file)
        if try regularSize(final) == VisualPackLayout.bytes,
            DownloadManager.sha256OfFile(final) == VisualPackLayout.digest { return }

        let work = root.appendingPathComponent(".sculpture-1", isDirectory: true)
        let staging = work.appendingPathComponent("staging", isDirectory: true)
        let inputs = work.appendingPathComponent("inputs", isDirectory: true)
        let output = work.appendingPathComponent("building.bin")
        try folder(work)
        let lock = open(work.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard lock >= 0 else { throw Failure.unsafeFile }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Failure.busy }
        try folder(staging)
        _ = try regularSize(output)
        if unlink(output.path) != 0 && errno != ENOENT { throw Failure.unsafeFile }
        let files = layout.sources.map { staging.appendingPathComponent($0.name) }
        var needed = Int64(VisualPackLayout.bytes) + 500_000_000
        for (file, source) in zip(files, layout.sources) {
            let size = try regularSize(file)
            needed += size <= source.bytes ? source.bytes - size : source.bytes
        }
        guard try space.freeBytes(at: work) >= needed else { throw Failure.space }

        let config = URLSessionConfiguration.ephemeral
        config.allowsConstrainedNetworkAccess = false
        config.allowsExpensiveNetworkAccess = false
        config.timeoutIntervalForRequest = 90
        config.urlCache = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let manager = DownloadManager(session: session)
        var completed: Int64 = 0
        for source in layout.sources {
            try Task.checkCancellation()
            let base = completed
            progress(.downloading(Double(base) / Double(layout.total)))
            manager.onProgress = { update in
                progress(.downloading(Double(base + update.received) / Double(layout.total)))
            }
            try await manager.fetch(source.artifact, modelsRoot: inputs, space: space, boundedRange: true)
            completed += source.bytes
        }
        try Task.checkCancellation()
        let fd = open(output.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Failure.unsafeFile }
        close(fd)
        defer { unlink(output.path) }
        progress(.preparing(0))
        try layout.assemble(inputs: files, output: output) { progress(.preparing($0)) }
        try Task.checkCancellation()
        _ = try regularSize(final)
        guard rename(output.path, final.path) == 0 else { throw Failure.unsafeFile }
        for file in files { unlink(file.path) }
        rmdir(staging.path)
        rmdir(work.path)
    }
}
