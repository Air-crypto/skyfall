import Foundation
import MetalPerformanceShadersGraph

/// Depth Anything V2 Small. Lift the visible surface while the other
/// network reconstructs the volume. Sample only the depth needed for
/// a 320-point panel and reuse the same encoder block operations.
extension PointGraph {
    static let depthPatches = 24
    static let depthSize = depthPatches*8

    func distance() -> T {
        let n = Self.depthPatches, count = n*n+1
        let x = input(1,Self.pixels,Self.pixels,3)
        let rgb = resize(x,n*14)
        let y = g.subtraction(rgb,vector([0.485,0.456,0.406]),name:nil)
        let value = g.division(y,vector([0.229,0.224,0.225]),name:nil)
        let pixels = conv(value,3,384,kernel:14,stride:14)
        let cls = matrix(1,1,384)
        let positions = matrix(1,1370,384)
        let origin = g.sliceTensor(positions,dimension:1,start:0,length:1,name:nil)
        let grid = g.sliceTensor(positions,dimension:1,start:1,length:1369,name:nil)
        let patches = resize(reshape(grid,1,37,37,384),n)
        let tokens = g.concatTensors([cls,reshape(pixels,1,n*n,384)],dimension:1,name:nil)
        let pos = g.concatTensors([origin,reshape(patches,1,n*n,384)],dimension:1,name:nil)
        var state = add(tokens,pos)
        var features = [T]()
        for i in 1...12 {
            state = block(state,count:count,width:384,epsilon:1e-6,scaled:true)
            if i%3 == 0 {
                let layer = norm(state,384,epsilon:1e-6)
                let image = g.sliceTensor(layer,dimension:1,start:1,length:n*n,name:nil)
                features.append(reshape(image,1,n,n,384))
            }
        }
        var scales = [T]()
        for (i,layer) in features.enumerated() {
            let channels = 48 << i
            var z = conv(layer,384,channels,kernel:1)
            if i < 2 {
                let up = 4 >> i
                let a = linear(reshape(z,n*n,channels),channels,up*up*channels)
                let b = reshape(a,n,n,up,up,channels)
                let c = g.transpose(b,permutation:[0,2,1,3,4],name:nil)
                z = reshape(c,1,up*n,up*n,channels)
            } else if i == 3 {
                z = conv(z,384,384,stride:2)
            }
            scales.append(conv(z,channels,64))
        }

        func enhance(_ z: T) -> T {
            let hidden = conv(relu(z),64,64)
            return add(z,conv(relu(hidden),64,64))
        }
        var out = scales[3]
        for i in 0..<4 {
            if i > 0 { out = add(out,enhance(scales[3-i])) }
            let side = n << i
            let large = g.resize(enhance(out),size:sizes(side,side),mode:.bilinear,
                                 centerResult:false,alignCorners:true,layout:.NHWC,name:nil)
            out = conv(large,64,64,kernel:1)
        }
        let condensed = conv(out,64,32)
        return relu(conv(relu(conv(condensed,32,32)),32,1,kernel:1))
    }
}
