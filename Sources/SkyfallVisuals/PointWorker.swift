import Foundation
import SkyfallCore

// A single-slot mailbox keeps GPU work bounded even during fast speech.
// A replacement invalidates the current pass at the next model stage.
private final class PointMailbox: @unchecked Sendable {
    struct Job {
        let ticket: UInt64
        let query: ParticleQuery
    }
    private let condition = NSCondition()
    private var counter: UInt64 = 0
    private var stopped = false
    private var newest: Job?

    func readInput() {
        while let line = readLine(), line.utf8.count <= 1024,
              let request = try? JSONDecoder().decode(ParticleQuery.self,from:Data(line.utf8)) {
            condition.lock()
            counter &+= 1
            newest = Job(ticket:counter,query:request)
            condition.signal()
            condition.unlock()
        }
        condition.lock()
        stopped = true
        condition.signal()
        condition.unlock()
    }

    func next() -> Job? {
        condition.lock()
        defer { condition.unlock() }
        while !stopped && newest == nil { condition.wait() }
        let job = newest
        newest = nil
        return job
    }

    func superseded(_ job: Job) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        return counter != job.ticket
    }
}

enum PointWorker {
    static func run() throws {
        let mailbox = PointMailbox()
        DispatchQueue.global(qos:.utility).async { mailbox.readInput() }
        let file = modelRoot().appendingPathComponent(ParticleOutput.shapeFile)
        let model = try autoreleasepool { try PointNetwork(file:file) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        while let job = mailbox.next() {
            let query = job.query
            if query.id == 0 {
                // Compile on activation. A real caption can interrupt
                // this warm-up at any subsequent inference stage.
                if query.words.isEmpty {
                    _ = try model.generate("sculpture",cancelled:{ mailbox.superseded(job) })
                }
                continue
            }
            var result = ParticleOutput(id:query.id,plan:"",finished:true,directed:true)
            func emit(_ output: ParticleOutput) throws {
                guard !mailbox.superseded(job) else { return }
                var data = try encoder.encode(output)
                data.append(10)
                try FileHandle.standardOutput.write(contentsOf:data)
            }
            if let name = ParticleQuery.caption(query.words) {
                result.cloud = try model.generate(name,preview:{ surface in
                    try emit(ParticleOutput(id:query.id,plan:"",finished:false,directed:true,cloud:surface))
                },cancelled:{ mailbox.superseded(job) })
            }
            try emit(result)
        }
    }
}
