import Foundation
import simd

extension PointSampler {
    /// Use the mask only to select depth samples. Unproject them in the
    /// same coordinate system as the volume. This temporary front is
    /// replaced by density crossings, including hidden surfaces.
    static func visible(_ frame: PointMask.Frame,depth: [Float16],side n: Int) -> Data? {
        let width = PointGraph.pixels, count = ParticleOutput.pointCount
        guard (5...1024).contains(n), depth.count == n*n, depth.allSatisfy(\.isFinite),
              frame.alpha.count == width*width, frame.rgb.count == width*width*3 else { return nil }
        var indices = [Int]()
        var values = [Float]()
        indices.reserveCapacity(n*n)
        values.reserveCapacity(n*n)
        func pixel(_ p: Int) -> Int {
            let row = (2*(p/n)+1)*width/(2*n)
            let col = (2*(p%n)+1)*width/(2*n)
            return row*width+col
        }
        for i in 1..<(n-1) {
            for j in 1..<(n-1) {
                let a = i*n+j
                guard frame.alpha[pixel(a)]>=117, depth[a].isFinite else { continue }
                indices.append(a)
                values.append(Float(depth[a]))
            }
        }
        guard indices.count>80 else { return nil }
        values.sort()
        let low = values[values.count/20], high = values[values.count*19/20]
        guard high-low>0.0001 else { return nil }
        let middle = (low+high)/2, spread = 0.34/(high-low)
        let cosine: Float = 0.967, sine: Float = 0.255
        func z(_ p: Int) -> Float {
            min(0.215,max(-0.215,(Float(depth[p])-middle)*spread))
        }
        func encode(_ x: Float) -> UInt8 { UInt8(clamping:Int((x*255).rounded())) }
        let scale: Float = 0.99/Float(n)
        var out = [UInt8]()
        out.reserveCapacity(ParticleOutput.cloudBytes)
        // Proportional coverage from the base upward. Stable subpixel
        // offsets keep slender surfaces from collapsing into duplicate dots.
        var seed: UInt32 = 13531
        func unit() -> Float {
            seed = seed &* 1664525 &+ 1013904223
            return Float(seed >> 8)/16777216
        }
        for j in 0..<count {
            let s = (Float(j)+unit())/Float(count)
            let i = indices[indices.count-1-min(indices.count-1,Int(s*Float(indices.count)))]
            let h = z(i)
            let u = (Float(i%n)+unit()-Float(n)/2)*scale
            let v = (Float(n)/2-Float(i/n)-unit())*scale
            let perspective = 1-0.28*h
            let a = V(u*perspective,h*cosine-v*sine,v*cosine+h*sine)
            let dx = z(i-1)-z(i+1), dy = z(i+n)-z(i-n)
            let normal = simd_normalize(V(dx,2*scale*cosine-dy*sine,dy*cosine+2*scale*sine))
            let rgb = pixel(i)*3
            out.append(encode(0.5+a.x)); out.append(encode(0.5+a.y)); out.append(encode(0.5+a.z))
            for k in rgb..<rgb+3 { out.append(encode(Float(frame.rgb[k]))) }
            out.append(encode(0.5+normal.x*0.5))
            out.append(encode(0.5+normal.y*0.5))
            out.append(encode(0.5+normal.z*0.5))
        }
        return Data(out)
    }
}
