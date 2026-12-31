import Foundation
import Metal

/// An optional Metal preview path for a single, authenticated Parakeet
/// export. The bundled recognizer still owns the final transcript. All
/// scratch buffers belong to this recognizer, which serializes previews.
final class ParakeetMetal {
    private typealias Buffer = MTLBuffer
    private typealias Pipeline = MTLComputePipelineState
    private static let capacity = 96

    private struct Projection {
        struct Parameters {
            var width: UInt32
            var outputs: UInt32
            var zero: Float
            var scale: Float
        }
        let weights: Buffer
        let shape: Parameters
    }

    private struct Affine {
        let w, b: Buffer
    }

    private struct FeedForward {
        let norm: Affine
        let expand, reduce: Projection
    }

    private struct Block {
        let first, second: FeedForward
        let attention, convolution, depthwise, output: Affine
        let u, v, positions: Buffer
        let query, key, value, mix, expand, reduce: Projection
    }

    private struct Ops {
        let pack, tiles, multiply, qkv, norm, residual, swish, gated, depthwise: Pipeline
        let scores, attention, stem, stride, linear, relu, finish, bias: Pipeline

        init(_ device: MTLDevice) throws {
            let options = MTLCompileOptions()
            options.mathMode = .safe
            let library = try device.makeLibrary(source: parakeetKernels, options: options)
            func make(_ name: String) throws -> Pipeline {
                guard let fn = library.makeFunction(name: name) else { throw ParakeetError.unsupported }
                let p = try device.makeComputePipelineState(function: fn)
                guard p.threadExecutionWidth == 32, p.maxTotalThreadsPerThreadgroup >= 256
                else { throw ParakeetError.unsupported }
                return p
            }
            pack = try make("packweights")
            tiles = try make("activationTiles")
            multiply = try make("projectTiles")
            qkv = try make("attentionTiles")
            norm = try make("norm")
            residual = try make("residual")
            swish = try make("swish")
            gated = try make("gated")
            depthwise = try make("depthwise")
            scores = try make("scores")
            attention = try make("attention")
            stem = try make("stem")
            stride = try make("stride2")
            linear = try make("linear256")
            relu = try make("add_relu")
            finish = try make("finish_conv")
            bias = try make("pre_bias")
        }
    }

    private struct Work {
        let input, state, next, norm, wide, add, q, k, v, score, attended, point, gate, conv: Buffer
        let temp1, temp2, packed: Buffer

        init(_ device: MTLDevice) throws {
            let size = capacity * 4096
            func make(_ n: Int, shared: Bool = false) throws -> Buffer {
                guard
                    let b = device.makeBuffer(length: n, options: shared ? .storageModeShared : .storageModePrivate)
                else { throw ParakeetError.unavailable }
                return b
            }
            input = try make(size, shared: true)
            state = try make(size, shared: true)
            next = try make(size)
            norm = try make(size)
            wide = try make(4 * size)
            add = try make(size)
            q = try make(size)
            k = try make(size)
            v = try make(size)
            score = try make(8 * capacity * capacity * 4)
            attended = try make(size)
            point = try make(2 * size)
            gate = try make(size)
            conv = try make(size)
            temp1 = try make(64 * size)
            temp2 = try make(16 * size)
            packed = try make(2 * size)
        }
    }

    private struct Pass {
        let command: MTLCommandBuffer
        let e: MTLComputeCommandEncoder
        let op: Ops
        let x: Work

        init(_ queue: MTLCommandQueue, _ ops: Ops, _ work: Work) throws {
            guard let command = queue.makeCommandBuffer(), let e = command.makeComputeCommandEncoder()
            else { throw ParakeetError.unavailable }
            self.command = command
            self.e = e
            self.op = ops
            self.x = work
        }

        func finish() throws {
            e.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            guard command.status == .completed, command.error == nil else { throw ParakeetError.failed }
        }

        func use(_ pipeline: Pipeline, _ args: Buffer...) {
            e.setComputePipelineState(pipeline)
            for (i, b) in args.enumerated() { e.setBuffer(b, offset: 0, index: i) }
        }

        func scalar<T>(_ arg: T, _ index: Int) {
            var value = arg
            withUnsafeBytes(of: &value) { bytes in
                if let ptr = bytes.baseAddress { e.setBytes(ptr, length: bytes.count, index: index) }
            }
        }

        func launch(_ groups: Int, _ threads: Int = 256, rows: Int = 1) {
            e.dispatchThreadgroups(
                MTLSize(width: groups, height: rows, depth: 1),
                threadsPerThreadgroup: MTLSize(width: threads, height: 1, depth: 1))
        }

        // The preview uses the pinned int8 weights with half-precision
        // activations. No per-tensor extrema pass or activation rounding
        // to eight bits. Accumulations and layer state remain in Float.
        func packInput(_ src: Buffer, _ frames: Int, width: Int = 1024) {
            use(op.tiles, src, x.packed)
            scalar(SIMD2<UInt32>(UInt32(width), UInt32(frames)), 2)
            launch(((frames + 7) / 8) * (width / 64))
        }

