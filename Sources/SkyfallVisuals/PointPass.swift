import Foundation
import Metal
import MetalPerformanceShadersGraph

/// Compile each stage once. Passing device tensors to the next stage
/// avoids CPU copies of the feature maps. A stage is also a boundary
/// at which a newer description can take over.
struct PointPass {
    typealias Values = MPSGraphTensorData
    private let model: MPSGraphExecutable
    private let order: [Int]
    private let weights: [[Values]]
    var slots: Range<Int> { weights.indices }

    init(_ source: PointWeights, device: MTLDevice, repetitions: Int = 1,
         make: (PointGraph) -> MPSGraphTensor) throws {
        let graph = PointGraph(source)
        graph.shared = repetitions > 1
        let target = make(graph)
        let all = graph.inputs+graph.parameters
        let shapes = Dictionary(uniqueKeysWithValues:all.map {
            ($0,MPSGraphShapedType(shape:$0.shape,dataType:.float16))
        })
        let descriptor = MPSGraphCompilationDescriptor()
        descriptor.optimizationLevel = .level0
        model = graph.g.compile(with:MPSGraphDevice(mtlDevice:device),feeds:shapes,targetTensors:[target],
                                targetOperations:nil,compilationDescriptor:descriptor)
        let feeds = model.feedTensors ?? all
        order = feeds.compactMap { all.firstIndex(of:$0) }
        guard order.count == all.count else { throw CocoaError(.coderInvalidValue) }
        var table = [[Values]]()
        for _ in 0..<repetitions {
            var row = [Values]()
            for p in graph.parameters {
                guard let dims = p.shape else { throw CocoaError(.coderInvalidValue) }
                let bytes = dims.reduce(2) { $0 * $1.intValue }
                guard let buffer = source.read(bytes).withUnsafeBytes({ raw in
                    device.makeBuffer(bytes:raw.baseAddress!,length:bytes,options:.storageModeShared)
                }) else { throw CocoaError(.featureUnsupported) }
                row.append(Values(buffer,shape:dims,dataType:.float16))
            }
            table.append(row)
        }
        weights = table
    }

    func run(_ q: MTLCommandQueue,_ inputs: Values...,slot: Int = 0) throws -> Values {
        let args = inputs+weights[slot]
        guard args.count == order.count,
              let result = model.run(with:q,inputs:order.map { args[$0] },results:nil,executionDescriptor:nil).first
        else { throw CocoaError(.coderInvalidValue) }
        return result
    }

    static func data(_ a: [Float16],_ shape: [Int],_ q: MTLCommandQueue) throws -> Values {
        guard shape.reduce(1,*) == a.count, let buffer = a.withUnsafeBytes({ bytes in
            q.device.makeBuffer(bytes:bytes.baseAddress!,length:bytes.count,options:.storageModeShared)
        }) else { throw CocoaError(.featureUnsupported) }
        return Values(buffer,shape:shape.map { NSNumber(value:$0) },dataType:.float16)
    }

    static func read(_ result: Values,count: Int) throws -> [Float16] {
        guard result.dataType == .float16, result.shape.reduce(1,{ $0*$1.intValue }) == count
        else { throw CocoaError(.coderInvalidValue) }
        var values = [Float16](repeating:0,count:count)
        values.withUnsafeMutableBytes { result.mpsndarray().readBytes($0.baseAddress!,strideBytes:nil) }
        return values
    }
}

struct PointText {
    private let tokenizer: PointTokenizer
    private let table: Data

    init(_ weights: PointWeights) {
        tokenizer = PointTokenizer(weights)
        table = Data(weights.read(49408*768*2))
    }
    func input(_ text: String,_ queue: MTLCommandQueue) throws -> PointPass.Values {
        let ids = tokenizer.tokens(text)
        var rows = [Float16](repeating:0,count:PointTokenizer.length*768)
        rows.withUnsafeMutableBytes { out in
            table.withUnsafeBytes { data in
                for (i,id) in ids.enumerated() {
                    out.baseAddress!.advanced(by:i*1536).copyMemory(from:data.baseAddress!.advanced(by:id*1536),byteCount:1536)
                }
            }
        }
        return try PointPass.data(rows,[1,PointTokenizer.length,768],queue)
    }
}
