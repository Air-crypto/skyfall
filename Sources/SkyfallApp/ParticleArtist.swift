import Foundation
import Darwin
import SkyfallCore

/// One private child per active burst, one outstanding request and at most
/// one replacement. No pipe I/O, loading or waiting runs on the main actor.
final class ParticleArtist: @unchecked Sendable {
    private let queue = DispatchQueue(label: "skyfall.illustrator",qos: .utility)
    private let executable: URL
    private let points: Bool
    private struct Job {
        let query: ParticleQuery
        let receive: @Sendable (ParticleOutput) -> Void
    }
    // All mutable state lives on queue.
    private var child: Process?
    private var writer: FileHandle?
    private var reader: FileHandle?
    private var buffer = Data()
    private var current: Job?
    private var pending: Job?
    private var generation = 0
    private var warmed = false
    private var received = false
    private var cached: (ParticleQuery,ParticleOutput)?
    private var pressure: DispatchSourceMemoryPressure?
    private var constrained = false
    private var retired = false

    init(executable: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/SkyfallVisuals"), points: Bool = false) {
        self.executable = executable
        self.points = points
        // Illustration is optional. Give up the workers before allowing
        // sustained memory pressure to compete with the action session.
        let source = DispatchSource.makeMemoryPressureSource(eventMask:[.warning,.critical,.normal],queue:queue)
        source.setEventHandler { [weak self] in
            guard let self, let pressure = self.pressure else { return }
            self.constrained = !pressure.data.intersection([.warning,.critical]).isEmpty
            if self.constrained {
                self.pending = nil
                self.fail()
            }
        }
        pressure = source
        source.resume()
    }

    deinit { pressure?.cancel() }

    #if SKYFALL_TEST_POWER
    var runningForTest: Bool { queue.sync { child?.isRunning == true } }
    #endif

    func submit(_ query: ParticleQuery, receive: @escaping @Sendable (ParticleOutput) -> Void) {
        queue.async {
            guard !self.constrained else {
                receive(ParticleOutput(id:query.id,plan:"",finished:true))
                return
            }
            let forward: @Sendable (ParticleOutput) -> Void = { reply in
                receive(ParticleOutput(id:query.id,plan:reply.plan,finished:reply.finished,directed:reply.directed,field:reply.field,artwork:reply.artwork,cloud:reply.cloud))
            }
            if let (prior,reply) = self.cached, prior.matches(query) {
                self.pending = nil
                forward(reply)
                return
            }
            // Recognition often updates only punctuation before committing.
            // Keep the live decode but attach it to the latest revision.
            if !self.retired, let job = self.current, job.query.matches(query) {
                self.current = Job(query:job.query,receive:forward)
                self.pending = nil
                return
            }
            self.pending = Job(query:query,receive:receive)
            // The 3D worker can cancel between inference stages.
            // Send replacements immediately, ignoring older ticket numbers.
            if self.points { self.current = nil }
            self.advance()
        }
    }

    func warm() {
        queue.async {
            guard !self.constrained, !self.warmed, self.child == nil, self.current == nil else { return }
            do {
                try self.start()
                let empty = ParticleQuery(id:0,sketch:false,words:"",previous:nil)
                var bytes = try JSONEncoder().encode(empty)
                bytes.append(10)
                try self.writer?.write(contentsOf:bytes)
                self.warmed = true
                self.releaseWhenIdle()
            } catch { self.close() }
        }
    }

    func clear(stop: Bool = false, purge: Bool = false) {
        queue.async {
            self.pending = nil
            if purge {
                self.cached = nil
                if !self.points, self.current != nil {
                    // Finish the in-flight token stream silently. Its
                    // contents no longer belong to a visible scene.
                    self.retired = true
                }
            }
            if stop { self.close() }
            else if self.points && self.current != nil {
                self.current = nil
                do {
                    let cancel = ParticleQuery(id:0,sketch:false,words:"cancel",previous:nil)
                    var bytes = try JSONEncoder().encode(cancel)
                    bytes.append(10)
                    try self.writer?.write(contentsOf:bytes)
                    self.advance()
                } catch { self.close() }
            }
        }
    }

