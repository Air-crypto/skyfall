import Foundation
import MetalPerformanceShadersGraph

/// Shared operators for the fixed local CLIP, SDXS and TripoSR networks.
/// The prompt only supplies input rows. Graph topology, tensor dimensions,
/// constants and the number of stages all come from the signed helper.
final class PointGraph {
    typealias T = MPSGraphTensor
    let g = MPSGraph()
    let weights: PointWeights
    private(set) var inputs = [T]()

    init(_ weights: PointWeights) { self.weights = weights }

    func sizes(_ dims: Int...) -> [NSNumber] { dims.map { NSNumber(value:$0) } }
    func input(_ dims: Int...) -> T {
        let p = g.placeholder(shape:dims.map { NSNumber(value:$0) },dataType:.float16,name:nil)
        inputs.append(p)
        return p
    }
    // A single two-layer program is reused for the 16 plane blocks.
    // Their weights become runtime tensors, never compiler constants.
    var shared = false
    var parameters = [T]()
    func matrix(_ dims: Int...) -> T {
        if shared {
            let p = g.placeholder(shape:dims.map { NSNumber(value:$0) },dataType:.float16,name:nil)
            parameters.append(p)
            return p
        }
        let data = weights.read(dims.reduce(2,*))
        return g.constant(data,shape:dims.map { NSNumber(value:$0) },dataType:.float16)
    }
    func reshape(_ t: T,_ dims: Int...) -> T {
        g.reshape(t,shape:dims.map { NSNumber(value:$0) },name:nil)
    }
    func vector(_ a: [Float16]) -> T {
        a.withUnsafeBytes { g.constant(Data($0),shape:sizes(a.count),dataType:.float16) }
    }
    func add(_ a: T,_ b: T) -> T { g.addition(a,b,name:nil) }
    func mul(_ a: T,_ b: T) -> T { g.multiplication(a,b,name:nil) }
    func dot(_ a: T,_ b: T) -> T { g.matrixMultiplication(primary:a,secondary:b,name:nil) }
    func literal(_ x: Double) -> T { g.constant(x,dataType:.float16) }
    func silu(_ x: T) -> T { mul(x,g.sigmoid(with:x,name:nil)) }
    func relu(_ x: T) -> T { g.reLU(with:x,name:nil) }
    func gelu(_ x: T) -> T {
        let phi = add(literal(1),g.erf(with:mul(x,literal(0.7071067811865476)),name:nil))
        return mul(mul(x,phi),literal(0.5))
    }
    func linear(_ x: T,_ cols: Int,_ rows: Int) -> T {
        let product = dot(x,matrix(cols,rows))
        return add(product,matrix(rows))
    }
    func conv(_ x: T,_ cols: Int,_ rows: Int,kernel k: Int = 3,stride: Int = 1) -> T {
        let p = k == 3 ? 1 : 0
        let desc = MPSGraphConvolution2DOpDescriptor(strideInX:stride,strideInY:stride,
            dilationRateInX:1,dilationRateInY:1,groups:1,paddingLeft:p,paddingRight:p,
            paddingTop:p,paddingBottom:p,paddingStyle:.explicit,dataLayout:.NHWC,weightsLayout:.HWIO)!
        let value = g.convolution2D(x,weights:matrix(k,k,cols,rows),descriptor:desc,name:nil)
        return add(value,matrix(rows))
    }
    func resize(_ x: T,_ size: Int,nearest: Bool = false) -> T {
        g.resize(x,size:sizes(size,size),mode:nearest ? .nearest : .bilinear,
                 centerResult:true,alignCorners:false,layout:.NHWC,name:nil)
    }
    func norm(_ x: T,_ width: Int,epsilon: Float = 1e-5) -> T {
        let a = g.cast(x,to:.float32,name:nil)
        let mean = g.mean(of:a,axes:[2],name:nil)
        let v = g.variance(of:a,mean:mean,axes:[2],name:nil)
        let scale = g.cast(matrix(width),to:.float32,name:nil)
        let bias = g.cast(matrix(width),to:.float32,name:nil)
        let out = g.normalize(a,mean:mean,variance:v,gamma:scale,beta:bias,epsilon:epsilon,name:nil)
        return g.cast(out,to:.float16,name:nil)
    }
    func groupNorm(_ x: T,_ rows: Int,_ cols: Int,_ channels: Int) -> T {
        let a = g.cast(reshape(x,1,rows*cols,32,channels/32),to:.float32,name:nil)
        let mean = g.mean(of:a,axes:[1,3],name:nil)
        let v = g.variance(of:a,mean:mean,axes:[1,3],name:nil)
        let value = g.normalize(a,mean:mean,variance:v,gamma:nil,beta:nil,epsilon:1e-5,name:nil)
        let y = reshape(g.cast(value,to:.float16,name:nil),1,rows,cols,channels)
        return add(mul(y,matrix(channels)),matrix(channels))
    }

