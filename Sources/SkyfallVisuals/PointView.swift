import Foundation
import MetalPerformanceShadersGraph

/// One-step SDXS denoiser with its tiny decoder. The RGB tensor exists only
/// in the helper, long enough for the foreground mask and reconstruction.
/// No image file or screen sample enters this path.
extension PointGraph {
    static let viewSize = 384

    func view() -> T {
        let length = PointTokenizer.length
        let text = add(input(1,length,768),matrix(length,768))
        let tokens = encoder(text,count:length,causal:true)
        let size = Self.viewSize/8
        let noise = matrix(1,size,size,4)
        let sigma = 14.614641229333639
        // This fixed timestep uses the same noise schedule as training.
        let angles = (0..<160).map { 999.0*exp(-Double($0)*log(10000.0)/160.0) }
        let embedding = angles.map { Float16(cos($0)) } + angles.map { Float16(sin($0)) }
        let t = silu(linear(reshape(vector(embedding),1,320),320,1280))
        let time = silu(linear(t,1280,1280))
        let initial = mul(noise,literal(sigma/sqrt(1+sigma*sigma)))
        var x = conv(initial,4,320)
        var skips = [(x,320)]
        var n = size, channels = 320
        for i in 0..<3 {
            let width = 320 << i
            x = residual(x,n,channels,width,time)
            if i > 0 { x = attendView(x,n,width,tokens) }
            skips.append((x,width))
            channels = width
            if i < 2 {
                x = conv(x,width,width,stride:2)
                skips.append((x,width))
                n /= 2
            }
        }
        for i in (0..<3).reversed() {
            let width = 320 << i
            for _ in 0..<2 {
                let (skip,d) = skips.removeLast()
                let joined = g.concatTensors([x,skip],dimension:3,name:nil)
                x = residual(joined,n,channels+d,width,time)
                channels = width
                if i > 0 { x = attendView(x,n,width,tokens) }
            }
            if i > 0 {
                n *= 2
                x = conv(resize(x,n,nearest:true),width,width)
            }
        }
        let pred = conv(silu(groupNorm(x,n,n,320)),320,4)
        let z = mul(g.subtraction(noise,pred,name:nil),literal(sigma/3))
        x = mul(g.tanh(with:z,name:nil),literal(3))
        for i in 0...18 {
            switch i {
            case 0: x = conv(x,4,64)
            case 1: x = relu(x)
            case 5,10,15:
                n *= 2
                x = resize(x,n,nearest:true)
            case 6,11,16: x = conv(x,64,64)
            case 18: x = conv(x,64,3)
            default:
                let y = relu(conv(x,64,64))
                let z = relu(conv(y,64,64))
                x = relu(add(x,conv(z,64,64)))
            }
        }
        return x
    }

    private func residual(_ x: T,_ n: Int,_ input: Int,_ out: Int,_ time: T) -> T {
        let first = conv(silu(groupNorm(x,n,n,input)),input,out)
        let y = add(first,linear(time,1280,out))
        let z = conv(silu(groupNorm(y,n,n,out)),out,out)
        return add(input == out ? x : conv(x,input,out,kernel:1),z)
    }
    private func attendView(_ x: T,_ n: Int,_ d: Int,_ tokens: T) -> T {
        let inView = conv(groupNorm(x,n,n,d),d,d,kernel:1)
        let h = conditioned(reshape(inView,1,n*n,d),context:tokens,count:n*n,width:d,heads:8)
        return add(x,conv(reshape(h,1,n,n,d),d,d,kernel:1))
    }
}