        func project(_ p: Projection, _ dst: Buffer, _ frames: Int) {
            use(op.multiply, x.packed, p.weights, dst)
            scalar(p.shape, 3)
            launch(Int(p.shape.outputs) / 16, rows: (frames + 7) / 8)
        }

        func subsample(_ filters: [Affine], _ initial: Projection, _ bias: Buffer, count: Int, frames: Int) {
            let first = (count + 1) / 2
            let middle = (count + 3) / 4
            use(op.stem, x.input, filters[0].w, filters[0].b, x.temp1)
            scalar(UInt32(count), 4)
            launch(first * 64)
            for (j, rows, cols) in [(1, first, 64), (3, middle, 32)] {
                let cells = ((rows + 1) / 2) * (cols / 2)
                use(op.stride, x.temp1, filters[j].w, filters[j].b, x.temp2)
                scalar(SIMD2(UInt32(rows), UInt32(cols)), 4)
                launch(cells)
                use(op.linear, x.temp2, filters[j + 1].w, x.temp1)
                launch(4, 128, rows: cells / 16)
                if j == 1 {
                    use(op.relu, x.temp1, filters[j + 1].b)
                } else {
                    use(op.finish, x.temp1, filters[j + 1].b, x.temp2)
                }
                launch(cells)
            }
            packInput(x.temp2, frames, width: 4096)
            project(initial, x.state, frames)
            use(op.bias, x.state, bias)
            launch(frames)
        }

        func apply(_ block: Block, to state: Buffer, output: Buffer, frames: Int) {
            func normalize(_ parameters: Affine, into dest: Buffer) {
                use(op.norm, state, parameters.w, parameters.b, dest)
                launch(frames)
            }
            func residual(_ scale: Float) {
                use(op.residual, state, x.add)
                scalar(scale, 2)
                launch(frames)
            }
            func feed(_ f: FeedForward) {
                normalize(f.norm, into: x.norm)
                packInput(x.norm, frames)
                project(f.expand, x.wide, frames)
                use(op.swish, x.wide)
                launch(frames * 4)
                packInput(x.wide, frames, width: 4096)
                project(f.reduce, x.add, frames)
                residual(0.5)
            }
            feed(block.first)
            normalize(block.attention, into: x.norm)
            packInput(x.norm, frames)
            // The three 1024-wide attention projections read the same
            // normalized input. Dispatch them together with separate scales.
            use(op.qkv, x.packed, block.query.weights, block.key.weights, block.value.weights,
                x.q, x.k, x.v)
            scalar(block.query.shape, 7)
            scalar(block.key.shape, 8)
            scalar(block.value.shape, 9)
            launch(3 * (1024 / 16), rows: (frames + 7) / 8)
            use(op.scores, x.q, x.k, block.positions, block.u, block.v, x.score)
            e.setBufferOffset((capacity - frames) * 4096, index: 2)
            scalar(UInt32(frames), 6)
            launch(frames * frames)
            use(op.attention, x.score, x.v, x.attended)
            scalar(UInt32(frames), 3)
            launch(frames)
            packInput(x.attended, frames)
            project(block.mix, x.add, frames)
            residual(1)
            normalize(block.convolution, into: x.norm)
            packInput(x.norm, frames)
            project(block.expand, x.point, frames)
            use(op.gated, x.point, x.gate)
            launch(frames)
            use(op.depthwise, x.gate, block.depthwise.w, block.depthwise.b, x.conv)
            scalar(UInt32(frames), 4)
            launch(frames)
            use(op.swish, x.conv)
            launch(frames)
            packInput(x.conv, frames)
            project(block.reduce, x.add, frames)
            residual(1)
            feed(block.second)
            normalize(block.output, into: output)
        }
    }

    private let ops: Ops
    private let work: Work
    private let queue: MTLCommandQueue
    private let layers: [Block]
    private let initial: Projection
    private let initialBias: Buffer
    private let filters: [Affine]
    private let frames: ParakeetFrames
    private let prediction: ParakeetPrediction