    private func attention(_ parts: [T],_ heads: Int,_ count: Int,_ width: Int,mask: T? = nil) -> T {
        let stride = width/heads
        let qkv = parts.map {
            g.transpose(reshape($0,1,-1,heads,stride),permutation:[0,2,1,3],name:nil)
        }
        let a: T, scale = 1/sqrt(Float(stride))
        if stride > 128 {
            // For 160-wide heads the rank-four attention path retained
            // several GB of graphics scratch space on M4 Pro. Collapse
            // the batch of one and normalize logits in float32 instead.
            let q = reshape(qkv[0],heads,count,stride)
            let k = reshape(qkv[1],heads,-1,stride)
            let v = reshape(qkv[2],heads,-1,stride)
            let keys = g.transpose(k,permutation:[0,2,1],name:nil)
            let scores = dot(mul(q,literal(Double(scale))),keys)
            let p = g.cast(g.softMax(with:g.cast(scores,to:.float32,name:nil),axis:2,name:nil),to:.float16,name:nil)
            a = reshape(dot(p,v),1,heads,count,stride)
        } else if let mask {
            a = g.scaledDotProductAttention(query:qkv[0],key:qkv[1],value:qkv[2],mask:mask,scale:scale,name:nil)
        } else {
            a = g.scaledDotProductAttention(query:qkv[0],key:qkv[1],value:qkv[2],scale:scale,name:nil)
        }
        let result = reshape(g.transpose(a,permutation:[0,2,1,3],name:nil),1,count,width)
        return linear(result,width,width)
    }

    func block(_ x: T,count: Int,width: Int,epsilon: Float,mask: T? = nil,scaled: Bool = false) -> T {
        let qkv = linear(norm(x,width,epsilon:epsilon),width,width*3)
        let parts = g.split(qkv,numSplits:3,axis:2,name:nil)
        var a = attention(parts,width/64,count,width,mask:mask)
        if scaled { a = mul(a,matrix(width)) }
        let h = add(x,a)
        let y = linear(norm(h,width,epsilon:epsilon),width,width*4)
        let z = mask != nil ? mul(y,g.sigmoid(with:mul(y,literal(1.702)),name:nil)) : gelu(y)
        var v = linear(z,width*4,width)
        if scaled { v = mul(v,matrix(width)) }
        return add(h,v)
    }

    /// The image encoder uses all tokens. The text encoder has causal
    /// attention, a different activation and a different epsilon.
    func encoder(_ input: T,count: Int,causal: Bool) -> T {
        let eps: Float = causal ? 1e-5 : 1e-6
        var mask: T?
        if causal {
            let values = (0..<(count*count)).map { Float16($0%count > $0/count ? -1e4 : 0) }
            mask = reshape(vector(values),1,1,count,count)
        }
        var x = input
        for _ in 0..<12 { x = block(x,count:count,width:768,epsilon:eps,mask:mask) }
        return norm(x,768,epsilon:eps)
    }

    /// Transformer block shared by the image denoiser and triplane generator.
    func conditioned(_ x: T,context: T,count: Int,width d: Int,heads: Int) -> T {
        var state = x
        for cross in [false,true] {
            let query = norm(state,d)
            let ctx = cross ? context : query
            let cols = cross ? 768 : d
            let parts = [dot(query,matrix(d,d)),dot(ctx,matrix(cols,d)),dot(ctx,matrix(cols,d))]
            state = add(state,attention(parts,heads,count,d))
        }
        let input = linear(norm(state,d),d,d*8)
        let pair = g.split(input,numSplits:2,axis:2,name:nil)
        return add(state,linear(mul(pair[0],gelu(pair[1])),d*4,d))
    }
}
