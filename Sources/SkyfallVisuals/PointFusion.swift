import Foundation
import simd

/// Reproject the visible detail onto the completed volume. The depth
/// preview carries thin features and colors that a coarse density field
/// can blur. The field supplies the surface depth and the hidden sides.
/// Only rays near a real crossing get to contribute a detail sample.
enum PointFusion {
    typealias V = SIMD3<Float>
    typealias Plane = SIMD2<Float>
    private static let count = ParticleOutput.pointCount
    private static let stride = ParticleOutput.stride
    private static let width = 128

    private struct Ray {
        var uv: Plane
        var depth: Float
        var normal: V
        var color: V
    }

    private struct Bounds {
        let center: Plane
        let span: Float
    }

    private struct Projection {
        let rays: [Ray]
        let bounds: [Bounds]
    }

    private static func projected(_ data: Data, preview: Bool) -> Projection {
        let bytes = [UInt8](data)
        let cosine: Float = preview ? 0.967 : 0.9992
        let sine: Float = preview ? 0.255 : 0.0400
        let curve: Float = (preview ? 0.28 : 0.80)/255
        var rays = [Ray]()
        var u = [Float](), v = [Float]()
        rays.reserveCapacity(count)
        u.reserveCapacity(count)
        v.reserveCapacity(count)
        for i in 0..<count {
            let k = i*stride
            func vector(_ j: Int) -> V {
                V(Float(bytes[k+j]),Float(bytes[k+j+2]),Float(bytes[k+j+1]))
            }
            let p = vector(0)-127.5
            let d = p.z*cosine+p.y*sine
            let xy = Plane(p.x,p.y*cosine-p.z*sine)/(1-curve*d)
            let n = vector(6)/127.5-1
            let normal = V(n.x,n.y*cosine-n.z*sine,n.z*cosine+n.y*sine)
            rays.append(Ray(uv:xy,depth:d,normal:normal,color:vector(3)))
            u.append(xy.x)
            v.append(xy.y)
        }
        u.sort()
        v.sort()
        // Sides can disagree at a long, very thin extremity. Try
        // different interior quantiles before trusting the outlines.
        let bounds = [16,48,128,272].map { trim in
            let a = Plane(u[trim],v[trim])
            let b = Plane(u[count-1-trim],v[count-1-trim])
            return Bounds(center:(a+b)*0.5,span:simd_reduce_max(b-a))
        }
        return Projection(rays:rays,bounds:bounds)
    }

    private static func cell(_ xy: Plane) -> Int {
        let x = max(1,min(width-2,Int((xy.x*0.25).rounded())+width/2))
        let y = max(1,min(width-2,Int((xy.y*0.25).rounded())+width/2))
        return x+width*y
    }

    static func combine(_ surface: Data, guide: Data?) -> Data {
        guard let guide, guide.count == ParticleOutput.cloudBytes, surface.count == guide.count else { return surface }
        let field = projected(surface,preview:false)
        let front = projected(guide,preview:true)
        guard front.bounds[0].span>35, field.bounds[0].span>35 else { return surface }
        var grid = [Int32](repeating:-1,count:width*width)
        for i in field.rays.indices {
            let r = field.rays[i]
            let slot = cell(r.uv)
            let other = Int(grid[slot])
            if other < 0 || r.depth > field.rays[other].depth { grid[slot] = Int32(i) }
        }
        // Coarse registration on the viewing plane. The model was
        // trained with centered crops, so prefer a modest rescaling.
        var scale: Float = 1, shift = Plane.zero
        var quality: Float = -1
        var trials: [(Float,Plane)] = [(1,.zero)]
        for (a,b) in zip(front.bounds,field.bounds) {
            let ratio = b.span/max(1,a.span)
            if (0.62...1.55).contains(ratio) {
                trials.append((ratio,b.center-a.center*ratio))
            }
        }
        for (size,offset) in trials {
            var score: Float = 0
            for i in Swift.stride(from:0,to:count,by:13) {
                let test = front.rays[i].uv*size+offset
                let center = cell(test)
                var best: Float = 25
                for y in -1...1 {
                    for x in -1...1 {
                        let j = Int(grid[center+y*width+x])
                        if j >= 0 { best = min(best,simd_distance_squared(field.rays[j].uv,test)) }
                    }
                }
                score += 1-best/25
            }
            let fit = score*min(size,1)*0.13+0.87*score
            if fit > quality {
                scale = size
                shift = offset
                quality = fit
            }
        }
        guard quality > Float(count/13)*0.52 else { return surface }
        // Keep a stratified sample of the reverse and grazing surfaces.
        var hidden = [Int]()
        for (i,r) in field.rays.enumerated() {
            let other = Int(grid[cell(r.uv)])
            if r.normal.z < 0.25 || r.depth+4 < field.rays[other].depth { hidden.append(i) }
        }
        guard hidden.count > count/8 else { return surface }
        var visible = [UInt8]()
        visible.reserveCapacity(surface.count)
        for ray in front.rays {
            let uv = ray.uv*scale+shift
            let center = cell(uv)
            var best = -1, cost = Float.infinity
            for y in -1...1 {
                for x in -1...1 {
                    let j = Int(grid[center+y*width+x])
                    guard j >= 0 else { continue }
                    let sample = field.rays[j]
                    let delta = simd_distance_squared(sample.uv,uv)
                    // At silhouettes, favor the nearest visible layer
                    // over the back of the object across a thin edge.
                    let score = delta-0.75*sample.depth
                    if delta < 46 && score < cost { best = j; cost = score }
                }
            }
            guard best >= 0 else { continue }
            let hit = field.rays[best]
            // Preserve fine relief from the preview, with the volume
            // supplying most of the depth and the lighting normals.
            let d = hit.depth+0.05*(ray.depth*scale-hit.depth)
            let xy = uv*(1-d*(0.80/255))
            let p = V(xy.x,xy.y*0.9992+d*0.04,d*0.9992-xy.y*0.04)
            let raw = ray.normal*0.40+hit.normal*0.60
            let n = raw/max(0.01,simd_length(raw))
            let normal = V(n.x,n.y*0.9992+n.z*0.04,n.z*0.9992-n.y*0.04)
            func append(_ v: V) {
                for x in [v.x,v.z,v.y] { visible.append(UInt8(clamping:Int(x.rounded()))) }
            }
            append(p+127.5)
            append(ray.color*0.93+hit.color*0.07)
            append((normal+1)*127.5)
        }
        let valid = visible.count/stride
        guard valid >= count*87/100 else { return surface }
        // Allocate about three quarters of the points to the known
        // face, while retaining at least 1,066 for the reverse side.
        let observed = min(valid,3030)
        let reverse = count-observed
        let bytes = [UInt8](surface)
        var out = [UInt8]()
        out.reserveCapacity(surface.count)
        var j = 0, k = 0
        for i in 0..<count {
            if (i+1)*observed/count > j {
                let p = (2*j+1)*valid/(2*observed)*stride
                out.append(contentsOf:visible[p..<p+stride])
                j += 1
            } else {
                let p = hidden[(2*k+1)*hidden.count/(2*reverse)]*stride
                out.append(contentsOf:bytes[p..<p+stride])
                k += 1
            }
        }
        return Data(out)
    }
}