    init(directory: URL, library: SherpaLibrary) throws {
        guard let device = MTLCreateSystemDefaultDevice(), device.hasUnifiedMemory, device.supportsFamily(.apple7),
            let queue = device.makeCommandQueue(), let frames = ParakeetFrames()
        else { throw ParakeetError.unavailable }
        let ops = try Ops(device)
        let work = try Work(device)
        self.ops = ops
        self.work = work
        self.frames = frames
        self.queue = queue
        prediction = try ParakeetPrediction(directory: directory, library: library)
        let model = try ParakeetModel(directory: directory)
        func buffer(_ range: Range<Int>) throws -> Buffer {
            try model.bytes.withUnsafeBytes { b in
                guard let base = b.baseAddress,
                    let input = device.makeBuffer(
                        bytes: base + range.lowerBound, length: range.count, options: .storageModeShared)
                else { throw ParakeetError.unavailable }
                return input
            }
        }
        func floats(_ name: String, _ shape: [Int]) throws -> Buffer {
            try buffer(model.floats(name, shape: shape))
        }
        func pack(_ pass: Pass, _ name: String, _ width: Int, _ outputs: Int, conv: Bool = false) throws
            -> Projection
        {
            let p = try model.projection(name, width, outputs, conv: conv)
            let src = try buffer(p.weights)
            guard let dst = device.makeBuffer(length: p.weights.count, options: .storageModePrivate)
            else { throw ParakeetError.unavailable }
            pass.use(ops.pack, src, dst)
            pass.scalar(SIMD4<UInt32>(UInt32(width), UInt32(outputs), conv ? 1 : 0, 0), 2)
            pass.launch(p.weights.count / 64, 32)
            let params = Projection.Parameters(
                width: UInt32(width), outputs: UInt32(outputs), zero: p.zero, scale: p.scale)
            return Projection(weights: dst, shape: params)
        }
        let first = try Pass(queue, ops, work)
        initial = try pack(first, "/pre_encode/out", 4096, 1024)
        initialBias = try floats("pre_encode.out.bias", [1024])
        filters = try [0, 2, 3, 5, 6].map { i in
            let name = "pre_encode.conv.\(i)"
            return try Affine(
                w: floats(name + ".weight", i == 3 || i == 6 ? [256, 256, 1, 1] : [256, 1, 3, 3]),
                b: floats(name + ".bias", [256]))
        }
        // Every supported slice contains both extrema of the same relative
        // position table. Project it once with the original INT8 parameters.
        let table = try model.floats("positions", shape: [1, 9999, 1024])
        let center = table.lowerBound + 4999 * 4096
        let positions = try buffer((center - (Self.capacity - 1) * 4096)..<(center + Self.capacity * 4096))
        try first.finish()

        layers = try (0..<24).map { index in
            try autoreleasepool {
                try Task.checkCancellation()
                let pass = try Pass(queue, ops, work)
                let path = "/layers.\(index)/"
                let prefix = "layers.\(index)."
                func norm(_ key: String) throws -> Affine {
                    let root = prefix + "norm_" + key
                    return try Affine(w: floats(root + ".weight", [1024]), b: floats(root + ".bias", [1024]))
                }
                func feed(_ n: Int) throws -> FeedForward {
                    let f = "feed_forward\(n)"
                    return try FeedForward(
                        norm: norm(f), expand: pack(pass, path + f + "/linear1", 1024, 4096),
                        reduce: pack(pass, path + f + "/linear2", 4096, 1024))
                }
                func attention(_ name: String) throws -> Projection {
                    try pack(pass, path + "self_attn/linear_" + name, 1024, 1024)
                }
                let depth = try model.depthwise(index)
                let transposed = try buffer(depth.0)
                let matrix = transposed.contents().assumingMemoryBound(to: Float.self)
                model.bytes.withUnsafeBytes { src in
                    for channel in 0..<1024 {
                        for j in 0..<9 {
                            matrix[j * 1024 + channel] = src.loadUnaligned(
                                fromByteOffset: depth.0.lowerBound + 4 * (channel * 9 + j), as: Float.self)
                        }
                    }
                }
                let depthwise = try Affine(w: transposed, b: buffer(depth.1))
                let positionMap = try attention("pos")
                guard
                    let relative = device.makeBuffer(length: 2 * Self.capacity * 4096, options: .storageModePrivate)
                else { throw ParakeetError.unavailable }
                pass.packInput(positions, 2 * Self.capacity - 1)
                pass.project(positionMap, relative, 2 * Self.capacity - 1)
                let block = try Block(
                    first: feed(1), second: feed(2), attention: norm("self_att"), convolution: norm("conv"),
                    depthwise: depthwise, output: norm("out"),
                    u: floats(prefix + "self_attn.pos_bias_u", [8, 128]),
                    v: floats(prefix + "self_attn.pos_bias_v", [8, 128]),
                    positions: relative, query: attention("q"), key: attention("k"), value: attention("v"),
                    mix: attention("out"),
                    expand: pack(pass, path + "conv/pointwise_conv1", 1024, 2048, conv: true),
                    reduce: pack(pass, path + "conv/pointwise_conv2", 1024, 1024, conv: true))
                try pass.finish()
                return block
            }
        }
    }

    func recognize(_ samples: [Float], silence: Int) throws -> RecognizedSpeech? {
        try autoreleasepool {
            let ptr = work.input.contents().assumingMemoryBound(to: Float.self)
            guard
                let count = frames.write(
                    samples, silence: silence, to: .init(start: ptr, count: work.input.length / 4))
            else { return nil }
            let length = (count + 7) / 8
            guard (8...Self.capacity).contains(length) else { return nil }
            let pass = try Pass(queue, ops, work)
            pass.subsample(filters, initial, initialBias, count: count, frames: length)
            var state = work.state
            var next = work.next
            for layer in layers {
                pass.apply(layer, to: state, output: next, frames: length)
                swap(&state, &next)
            }
            try pass.finish()
            let encoded = work.state.contents().assumingMemoryBound(to: Float.self)
            return try prediction.read(
                .init(start: encoded, count: length * 1024), samples: samples.count, silence: silence)
        }
    }
}
