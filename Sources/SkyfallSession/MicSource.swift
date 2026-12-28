import AVFoundation
import CoreAudio
import Foundation
import SkyfallVoice

// ---------------------------------------------------------------------------
// MicSource — AVAudioEngine input, per-chunk RMS + 16 kHz resample
//
// The sink transfers the processed channel through a bounded queue to a
// serial worker. A conventional tap remains available for other formats.
//
// The input can change while listening (headphones connect, another device is
// chosen): the engine stops then, and is started again on the new one.
//
// A microphone chosen in Settings is used while it is connected. Without it
// the system's input is, until it is back.
// ---------------------------------------------------------------------------

public enum MicError: Error {
    case noInputFormat
}

/// What Settings asks of the microphone.
struct MicChoice: Equatable {
    var deviceUID: String?
    var cancelsEcho: Bool

    enum Outcome { case listen, reopen, discard }

    /// What to do with a microphone that was opened with this choice, now that
    /// it runs: the person may have changed something meanwhile.
    func outcome(enabled: Bool, wanted: MicChoice) -> Outcome {
        guard enabled else { return .discard }
        return self == wanted ? .listen : .reopen
    }
}

extension MicChoice {
    init(_ settings: VoiceSettings) {
        self.init(deviceUID: settings.inputDevice, cancelsEcho: settings.cancelsEcho)
    }
}

/// Is it echo cancellation that delivers nothing but zeros, or the microphone?
/// Zeros also come from one that is off, such as the built-in one with the lid
/// closed. So the microphone is listened to without echo cancellation before
/// that is given up.
struct EchoWatch {
    enum Verdict { case leaveOut, tryAgain, notWorking }

    /// 2 s at 16 kHz.
    static let silenceLimit = 32000

    let cancelsEcho: Bool
    /// The microphone itself may have been silent: echo cancellation gets
    /// another try when there is sound.
    private(set) var retries: Bool
    private(set) var decided = false
    private var silentSamples = 0
    private var heard = false

    static func cancelling() -> EchoWatch { EchoWatch(cancelsEcho: true, retries: false) }

    /// For the same microphone without echo cancellation. When that has
    /// delivered sound before, it does work.
    func withoutCancellation() -> EchoWatch { EchoWatch(cancelsEcho: false, retries: heard) }

    private init(cancelsEcho: Bool, retries: Bool) {
        self.cancelsEcho = cancelsEcho
        self.retries = retries
    }

    mutating func restarted() { silentSamples = 0 }

    mutating func add(samples: Int, rms: Double) -> Verdict? {
        guard !decided else { return nil }
        if rms == 0 {
            silentSamples += samples
            guard silentSamples > Self.silenceLimit else { return nil }
            silentSamples = 0
            if cancelsEcho {
                decided = true
                return .leaveOut
            }
            retries = true
            return nil
        }
        silentSamples = 0
        heard = true
        guard !cancelsEcho else { return nil }
        decided = true
        return retries ? .tryAgain : .notWorking
    }
}

final class MicSource: @unchecked Sendable {
    private var engine = AVAudioEngine()
    /// 16 kHz mono float samples, plus the chunk's RMS level.
    var onChunk: (([Float], Double) -> Void)?
    var onDiscontinuity: (() -> Void)?
    private var sink: AVAudioSinkNode?
    private var signal: DispatchSourceUserDataAdd?
    private var tapInstalled = false
    private var preferSink = true
    /// True when echo cancellation is wanted and does not work. Not while the
    /// microphone is silent, which says nothing about it.
    var onEchoCancellation: ((Bool) -> Void)?
    private var observer: NSObjectProtocol?
    private let restarts = DispatchQueue(label: "skyfall.mic.restart", qos: .userInitiated)
    private var stopped = false
    /// The UID of the chosen microphone; nil follows the system.
    private let deviceUID: String?
    private var deviceListener: AudioObjectPropertyListenerBlock?
    /// Take the Mac's own sound out of the signal: spoken replies, a video.
    private let cancelsEcho: Bool
    /// The system input it did not work with. Another one gets a new try.
    private var echoFailedOn: AudioDeviceID?
    /// Used on the tap's thread; elsewhere only while there is no tap.
    private var echoWatch: EchoWatch?
    /// Counts the starts: a verdict about an earlier one is out of date.
    private var starts = 0
    /// What `listen` set up. Not read back from the engine: with echo
    /// cancellation that names another device.
    private var setup: Setup?

