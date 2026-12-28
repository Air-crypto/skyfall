import Foundation
import Synchronization

/// One real-time producer, one serial consumer. The input callback cannot
/// wait for the resampler, allocate a PCM buffer, or retain Apple's buffers.
/// Invalid data or overrun invalidates this entire stream. It must never
/// splice pieces of two utterances together.
public final class MicPacketQueue: @unchecked Sendable {
    public static let maximumFrames = 4096
    public static let capacity = 32
    private let frames: UnsafeMutablePointer<Float>
    private let sizes: UnsafeMutablePointer<Int>
    private let gaps: UnsafeMutablePointer<Bool>
    private var nextSample: Double? // Render thread only.
    private let producer = Atomic<Int>(0)
    private let consumer = Atomic<Int>(0)
    private let lost = Atomic<Bool>(false)

    public init() {
        let n = Self.maximumFrames * Self.capacity
        frames = .allocate(capacity: n)
        sizes = .allocate(capacity: Self.capacity)
        gaps = .allocate(capacity: Self.capacity)
        frames.initialize(repeating: 0, count: n)
        sizes.initialize(repeating: 0, count: Self.capacity)
        gaps.initialize(repeating: false, count: Self.capacity)
    }

    deinit {
        frames.deallocate()
        sizes.deallocate()
        gaps.deallocate()
    }

    public var failed: Bool { lost.load(ordering: .acquiring) }
    public var hasReceivedAudio: Bool { producer.load(ordering: .acquiring) != 0 }

    /// Called only by the serial input render callback, even on failure.
    @discardableResult public func push(_ data: UnsafePointer<Float>?, count: Int, sampleTime: Double? = nil) -> Bool {
        guard !lost.load(ordering: .relaxed) else { return false }
        let write = producer.load(ordering: .relaxed)
        guard let data, count > 0, count <= Self.maximumFrames,
            write &- consumer.load(ordering: .acquiring) < Self.capacity
        else {
            lost.store(true, ordering: .releasing)
            return false
        }
        let slot = write & (Self.capacity - 1)
        // Wall time jitters, especially on wireless devices. A jump in
        // the render sample index means missing or repeated speech.
        if let sampleTime, sampleTime.isFinite {
            gaps[slot] = nextSample.map { abs(sampleTime - $0) >= 0.5 } ?? false
            nextSample = sampleTime + Double(count)
        } else {
            gaps[slot] = false
            nextSample = nil
        }
        frames.advanced(by: slot * Self.maximumFrames).update(from: data, count: count)
        sizes[slot] = count
        producer.store(write &+ 1, ordering: .releasing)
        return true
    }

    /// The callback must finish reading before the slot is published as
    /// available. It is never called on the render thread.
    @discardableResult public func pop(onGap: () -> Void = {}, _ consume: (UnsafeBufferPointer<Float>) -> Void) -> Bool {
        let read = consumer.load(ordering: .relaxed)
        guard read != producer.load(ordering: .acquiring), !failed else { return false }
        let slot = read & (Self.capacity - 1)
        if gaps[slot] { onGap() }
        consume(UnsafeBufferPointer(start: frames.advanced(by: slot * Self.maximumFrames), count: sizes[slot]))
        consumer.store(read &+ 1, ordering: .releasing)
        return true
    }
}
