import Foundation
import simd

/// Sample the implicit isosurface rather than turning the internal view
/// into a billboard. Each crossing carries its interpolated colour and a
/// normal computed from the volume gradient, including on the far side.
enum PointSampler {
    typealias V = SIMD3<Float>
    private struct Crossing {
        let edge: Int
        let axis: Int
        let fraction: Float
    }

    static func surface(_ field: [Float16],side n: Int) -> Data? {
        guard n > 4, n <= 96, field.count == 4*n*n*n else { return nil }
        let plane = n*n, total = n*plane, iso: Float = 4.218876 // 1 + log(25)
        var d = [Float](repeating:0,count:total)
        var occupied = [UInt8](repeating:0,count:total)
        for i in 0..<total {
            let value = Float(field[4*i])
            guard value.isFinite else { return nil }
            d[i] = value
            if value > iso { occupied[i] = 1 }
        }
        let strides = [1,n,plane]
        // Discard isolated flecks without dropping small legitimate
        // components such as a wheel, aerial or handle.
        var scratch = [Int]()
        var interior = 0
        for i in 0..<total where occupied[i] == 1 {
            scratch.removeAll(keepingCapacity:true)
            scratch.append(i)
            occupied[i] = 2
            var cursor = 0
            while cursor < scratch.count {
                let p = scratch[cursor]
                cursor += 1
                for step in strides {
                    let axis = (p/step)%n
                    if axis > 0, occupied[p-step] == 1 {
                        occupied[p-step] = 2
                        scratch.append(p-step)
                    }
                    if axis+1 < n, occupied[p+step] == 1 {
                        occupied[p+step] = 2
                        scratch.append(p+step)
                    }
                }
            }
            if scratch.count < 7 {
                for p in scratch { occupied[p] = 0; d[p] = iso-1 }
            } else {
                interior += scratch.count
            }
        }
        guard interior >= 30, interior < total/2 else { return nil }

        var edges = [Crossing]()
        edges.reserveCapacity(12000)
        let last = n-1
        for z in 1..<last {
            for y in 1..<last {
                let row = z*plane+y*n
                for x in 1..<last {
                    let idx = row+x
                    for (axis,step) in strides.enumerated() where occupied[idx] != occupied[idx+step] {
                        if (idx/step)%n >= n-2 { continue }
                        let u = (iso-d[idx])/(d[idx+step]-d[idx])
                        edges.append(Crossing(edge:idx,axis:axis,fraction:u))
                    }
                }
            }
        }
        guard edges.count >= 100 else { return nil }
        func gradient(_ i: Int) -> V {
            V(d[i-1]-d[i+1],d[i-n]-d[i+n],d[i-plane]-d[i+plane])
        }
        func albedo(_ i: Int) -> V {
            let k = 4*i
            return V(Float(field[k+1]),Float(field[k+2]),Float(field[k+3]))
        }
        func byte(_ x: Float) -> UInt8 { UInt8(clamping:Int((x*255).rounded())) }
        func color(_ logit: Float) -> UInt8 { byte(1/(1+exp(-logit))) }
        let count = ParticleOutput.pointCount
        var data = [UInt8]()
        data.reserveCapacity(ParticleOutput.cloudBytes)
        // Stratified sampling is deterministic across redraws. Very thin
        // shapes may have fewer crossings than dots. Spread their extra
        // samples in the tangent plane, never away from the surface.
        var random: UInt32 = 7927
        func unit() -> Float {
            random = random &* 1664525 &+ 1013904223
            return Float(random >> 8)/16777216
        }
        for j in 0..<count {
            let slot = (Float(j)+unit())/Float(count)
            let edge = edges[min(edges.count-1,Int(slot*Float(edges.count)))]
            let i = edge.edge, b = i+strides[edge.axis], u = edge.fraction
            var p = V(Float(i%n),Float(i/n%n),Float(i/plane))
            p[edge.axis] += u
            let g = gradient(i)*(1-u)+gradient(b)*u
            var normal = V.zero
            if simd_length_squared(g) > 0.00001 {
                normal = simd_normalize(g)
            } else {
                normal[edge.axis] = d[i]>d[b] ? 1 : -1
            }
            if edges.count < count {
                let j = V(unit()-0.5,unit()-0.5,unit()-0.5)*0.86
                p += j-normal*simd_dot(normal,j)
            }
            let c = albedo(i)*(1-u)+albedo(b)*u
            guard c.x.isFinite, c.y.isFinite, c.z.isFinite else { return nil }
            p /= Float(n-1)
            normal = normal*0.5+0.5
            // World up is Z. The generated view looks along -X.
            data.append(byte(p.y)); data.append(byte(p.x)); data.append(byte(p.z))
            data.append(color(c.x)); data.append(color(c.y)); data.append(color(c.z))
            data.append(byte(normal.y)); data.append(byte(normal.x)); data.append(byte(normal.z))
        }
        return Data(data)
    }
}
