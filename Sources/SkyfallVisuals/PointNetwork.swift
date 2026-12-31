import Foundation
import Metal
import MetalPerformanceShadersGraph

/// One completely local, bounded caption-to-volume pipeline. No drawing
/// work on the UI, recognition or action queues. No prompt, mask, RGB
/// image or point cloud is written to disk.
final class PointNetwork {
    private let queue: MTLCommandQueue
    private let text: PointText
    private let view, image, start, transformer, end, volume, depth: PointPass

    init(file: URL) throws {
        guard let device = MTLCreateSystemDefaultDevice(), let q = device.makeCommandQueue() else {
            throw CocoaError(.featureUnsupported)
        }
        queue = q
        let weights = try PointWeights(file:file)
        text = PointText(weights)
        view = try PointPass(weights,device:device) { $0.view() }
        image = try PointPass(weights,device:device) { $0.imageTokens() }
        start = try PointPass(weights,device:device) { $0.planeStart() }
        transformer = try PointPass(weights,device:device,repetitions:8) { $0.planeRepeat(chunk:2) }
        end = try PointPass(weights,device:device) { $0.planeEnd() }
        volume = try PointPass(weights,device:device) { $0.volume() }
        depth = try PointPass(weights,device:device) { $0.distance() }
        guard weights.complete else { throw CocoaError(.fileReadCorruptFile) }
    }

    func generate(_ subject: String,preview: ((Data) throws -> Void)? = nil,cancelled: () -> Bool) throws -> Data? {
        try autoreleasepool {
            let n = PointGraph.viewSize, side = PointGraph.pixels, grid = PointGraph.resolution
            let article = subject.first.map { "aeiou".contains($0) } == true ? "an" : "a"
            let prompt = "single small detailed miniature of \(article) \(subject), full view, natural vibrant colors, product photography, white background"
            let recovery = "isometric 3d model of \(subject), isolated, full view, white background"
            // A view filling the entire frame can defeat foreground
            // extraction. Reframe once, then leave the live scene alone.
            for caption in [prompt,recovery] {
                guard !cancelled() else { return nil }
                let input = try text.input(caption,queue)
                let result = try view.run(queue,input)
                guard !cancelled() else { return nil }
                let rgb = try PointPass.read(result,count:n*n*3)
                guard let cutout = PointMask.isolate(rgb,allowFallback:caption == recovery) else { continue }
                guard !cancelled() else { return nil }
                let frame = try PointPass.data(cutout.rgb,[1,side,side,3],queue)
                let early = try depth.run(queue,frame)
                let size = PointGraph.depthSize
                var guide: Data?
                if let preview, !cancelled() {
                    let distances = try PointPass.read(early,count:size*size)
                    if let surface = PointSampler.visible(cutout,depth:distances,side:size) {
                        guide = surface
                        try preview(surface)
                    }
                }
                guard !cancelled() else { return nil }
                let h = try image.run(queue,frame)
                var planes = try start.run(queue)
                for slot in transformer.slots {
                    guard !cancelled() else { return nil }
                    planes = try transformer.run(queue,h,planes,slot:slot)
                }
                guard !cancelled() else { return nil }
                let decoded = try end.run(queue,planes)
                let values = try volume.run(queue,decoded)
                guard !cancelled() else { return nil }
                let field = try PointPass.read(values,count:grid*grid*grid*4)
                guard let surface = PointSampler.surface(field,side:grid), !cancelled() else { return nil }
                return PointFusion.combine(surface,guide:guide)
            }
            return nil
        }
    }
}