    init(deviceUID: String? = nil, cancelsEcho: Bool = false) {
        self.deviceUID = deviceUID
        self.cancelsEcho = cancelsEcho
    }

    deinit { removeDeviceListener() }

    struct Setup: Equatable {
        /// nil: whatever the engine takes, which is the system's.
        var device: AudioDeviceID?
        var cancelsEcho: Bool

        /// Echo cancellation always listens to the system's input. For another
        /// microphone it is left out; `ReplyEcho` still knows the replies.
        init(
            wanted: AudioDeviceID?, systemDefault: AudioDeviceID?, cancelsEcho: Bool,
            echoFailedOn: AudioDeviceID? = nil
        ) {
            self.cancelsEcho =
                cancelsEcho && (wanted == nil || wanted == systemDefault)
                && echoFailedOn != (systemDefault ?? AudioDeviceID(kAudioObjectUnknown))
            device = self.cancelsEcho ? nil : wanted
        }
    }

    func start() throws {
        addDeviceListener()
        try restarts.sync {
            try listen()
        }
    }

    private func observeEngine(start: Int) {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            // A device handoff can queue several notices for one graph.
            // Only that graph can be restarted by its observer.
            guard let self else { return }
            restarts.async {
                guard self.starts == start else { return }
                self.restart(attemptsLeft: 5)
            }
        }
    }

    /// The device to listen to; nil leaves the choice to the engine.
    private var wantedDevice: AudioDeviceID? {
        deviceUID.flatMap { AudioInputs.device(uid: $0) ?? AudioInputs.systemDefault() }
    }

    private var currentSetup: Setup { setup(systemDefault: AudioInputs.systemDefault()) }

    private func setup(systemDefault: AudioDeviceID?) -> Setup {
        Setup(
            wanted: wantedDevice, systemDefault: systemDefault, cancelsEcho: cancelsEcho,
            echoFailedOn: echoFailedOn
        )
    }

    /// An engine set to one device no longer follows the system, and does not
    /// notice that its microphone is back.
    private static let watched = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice]

    private func addDeviceListener() {
        guard deviceUID != nil, deviceListener == nil else { return }
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            // Echo cancellation itself changes the list of devices.
            guard let self, !stopped, wantedDevice != nil, currentSetup != setup else { return }
            restart(attemptsLeft: 5)
        }
        deviceListener = listener
        for selector in Self.watched {
            var address = AudioInputs.globalAddress(selector)
            AudioObjectAddPropertyListenerBlock(AudioInputs.system, &address, restarts, listener)
        }
    }

    private func removeDeviceListener() {
        guard let listener = deviceListener else { return }
        deviceListener = nil
        for selector in Self.watched {
            var address = AudioInputs.globalAddress(selector)
            AudioObjectRemovePropertyListenerBlock(AudioInputs.system, &address, restarts, listener)
        }
    }

    private func listen() throws {
        let systemDefault = AudioInputs.systemDefault()
        let setup = setup(systemDefault: systemDefault)
        do {
            try listen(setup, systemDefault: systemDefault)
        } catch  where setup.cancelsEcho {
            // Listening without it is better than not at all.
            echoFailedOn = systemDefault ?? AudioDeviceID(kAudioObjectUnknown)
            echoWatch = nil
            stopInput()
            renewEngine()
            do {
                try listen(self.setup(systemDefault: systemDefault), systemDefault: systemDefault)
            } catch {
                // It is the microphone, which may just be connecting.
                echoFailedOn = nil
                throw error
            }
        }
    }

    private func listen(_ setup: Setup, systemDefault: AudioDeviceID?) throws {
        if engine.inputNode.isVoiceProcessingEnabled, !setup.cancelsEcho { renewEngine() }
        starts += 1
        let start = starts
        observeEngine(start: start)
        if setup.cancelsEcho { try startEchoCancellation() }
        let input = engine.inputNode
        self.setup = setup
        // Before the format is read: it is the device's.
        if let device = setup.device {
            do {
                let unit = input.auAudioUnit
                if unit.deviceID != device { try unit.setDeviceID(device) }
            }
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw MicError.noInputFormat }
        // Processed sound is on the first channel; the others are raw.
        let resampler = MicResampler(firstChannelOnly: input.isVoiceProcessingEnabled)
        if setup.cancelsEcho {
            echoWatch = .cancelling()
        } else if echoWatch?.cancelsEcho == true {
            // Another microphone, which is used without.
            echoWatch = nil
        } else {
            echoWatch?.restarted()
        }
        let undecided = echoWatch.map { !$0.decided } ?? false
        let receive: (AVAudioPCMBuffer) -> Void = { [weak self] buffer in
            guard let (samples, rms) = resampler.convert(buffer) else { return }
            if let self, let verdict = echoWatch?.add(samples: samples.count, rms: rms) {
                restarts.async { self.follow(verdict, start: start, device: systemDefault) }
            }
            self?.onChunk?(samples, rms)
        }
        // With voice processing the first channel alone is safe to use.
        // Leave multichannel device selection to the existing tap/resampler.
        if preferSink, Self.supportsSink(format, processed: input.isVoiceProcessingEnabled) {
            installSink(input, format: format, start: start, resampler: resampler, receive: receive)
        }
        if sink == nil {
            let frames = MicResampler.preferredFrames(rate: format.sampleRate)
            input.installTap(onBus: 0, bufferSize: frames, format: nil) { buffer, _ in receive(buffer) }
            tapInstalled = true
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            guard sink != nil else { throw error }
            // A graph rejected by a device must still get the conventional
            // tap with the exact same echo cancellation and input settings.
            preferSink = false
            stopInput()
            renewEngine()
            try listen(setup, systemDefault: systemDefault)
            return
        }
        // Works here: a microphone it failed on before gets a new try.
        if setup.cancelsEcho { echoFailedOn = nil }
        onEchoCancellation?(cancelsEcho && !setup.cancelsEcho && !undecided)
    }

    static func supportsSink(_ format: AVAudioFormat, processed: Bool) -> Bool {
        format.commonFormat == .pcmFormatFloat32 && !format.isInterleaved && format.channelCount > 0
            && (processed || format.channelCount == 1) && (8000...192000).contains(format.sampleRate)
    }

    private func installSink(
        _ input: AVAudioInputNode, format: AVAudioFormat, start: Int,
        resampler: MicResampler, receive: @escaping (AVAudioPCMBuffer) -> Void
    ) {
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 1),
            let block = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(MicPacketQueue.maximumFrames)),
            let storage = block.floatChannelData?[0] else { return }
        let packets = MicPacketQueue()
        let signal = DispatchSource.makeUserDataAddSource(queue: restarts)
        let node = AVAudioSinkNode { stamp, count, list in
            // No conversion, allocation, waiting, or model work on the
            // input thread. The buffers are valid only inside this call.
            if count == 0 || packets.failed { return noErr }
            let first = list.pointee.mBuffers
            let valid = list.pointee.mNumberBuffers > 0 && first.mNumberChannels == 1
                && Int(first.mDataByteSize) >= Int(count) * MemoryLayout<Float>.size
            let time = stamp.pointee
            packets.push(valid ? first.mData?.assumingMemoryBound(to: Float.self) : nil, count: Int(count),
                sampleTime: time.mFlags.contains(.sampleTimeValid) ? time.mSampleTime : nil)
            signal.add(data: 1)
            return noErr
        }
        signal.setEventHandler { [weak self] in
            guard let self, !self.stopped, self.starts == start, self.sink != nil else { return }
            // Bound the work so stop and device-change events can run.
            for _ in 0..<MicPacketQueue.capacity {
                guard packets.pop(onGap: {
                    resampler.reset()
                    self.echoWatch?.restarted()
                    self.onDiscontinuity?()
                }, { packet in
                    block.frameLength = AVAudioFrameCount(packet.count)
                    if let base = packet.baseAddress { storage.update(from: base, count: packet.count) }
                }) else { break }
                receive(block)
            }
            if packets.failed { self.useTap(start) }
        }
        self.signal = signal
        sink = node
        signal.resume()
        engine.attach(node)
        engine.connect(input, to: node, format: format)
        restarts.asyncAfter(deadline: .now() + 2) { [weak self, weak packets] in
            guard let packets, !packets.hasReceivedAudio else { return }
            self?.useTap(start)
        }
    }

    private func useTap(_ start: Int) {
        guard !stopped, start == starts, sink != nil else { return }
        preferSink = false
        restart(attemptsLeft: 5)
    }

    private func stopInput() {
        starts += 1
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        signal?.cancel()
        signal = nil
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        engine.stop()
        if let sink {
            engine.disconnectNodeInput(sink)
            engine.detach(sink)
            self.sink = nil
        }
    }

    private func follow(_ verdict: EchoWatch.Verdict, start: Int, device: AudioDeviceID?) {
        guard !stopped, start == starts else { return }
        switch verdict {
        case .leaveOut:
            echoFailedOn = device ?? AudioDeviceID(kAudioObjectUnknown)
            stopInput()
            echoWatch = echoWatch?.withoutCancellation()
            restart(attemptsLeft: 5)
        case .tryAgain:
            echoFailedOn = nil
            restart(attemptsLeft: 5)
        case .notWorking:
            onEchoCancellation?(true)
        }
    }

    /// An engine that has cancelled echo refuses to change to another device,
    /// also after that is turned off.
    private func renewEngine() {
        engine = AVAudioEngine()
    }

    private func startEchoCancellation() throws {
        let input = engine.inputNode
        guard !input.isVoiceProcessingEnabled else { return }
        try input.setVoiceProcessingEnabled(true)
        // Skyfall listens all the time: music must not stay turned down.
        input.voiceProcessingOtherAudioDuckingConfiguration = .init(
            enableAdvancedDucking: false, duckingLevel: .min
        )
    }

    private func restart(attemptsLeft: Int) {
        guard !stopped else { return }
        stopInput()
        onDiscontinuity?()
        do {
            try listen()
        } catch {
            // A device that is just connecting has no format yet.
            guard attemptsLeft > 0 else { return }
            let failedStart = starts
            restarts.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                // A configuration change may already have recovered input.
                guard let self, self.starts == failedStart else { return }
                self.restart(attemptsLeft: attemptsLeft - 1)
            }
        }
    }

    func stop() {
        removeDeviceListener()
        restarts.sync {
            stopped = true
            stopInput()
        }
    }
}

