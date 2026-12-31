import Foundation
import MetalPerformanceShadersGraph

/// TripoSR consumes the isolated view and predicts features on three
/// perpendicular planes. The final MLP is sampled in real 3D, so the
/// back, sides, contours and occlusion can change with the camera.
extension PointGraph {
    static let pixels = 512
    static let central = 24
    static let resolution = 64

    func imageTokens() -> T {
        let x = input(1,Self.pixels,Self.pixels,3)
        let mean = vector([0.485,0.456,0.406])
        let scale = vector([0.229,0.224,0.225])
        let normalized = g.division(g.subtraction(x,mean,name:nil),scale,name:nil)
        let patches = conv(normalized,3,768,kernel:16,stride:16)
        let cls = matrix(1,1,768)
        let pos = matrix(1,197,768)
        let tokens = g.concatTensors([cls,reshape(patches,1,1024,768)],dimension:1,name:nil)
        let origin = g.sliceTensor(pos,dimension:1,start:0,length:1,name:nil)
        let points = g.sliceTensor(pos,dimension:1,start:1,length:196,name:nil)
        let mat = reshape(vector(Self.bicubic()),32,14)
        let h = dot(mat,reshape(points,14,14*768))
        let positions = dot(mat,reshape(h,32,14,768))
        let biases = g.concatTensors([origin,reshape(positions,1,1024,768)],dimension:1,name:nil)
        return encoder(add(tokens,biases),count:1025,causal:false)
    }

    // DINO's 14-square position table, interpolated at patch centres.
    private static func bicubic() -> [Float16] {
        var matrix = [Double](repeating:0,count:32*14)
        for i in 0..<32 {
            let x = (Double(i)+0.5)*14/32-0.5
            let base = Int(floor(x))
            for j in base-1...base+2 {
                let t = abs(x-Double(j))
                let weight = t < 1 ? 1-2.25*t*t+1.25*t*t*t : -0.75*t*t*t+3.75*t*t-6*t+3
                matrix[i*14+min(13,max(0,j))] += weight
            }
        }
        return matrix.map(Float16.init)
    }

    /// Keep full resolution at the center of the volume. In the
    /// surrounding annulus, alternate positions still cover the same
    /// silhouette at lower cost. A 24 by 24 plane now uses 384 queries.
    private static let kept: [Int32] = {
        let n = central
        func distance(_ i: Int) -> Int {
            let x = 2*(i%n)+1-n, y = 2*(i/n)+1-n
            return x*x+y*y
        }
        func order(_ i: Int) -> Int {
            let parity = (i%n+i/n)%2
            return parity*(n*n+1)+distance(i)
        }
        let disk = (0..<(n*n)).filter { distance($0) <= n*n }
        return disk.sorted { order($0)<order($1) }.prefix(384).sorted().map(Int32.init)
    }()

    /// Fill omitted positions from all equally near samples. Apply the
    /// fixed weights to all planes together, after the transformer.
    private static let rebuild: [Float16] = {
        let n = central, size = kept.count
        var result = [Float16](repeating:0,count:n*n*size)
        for i in 0..<(n*n) {
            var shortest = n*n
            var neighbors = [Int]()
            for (j,t) in kept.enumerated() {
                let x = i%n-Int(t)%n, y = i/n-Int(t)/n
                let d = x*x+y*y
                if d < shortest { shortest = d; neighbors = [j] }
                else if d == shortest { neighbors.append(j) }
                if d == 0 { break }
            }
            for j in neighbors { result[i*size+j] = 1/Float16(neighbors.count) }
        }
        return result
    }()

    private func gather(_ x: T,_ indices: [Int32]) -> T {
        let index = indices.withUnsafeBytes { g.constant(Data($0),shape:sizes(indices.count),dataType:.int32) }
        return g.gather(withUpdatesTensor:x,indicesTensor:index,axis:1,batchDimensions:0,name:nil)
    }

    func planeStart() -> T {
        let h = matrix(1,96,32,1024)
        let skip = center(h)
        let a = center(groupNorm(h,96,32,1024))
        let x = linear(a,1024,1024)
        return g.concatTensors([x,skip],dimension:0,name:nil)
    }

    func planeEnd() -> T {
        let side = Self.central, count = 3*Self.kept.count
        let pair = g.split(input(2,count,1024),numSplits:2,axis:0,name:nil)
        let x = pair[0], skip = pair[1]
        let up = linear(add(skip,linear(x,1024,1024)),1024,160)
        let table = reshape(vector(Self.rebuild),side*side,Self.kept.count)
        let recovered = dot(table,reshape(up,3,Self.kept.count,160))
        let subpixels = reshape(recovered,3*side,side,2,2,40)
        let arranged = g.transpose(subpixels,permutation:[0,2,1,3,4],name:nil)
        return reshape(arranged,3,2*side,2*side,40)
    }

    func planeRepeat(chunk: Int) -> T {
        let count = 3*Self.kept.count
        let context = input(1,1025,768)
        let pair = g.split(input(2,count,1024),numSplits:2,axis:0,name:nil)
        var x = pair[0]
        for _ in 0..<chunk { x = conditioned(x,context:context,count:count,width:1024,heads:16) }
        return g.concatTensors([x,pair[1]],dimension:0,name:nil)
    }

    private func center(_ x: T) -> T {
        let n = Self.central, margin = (32-n)/2
        let a = reshape(x,3,32,32,1024)
        let b = g.sliceTensor(a,dimension:1,start:margin,length:n,name:nil)
        let c = g.sliceTensor(b,dimension:2,start:margin,length:n,name:nil)
        return reshape(gather(reshape(c,3,n*n,1024),Self.kept),1,3*Self.kept.count,1024)
    }

    func volume() -> T {
        let side = Self.central*2, n = Self.resolution
        let planes = input(3,side,side,40)
        let sampled = resize(planes,n)
        // Apply the first linear projection on each plane, before
        // broadcasting into the volume. This saves a large [n³,120] buffer.
        let a = reshape(sampled,3,n*n,40)
        let b = matrix(3,40,64)
        let features = g.split(dot(a,b),numSplits:3,axis:0,name:nil)
        let xy = reshape(features[0],1,n,n,64)
        let xz = reshape(features[1],n,1,n,64)
        let yz = reshape(features[2],n,n,1,64)
        let flat = reshape(add(add(xy,xz),yz),n*n*n,64)
        var state = silu(add(flat,matrix(64)))
        for _ in 0..<8 { state = silu(linear(state,64,64)) }
        return linear(state,64,4)
    }
}
