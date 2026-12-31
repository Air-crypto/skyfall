import Foundation

/// Synthetic numeric checks for the optional helper. Does not start the
/// app, create a Metal device or load weights.
@main enum PointGeometryCheck {
    static func main() throws {
        var checks = 0
        func check(_ test: Bool,_ name: String) {
            precondition(test,name)
            checks += 1
        }

        let small = 32
        var plain = [UInt8](repeating:255,count:small*small*3)
        check(PointMask.border(plain,side:small) == nil,"blank mask")
        check(PointMask.border(plain,side:small-1) == nil,"mismatched bitmap")
        check(PointMask.border(plain,side:Int.max) == nil,"unbounded size")
        for x in 7...24 {
            for y in 7...24 where x == 7 || y == 7 || x == 24 || y == 24 {
                for c in 0..<3 { plain[(y*small+x)*3+c] = 20 }
            }
        }
        let mask = PointMask.border(plain,side:small)
        check(mask?[0] == 0 && mask?[small*12+12] == 1,"interior whites survive perimeter removal")
        check(PointMask.isolate([.nan]) == nil,"reject invalid pixels before Vision")

        let n = 36
        let pixels = PointGraph.pixels
        let flat = [Float16](repeating:0.5,count:n*n)
        let bad = PointMask.Frame(rgb:[],alpha:[])
        check(PointSampler.visible(bad,depth:flat,side:n) == nil,"empty cutout")
        check(PointSampler.visible(bad,depth:[],side:Int.max) == nil,"reject a bad size before multiplication")
        var alpha = [UInt8](repeating:0,count:pixels*pixels)
        for y in 0..<pixels {
            for x in 0..<pixels {
                let u = x-pixels/2, v = y-pixels/2
                if u*u+v*v < 173*173 { alpha[y*pixels+x] = 255 }
            }
        }
        let frame = PointMask.Frame(rgb:[Float16](repeating:0.73,count:pixels*pixels*3),alpha:alpha)
        check(PointSampler.visible(frame,depth:flat,side:n) == nil,"no depth range")
        var depth = flat
        depth[0] = .nan
        check(PointSampler.visible(frame,depth:depth,side:n) == nil,"nonfinite depth")
        for i in 0..<(n*n) {
            let u = i%n-n/2, v = i/n-n/2
            depth[i] = Float16(sqrt(max(0,154.0-Double(u*u+v*v))))
        }
        guard let lifted = PointSampler.visible(frame,depth:depth,side:n) else { fatalError("no visible surface") }
        check(lifted.count == ParticleOutput.cloudBytes,"front buffer size")
        let voxels = n*n*n
        var field = [Float16](repeating:0,count:4*voxels)
        check(PointSampler.surface(field,side:n) == nil,"empty field")
        check(PointSampler.surface(field,side:97) == nil,"oversized volume")
        check(PointSampler.surface([0],side:n) == nil,"inconsistent field length")
        for i in 0..<voxels {
            let u = i%n-n/2, v = i/n%n-n/2, z = i/(n*n)-n/2
            field[4*i] = Float16(16.1-sqrt(Double(u*u+v*v+z*z)))
            field[4*i+1] = 2
            field[4*i+3] = -1
        }
        guard let volume = PointSampler.surface(field,side:n) else { fatalError("no volume") }
        check(volume.count == ParticleOutput.cloudBytes,"volume buffer size")
        check(PointSampler.surface(field,side:n) == volume,"repeatable sampling")
        field[0] = .infinity
        check(PointSampler.surface(field,side:n) == nil,"nonfinite field")
        check(PointFusion.combine(volume,guide:nil) == volume,"volume works without a depth guide")
        check(PointFusion.combine(volume,guide:Data([0])) == volume,"discard incomplete guide")
        check(PointFusion.combine(volume,guide:Data(count:volume.count)) == volume,"discard collapsed guide")
        let result = PointFusion.combine(volume,guide:lifted)
        check(result != volume && result != lifted,"detail reaches volume")
        check(result.count == volume.count && PointFusion.combine(volume,guide:lifted) == result,"stable correspondence")
        var front = 0, back = 0
        for k in stride(from:0,to:result.count,by:ParticleOutput.stride) {
            if result[k+1] > 169 && result[k+7] > 150 { front += 1 }
            if result[k+1] < 84 && result[k+7] < 105 { back += 1 }
        }
        check(front > 300 && back > 200,"both sides of the solid and their outward normals survive")
        print("Point geometry checks passed",checks)
    }
}