/// Turns an ordered stream of input buffers into 16 kHz mono.
///
/// The channel is chosen here, not by `AVAudioConverter`: its mixdown of three
/// or more channels is silence, and of two it halves a microphone that is
/// plugged into one of them.
final class MicResampler {
    /// Request half a 32 ms VAD window at the device's actual rate. A
    /// fixed 2400 frames took 50 ms at 48 kHz and 150 ms at 16 kHz.
    /// macOS may deliver larger buffers. Always consume frameLength and
    /// keep a single converter across callbacks, whatever the actual size.
    static func preferredFrames(rate: Double) -> AVAudioFrameCount {
        guard rate.isFinite, (8000...384000).contains(rate) else { return 2400 }
        return AVAudioFrameCount((rate * 0.016).rounded())
    }

    private static let target = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false
    )!
    private var converter: AVAudioConverter?
    private var channel = 0
    private let firstChannelOnly: Bool

    init(firstChannelOnly: Bool = false) {
        self.firstChannelOnly = firstChannelOnly
    }

    func reset() {
        converter = nil
        channel = 0
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> (samples: [Float], rms: Double)? {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0, buffer.stride == 1 else { return nil }
        let count = Int(buffer.frameLength)
        func level(_ index: Int) -> Double {
            var sum = 0.0
            for frame in 0..<count { sum += Double(data[index][frame]) * Double(data[index][frame]) }
            return (sum / Double(count)).squareRoot()
        }
        let channels = Int(buffer.format.channelCount)
        if channel >= channels { channel = 0 }
        var rms = level(channel)
        // Change only for a clearly louder one: switching between two
        // microphones that hear the same voice would cut it up.
        for other in 0..<channels where other != channel && !firstChannelOnly {
            let otherLevel = level(other)
            if otherLevel > 0.001, otherLevel > rms * 4 {
                channel = other
                rms = otherLevel
            }
        }
        let rate = buffer.format.sampleRate
        let samples = Array(UnsafeBufferPointer(start: data[channel], count: count))
        guard abs(rate - 16000) > 1 else { return (samples, rms) }
        if converter?.inputFormat.sampleRate != rate {
            guard
                let mono = AVAudioFormat(
                    commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false
                )
            else { return nil }
            converter = AVAudioConverter(from: mono, to: Self.target)
        }
        guard let converter,
            let input = AVAudioPCMBuffer(pcmFormat: converter.inputFormat, frameCapacity: buffer.frameLength),
            let output = AVAudioPCMBuffer(
                pcmFormat: Self.target, frameCapacity: AVAudioFrameCount(Double(count) * 16000 / rate) + 16
            )
        else { return nil }
        input.frameLength = buffer.frameLength
        input.floatChannelData![0].update(from: samples, count: count)
        var supplied = false
        converter.convert(to: output, error: nil) { _, status in
            guard !supplied else {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return input
        }
        return (Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength))), rms)
    }
}
