import AppKit
import CoreGraphics
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

// ---------------------------------------------------------------------------
// Screen capture, display geometry, and 0-1000 grid -> points conversion.
// Captured in this process: starting `screencapture` and `sips` for it took
// about half a second per request.
// ---------------------------------------------------------------------------

let screencapturePath = "/usr/sbin/screencapture"

/// Convert a model grounding point (0-1000 grid, y first) to screen points
/// local to the captured display. Add the display origin for global points.
public func gridToPoints(y: Int64, x: Int64, width: Double, height: Double) -> (x: Double, y: Double) {
    (Double(x) / 1000.0 * width, Double(y) / 1000.0 * height)
}

/// Main display size in points (CoreGraphics `CGDisplayBounds(CGMainDisplayID())`).
public func mainDisplayPoints() throws -> (Double, Double) {
    let bounds = CGDisplayBounds(CGMainDisplayID())
    guard bounds.size.width > 0.0, bounds.size.height > 0.0 else {
        throw SkyfallError("CoreGraphics reported a zero-sized main display")
    }
    return (bounds.size.width, bounds.size.height)
}

/// Size of `display` in points.
public func displayPoints(_ display: DisplayGeometry) throws -> (Double, Double) {
    guard display.width > 0.0, display.height > 0.0 else {
        throw SkyfallError("CoreGraphics reported a zero-sized display")
    }
    return (display.width, display.height)
}

/// Pixel size of an image file.
public func imagePixelSize(_ path: URL) throws -> (Double, Double) {
    guard let source = CGImageSourceCreateWithURL(path as CFURL, nil),
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
        let width = properties[kCGImagePropertyPixelWidth] as? Double,
        let height = properties[kCGImagePropertyPixelHeight] as? Double
    else { throw SkyfallError("no pixel size in \(path.path)") }
    return (width, height)
}

private func temporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("skyfall-screen-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
}

/// Hands a completion handler's result to the thread waiting for it.
private final class CaptureBox: @unchecked Sendable {
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    private var image: CGImage?

    func finish(_ image: CGImage?) {
        lock.withLock { self.image = image }
        done.signal()
    }

    func wait(seconds: Double) -> CGImage? {
        _ = done.wait(timeout: .now() + seconds)
        return lock.withLock { image }
    }
}

/// The display at up to `maxWidth` pixels, without Skyfall's own windows; nil
/// when ScreenCaptureKit refuses or does not answer in time.
private func screenImage(_ display: DisplayGeometry, maxWidth: UInt32) -> CGImage? {
    let box = CaptureBox()
    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
        guard let content, let target = content.displays.first(where: { $0.displayID == display.id }) else {
            return box.finish(nil)
        }
        let own = content.applications.filter { $0.processID == getpid() }
        let filter = SCContentFilter(display: target, excludingApplications: own, exceptingWindows: [])
        let native = display.width * Double(filter.pointPixelScale)
        let width = min(Double(maxWidth), native)
        let configuration = SCStreamConfiguration()
        configuration.width = Int(width)
        configuration.height = Int((width * display.height / display.width).rounded())
        configuration.showsCursor = false
        SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { image, _ in
            box.finish(image)
        }
    }
    return box.wait(seconds: 3)
}

/// The display by way of `screencapture`, for when ScreenCaptureKit fails.
private func screenImageFromTool(_ display: DisplayGeometry, maxWidth: UInt32, directory: URL) throws -> CGImage {
    let path = directory.appendingPathComponent("full.jpg")
    defer { try? FileManager.default.removeItem(at: path) }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: screencapturePath)
    process.arguments = ["-x", "-t", "jpg", "-D", String(display.captureIndex), path.path]
    try process.run()
    process.waitUntilExit()
    guard process.terminationStatus == 0, let source = CGImageSourceCreateWithURL(path as CFURL, nil) else {
        throw SkyfallError("macOS screen capture failed; check Screen Recording permission")
    }
    let (width, height) = try imagePixelSize(path)
    let scale = min(1, Double(maxWidth) / width)
    guard
        let image = CGImageSourceCreateThumbnailAtIndex(
            source, 0,
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: max(width, height) * scale,
            ] as CFDictionary)
    else { throw SkyfallError("could not read the screen capture") }
    return image
}