    private func start() throws {
        if points, !ParticleOutput.possiblePack(modelRoot().appendingPathComponent(ParticleOutput.shapeFile)) {
            throw CocoaError(.fileNoSuchFile)
        }
        let app = Process(), input = Pipe(), output = Pipe()
        app.executableURL = executable
        if points { app.arguments = ["--points"] }
        app.qualityOfService = .utility
        app.standardInput = input
        app.standardOutput = output
        app.standardError = FileHandle.nullDevice
        let file = input.fileHandleForWriting
        guard fcntl(file.fileDescriptor,F_SETNOSIGPIPE,1) != -1 else { throw CocoaError(.fileWriteUnknown) }
        try app.run()
        child = app
        writer = file
        let source = output.fileHandleForReading
        reader = source
        source.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            self?.queue.async { [weak self] in
                guard let self, self.reader === handle else { return }
                self.read(data)
            }
        }
    }

    private func read(_ data: Data) {
        guard !data.isEmpty, buffer.count+data.count < 131072 else { fail(); return }
        buffer.append(data)
        while let index = buffer.firstIndex(of: 10) {
            let row = Data(buffer[..<index])
            buffer.removeSubrange(...index)
            guard let reply = try? JSONDecoder().decode(ParticleOutput.self,from: row),
                reply.plan.utf8.count <= ParticleOutput.byteBudget, let job = current, job.query.id == reply.id,
                reply.cloud == nil || (points && reply.cloud?.count == ParticleOutput.cloudBytes)
            else { continue }
            received = true
            if let next = pending {
                // A longer *verbatim prefix* can use the first program
                // while its additional clauses are being planned. A
                // correction or different request never inherits it.
                if !retired, reply.directed == true && next.query.extends(job.query) {
                    // When the user speaks faster than a decode, seed the
                    // waiting edit from the completed geometry on this queue.
                    if reply.finished, reply.artwork == true, next.query.canvas == nil,
                       let summary = VisualCanvas.parse(reply.plan)?.context {
                        var query = next.query
                        query.canvas = summary
                        pending = Job(query:query,receive:next.receive)
                    }
                    next.receive(ParticleOutput(id:next.query.id,plan:reply.plan,finished:false,directed:true,
                        field:reply.field,artwork:reply.artwork,prefixWords:job.query.words))
                }
            } else if !retired { job.receive(reply) }
            if reply.finished {
                if !retired, reply.directed == true, !reply.plan.isEmpty || reply.cloud != nil { cached = (job.query,reply) }
                current = nil
                advance()
            }
        }
    }

    private func releaseWhenIdle() {
        let ticket = generation
        queue.asyncAfter(deadline: .now()+45) { [weak self] in
            guard let self, self.generation == ticket, self.current == nil else { return }
            self.close()
        }
    }

    private func advance() {
        guard current == nil else { return }
        generation &+= 1
        let ticket = generation
        guard let job = pending else {
            releaseWhenIdle()
            return
        }
        current = job
        retired = false
        pending = nil
        do {
            let cold = child == nil
            if cold { try start() }
            var data = try JSONEncoder().encode(job.query)
            data.append(10)
            guard let writer, data.count <= 4096 else { throw CocoaError(.fileWriteUnknown) }
            try writer.write(contentsOf: data)
            // The first CoreAI graph compilation after an OS/runtime
            // change can take much longer than subsequent warm requests.
            queue.asyncAfter(deadline: .now()+(cold || !received ? 75 : 16)) { [weak self] in
                if self?.generation == ticket { self?.fail() }
            }
        } catch { fail() }
    }

    private func fail() {
        if !retired, let job = current, pending == nil {
            job.receive(ParticleOutput(id: job.query.id,plan: "",finished: true))
        }
        close()
        if pending != nil { advance() }
    }

    private func close() {
        generation &+= 1
        cached = nil
        warmed = false
        retired = false
        received = false
        reader?.readabilityHandler = nil
        try? writer?.close()
        writer = nil
        reader = nil
        buffer = Data()
        // Idle helpers exit on EOF. Terminate in-flight generation on pause.
        if let process = child, process.isRunning { process.terminate() }
        child = nil
        current = nil
    }
}
