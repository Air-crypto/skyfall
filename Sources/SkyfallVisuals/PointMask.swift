import Foundation
import Vision

/// Vision only sees the generated miniature, never the display or a
/// camera. Recenter a foreground instance on neutral grey for TripoSR.
enum PointMask {
    struct Frame {
        let rgb: [Float16]
        let alpha: [UInt8]
    }

    static func isolate(_ rgb: [Float16], allowFallback: Bool = false) -> Frame? {
        let size = PointGraph.viewSize
        guard rgb.count == size*size*3 else { return nil }
        var bytes = [UInt8](repeating:0,count:rgb.count)
        for i in rgb.indices {
            let f = Float(rgb[i])
            guard f.isFinite else { return nil }
            bytes[i] = UInt8(clamping:Int(f*255))
        }
        if let matte = foreground(bytes,side:size), let frame = fit(bytes,matte,side:size) { return frame }
        guard allowFallback, let matte = border(bytes,side:size) else { return nil }
        return fit(bytes,matte,side:size)
    }

    private static func foreground(_ bytes: [UInt8],side size: Int) -> [Float]? {
        guard let provider = CGDataProvider(data:Data(bytes) as CFData),
              let image = CGImage(width:size,height:size,bitsPerComponent:8,bitsPerPixel:24,bytesPerRow:size*3,
                  space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.none.rawValue),
                  provider:provider,decode:nil,shouldInterpolate:false,intent:.defaultIntent) else { return nil }
        let request = VNGenerateForegroundInstanceMaskRequest()
        let handler = VNImageRequestHandler(cgImage:image)
        guard (try? handler.perform([request])) != nil, let result = request.results?.first,
              !result.allInstances.isEmpty,
              let mask = try? result.generateMask(forInstances:result.allInstances),
              CVPixelBufferGetPixelFormatType(mask) == kCVPixelFormatType_OneComponent32Float,
              CVPixelBufferLockBaseAddress(mask,.readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(mask,.readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(mask) else { return nil }
        let h = CVPixelBufferGetHeight(mask), w = CVPixelBufferGetWidth(mask)
        let stride = CVPixelBufferGetBytesPerRow(mask)
        guard min(w,h)>0 else { return nil }
        var out = [Float](repeating:0,count:size*size)
        for y in 0..<size {
            let row = base.advanced(by:((2*y+1)*h/(size*2))*stride).assumingMemoryBound(to:Float.self)
            for x in 0..<size {
                out[y*size+x] = min(1,max(0,row[(2*x+1)*w/(size*2)]))
            }
        }
        return out
    }

    // If Vision was unavailable on both views, only accept a figure
    // against a nearly uniform bright backdrop. Flood from the perimeter
    // so light patches *inside* an object are preserved.
    static func border(_ b: [UInt8],side n: Int) -> [Float]? {
        guard (16...1024).contains(n), b.count == n*n*3 else { return nil }
        var queue = [Int]()
        var matte = [Float](repeating:1,count:n*n)
        func flood(_ i: Int) {
            if matte[i] == 0 { return }
            let a = i*3
            let low = min(b[a],b[a+1],b[a+2]), high = max(b[a],b[a+1],b[a+2])
            guard low > 193, high-low < 26 else { return }
            matte[i] = 0
            queue.append(i)
        }
        for i in 0..<n {
            flood(i)
            flood(n*(n-1)+i)
            flood(n*i)
            flood(n*i+n-1)
        }
        guard queue.count > 3*n else { return nil }
        var offset = 0
        while offset < queue.count {
            let p = queue[offset]
            offset += 1
            if p%n != 0 { flood(p-1) }
            if p%n != n-1 { flood(p+1) }
            if p >= n { flood(p-n) }
            if p < n*(n-1) { flood(p+n) }
        }
        guard queue.count > n*n/5, queue.count < n*n*99/100 else { return nil }
        return matte
    }

    private static func fit(_ bytes: [UInt8],_ alphaMask: [Float],side size: Int) -> Frame? {
        var pixels = [SIMD4<Float>](repeating:.zero,count:size*size)
        var x0 = size, x1 = 0, y0 = size, y1 = 0, area = 0
        for y in 0..<size {
            for x in 0..<size {
                let alpha = alphaMask[y*size+x]
                if alpha > 0.35 {
                    x0 = min(x0,x); x1 = max(x1,x)
                    y0 = min(y0,y); y1 = max(y1,y)
                    area += 1
                }
                let i = y*size+x, c = i*3
                let color = SIMD4<Float>(Float(bytes[c]),Float(bytes[c+1]),Float(bytes[c+2]),0)
                pixels[i] = color*(alpha/255) + (1-alpha)*0.5
                pixels[i].w = alpha
            }
        }
        guard area>size*size/240, area<size*size*94/100 else { return nil }
        let side = PointGraph.pixels
        let half = Int(Float(max(x1-x0+1,y1-y0+1))/1.70)
        let left = (x0+x1)/2-half, top = (y0+y1)/2-half
        let step = Float(half*2)/Float(side)
        var out = [Float16](repeating:0.5,count:side*side*3)
        var matte = [UInt8](repeating:0,count:side*side)
        for i in 0..<side {
            let y = Float(top)+(Float(i)+0.5)*step-0.5
            guard y>=0 && y<Float(size-1) else { continue }
            let oy = Int(y), fy = y-Float(oy)
            for j in 0..<side {
                let x = Float(left)+(Float(j)+0.5)*step-0.5
                guard x>=0 && x<Float(size-1) else { continue }
                let ox = Int(x), fx = x-Float(ox)
                let a = oy*size+ox, b = a+size
                let first = pixels[a]*(1-fx) + pixels[a+1]*fx
                let second = pixels[b]*(1-fx) + pixels[b+1]*fx
                let p = first*(1-fy) + second*fy
                matte[i*side+j] = UInt8(clamping:Int(p.w*255))
                let offset = (i*side+j)*3
                out[offset] = Float16(p.x)
                out[offset+1] = Float16(p.y)
                out[offset+2] = Float16(p.z)
            }
        }
        return Frame(rgb:out,alpha:matte)
    }
}