/// Capture the target display as JPEG, at most `maxWidth` pixels wide.
/// Returns the image path and the temporary directory keeping it alive.
/// `display` defaults to the screen that owns the front window.
public func captureJPEG(
    maxWidth: UInt32, tempDir: URL? = nil, display: DisplayGeometry? = nil
) throws -> (path: URL, dir: URL) {
    let directory = try tempDir ?? temporaryDirectory()
    let path = directory.appendingPathComponent("screen.jpg")
    let target =
        display
        ?? targetDisplay(
            pid: NSWorkspace.shared.frontmostApplication?.processIdentifier
        )
    let image =
        try screenImage(target, maxWidth: maxWidth)
        ?? screenImageFromTool(target, maxWidth: maxWidth, directory: directory)
    guard let file = CGImageDestinationCreateWithURL(path as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
    else { throw SkyfallError("could not write the screen capture") }
    CGImageDestinationAddImage(file, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    guard CGImageDestinationFinalize(file) else { throw SkyfallError("could not write the screen capture") }
    return (path, directory)
}

/// Bridge ScreenCaptureKit's callback API without blocking a cooperative
/// worker thread. Cancellation, timeout and completion may race. Only the
/// first takes the continuation, and late images are never retained.
private final class CaptureResult<Value: Sendable>: @unchecked Sendable {
    private var continuation: CheckedContinuation<Value?, Never>?
    private var finished = false
    private let lock = NSLock()

    func resolve(_ value: Value?) {
        let pending = lock.withLock {
            finished = true
            defer { continuation = nil }
            return continuation
        }
        pending?.resume(returning: value)
    }

    func wait(_ start: @escaping @Sendable (@escaping @Sendable (Value?) -> Void) -> Void) async -> Value? {
        await withTaskCancellationHandler {
            await withCheckedContinuation { next in
                let ready = lock.withLock {
                    guard !finished else { return false }
                    continuation = next
                    return true
                }
                guard ready else { return next.resume(returning: nil) }
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 2) { [self] in
                    resolve(nil)
                }
                start { [self] in resolve($0) }
            }
        } onCancel: { self.resolve(nil) }
    }
}

/// A short-lived capture of one window. Reuse the immutable filter for a
/// pair of independent still images. There is no video stream or cache.
/// Only the private ScreenCaptureKit filter needs unchecked sendability.
public final class WindowCapture: @unchecked Sendable {
    private struct Identity: Equatable {
        let pid: pid_t
        let number: CGWindowID
        let frame: CGRect

        static func front(_ pid: pid_t) -> Self? {
            guard pid > 0, CGPreflightScreenCaptureAccess(),
                let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                    kCGNullWindowID) as? [[String: Any]] else { return nil }
            for w in list where w[kCGWindowOwnerPID as String] as? pid_t == pid
                && w[kCGWindowLayer as String] as? Int == 0 {
                guard let b = w[kCGWindowBounds as String] as? [String: Double],
                    let x = b["X"], let y = b["Y"], let width = b["Width"], let height = b["Height"],
                    width >= 100, height >= 60, let number = w[kCGWindowNumber as String] as? CGWindowID
                else { continue }
                return Identity(pid: pid, number: number, frame: CGRect(x: x, y: y, width: width, height: height))
            }
            return nil
        }
    }
    private let id: Identity
    private let filter: SCContentFilter
    private let size: CGSize

    private init(_ window: SCWindow, _ id: Identity) {
        self.id = id
        self.filter = SCContentFilter(desktopIndependentWindow: window)
        self.size = window.frame.size
    }

    public var current: Bool { !Task.isCancelled && Identity.front(id.pid) == id }

    public static func front(pid: pid_t) async -> WindowCapture? {
        guard !Task.isCancelled, let id = Identity.front(pid) else { return nil }
        let source = await CaptureResult<WindowCapture>().wait { finish in
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, _ in
                guard let window = content?.windows.first(where: {
                    $0.windowID == id.number && $0.owningApplication?.processID == id.pid
                }), window.frame.width > 0, window.frame.height > 0 else { return finish(nil) }
                finish(WindowCapture(window, id))
            }
        }
        return source
    }

    public func image(maxWidth: Double) async -> CGImage? {
        guard maxWidth.isFinite, maxWidth >= 1, current else { return nil }
        let width = min(maxWidth, size.width * Double(filter.pointPixelScale))
        let height = (width * size.height / size.width).rounded()
        guard (1...16384).contains(width), (1...16384).contains(height),
            width * height <= 64_000_000 else { return nil }
        let image = await CaptureResult<CGImage>().wait { [self] finish in
            let configuration = SCStreamConfiguration()
            configuration.width = Int(width)
            configuration.height = Int(height)
            configuration.showsCursor = false
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { image, _ in
                finish(image)
            }
        }
        guard current else { return nil }
        return image
    }
}

/// The front window of `pid` as a JPEG for clients which require encoded data.
public func windowPicture(pid: pid_t, maxWidth: Double = 1400) async -> Data? {
    guard let source = await WindowCapture.front(pid: pid),
        let image = await source.image(maxWidth: maxWidth) else { return nil }
    return NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8])
}
