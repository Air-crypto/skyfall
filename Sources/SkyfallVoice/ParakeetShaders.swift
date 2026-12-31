let parakeetKernels = #"""
#include <metal_stdlib>
#include <metal_simdgroup_matrix>
using namespace metal;

// Reorder each 8x8 weight tile according to the simdgroup's own fragment layout.
kernel void packweights(device const uchar* w,device uchar2* target,constant uint4& shape,
                        uint g [[threadgroup_position_in_grid]],ushort lane [[thread_index_in_simdgroup]]) {
    threadgroup half order[64];
    order[2*lane]=half(2*lane); order[2*lane+1]=half(2*lane+1);
    simdgroup_barrier(mem_flags::mem_threadgroup);
    simdgroup_half8x8 map;
    simdgroup_load(map,order,8);
    uint n=shape.y;
    uint k=shape.x;
    uint row=(g/2*8)%k;
    uint col=(g*4/k)*16+8*(g%2);
    uint a=uint(map.thread_elements()[0]);
    uint b=uint(map.thread_elements()[1]);
    if (shape.z != 0) {
        target[g*32+lane]=uchar2(w[(col+a%8)*k+row+a/8],w[(col+b%8)*k+row+b/8]);
    } else {
        target[g*32+lane]=uchar2(w[(row+a/8)*n+col+a%8],w[(row+b/8)*n+col+b%8]);
    }
}

// Store each 8x8 activation tile once in the GPU's fragment order.
// Matrix products can then load consecutive pairs instead of repeatedly
// gathering from eight different frames. Fill unused rows with zero.
kernel void activationTiles(device const float* x, device half2* dest, constant uint2& size,
                            uint tid [[thread_index_in_threadgroup]],
                            uint g [[threadgroup_position_in_grid]], ushort sg [[simdgroup_index_in_threadgroup]],
                            ushort lane [[thread_index_in_simdgroup]]) {
    uint k = size.x, frames = size.y;
    uint tile = g*8+sg, row = (tile*8/k)*8, col = (tile*8)%k;
    threadgroup half order[64];
    if (tid < 64) order[tid] = half(tid);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    simdgroup_half8x8 map;
    simdgroup_load(map,order,8);
    uint i = uint(map.thread_elements()[0]), j = uint(map.thread_elements()[1]);
    float f = row+i/8 < frames ? x[(row+i/8)*k+col+i%8] : 0;
    float h = row+j/8 < frames ? x[(row+j/8)*k+col+j%8] : 0;
    dest[tile*32+lane] = half2(f,h);
}

struct Args { uint k,n; float zp,scale; };

// Eight simdgroups divide the input channels of an 8x16 output tile.
// Use FP16 activations and centered int8 weights with FP32 partial sums.
static inline void product(device const half2* input, device const uchar2* packed, device float* output,
                           constant Args& a, uint2 gid, ushort lane, ushort sg,
                           threadgroup float2* partial) {
    uint x = gid.x*2, y = gid.y;
    uint start = sg*a.k/8, stop = start+a.k/8;
    device const half2* left = input+y*4*a.k+lane;
    device const uchar2* right = packed+(x*a.k/8+start*2/8)*32+lane;
    simdgroup_float8x8 accum[2];
    for (uint j=0; j<2; j++) accum[j] = make_filled_simdgroup_matrix<float,8,8>(0);
    #pragma unroll(2)
    for (uint p=start; p<stop; p+=8) {
        simdgroup_half8x8 ax;
        half2 l = left[p*4];
        ax.thread_elements()[0] = l.x;
        ax.thread_elements()[1] = l.y;
        for (uint j=0; j<2; j++) {
            simdgroup_half8x8 by;
            half2 q = half2(right[j*32])-half2(half(a.zp));
            by.thread_elements()[0] = q.x;
            by.thread_elements()[1] = q.y;
            simdgroup_multiply_accumulate(accum[j],ax,by,accum[j]);
        }
        right += 64;
    }
    if (sg>0) {
        for (uint j=0; j<2; j++) {
            thread auto& w = accum[j];
            partial[((sg-1)*2+j)*32+lane] = float2(w.thread_elements()[0],w.thread_elements()[1]);
        }
    }
    threadgroup_barrier(mem_flags::mem_threadgroup);
    if (sg>0) return;
    float scale = a.scale;
    for (uint j=0; j<2; j++) {
        float2 sum(0.);
        for (uint t=1; t<8; t++) sum += partial[((t-1)*2+j)*32+lane];
        accum[j].thread_elements()[0] = (accum[j].thread_elements()[0]+sum.x)*scale;
        accum[j].thread_elements()[1] = (accum[j].thread_elements()[1]+sum.y)*scale;
        simdgroup_store(accum[j],output+y*8*a.n+(x+j)*8,a.n);
    }
}

kernel void projectTiles(device const half2* input, device const uchar2* packed, device float* output,
                         constant Args& a, uint2 gid [[threadgroup_position_in_grid]],
                         ushort lane [[thread_index_in_simdgroup]], ushort sg [[simdgroup_index_in_threadgroup]]) {
    threadgroup float2 partial[7*32*2];
    product(input,packed,output,a,gid,lane,sg,partial);
}

kernel void attentionTiles(device const half2* input, device const uchar2* q, device const uchar2* k,
                           device const uchar2* v, device float* qa, device float* ka, device float* va,
                           constant Args& a, constant Args& b, constant Args& c,
                           uint2 gid [[threadgroup_position_in_grid]], ushort lane [[thread_index_in_simdgroup]],
                           ushort sg [[simdgroup_index_in_threadgroup]]) {
    threadgroup float2 partial[7*32*2];
    uint idx = gid.x/64;
    gid.x %= 64;
    product(input,idx==0?q:(idx==1?k:v),idx==0?qa:(idx==1?ka:va),
            idx==0?a:(idx==1?b:c),gid,lane,sg,partial);
}
kernel void norm(device const float4* x,device const float4* w,device const float4* b,device float4* dest,
                 uint g [[threadgroup_position_in_grid]],ushort tid [[thread_index_in_threadgroup]],
                 ushort sg [[simdgroup_index_in_threadgroup]],ushort lane [[thread_index_in_simdgroup]]) {
    threadgroup float2 res[8];
    float4 v=x[g*256+tid];
    float p=simd_sum(dot(v,float4(1))),q=simd_sum(dot(v,v));
    if(lane==0)res[sg]=float2(p,q);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    float2 z=lane<8 ? res[lane]:float2(0);
    float mean=simd_sum(z.x)*(1.f/1024.f),var=simd_sum(z.y)*(1.f/1024.f)-mean*mean;
    dest[g*256+tid]=((v-mean)*rsqrt(max(0.f,var)+1.e-5f))*w[tid]+b[tid];
}
kernel void residual(device float4* state,device const float4* x,constant float& scale,uint i [[thread_position_in_grid]]){
    state[i]+=x[i]*scale;
}
kernel void swish(device float4* x,uint i [[thread_position_in_grid]]){
    float4 v=x[i];x[i]=v/(1.f+exp(-v));
}
kernel void gated(device const float4* x,device float4* y,uint i [[thread_position_in_grid]]){
    uint j=i+256*(i/256);
    y[i]=x[j]/(1.f+exp(-x[j+256]));
}
kernel void depthwise(device const float4* x,device const float4* w,device const float4* b,device float4* y,
                       constant uint& t,uint i [[thread_position_in_grid]]) {
    uint f=i%256;
    float4 v=b[f];
    for(int k=0;k<9;k++){
        uint r=(i/256)+k-4;
        if(r<t)v+=w[k*256+f]*x[r*256+f];
    }
    y[i]=v;
}

kernel void scores(device const float4* q,device const float4* k,device const float4* p,
                   device const float4* bu,device const float4* bv,device float* dst,constant uint& t,
                   uint g [[threadgroup_position_in_grid]],ushort sg [[simdgroup_index_in_threadgroup]],ushort lane [[thread_index_in_simdgroup]]){
    uint id=g*8+sg;
    if(id>=8*t*t)return;
    uint h=id/(t*t), r=(id/t)%t,c=id%t;
    uint j=h*32+lane;
    float4 z=q[r*256+j];
    float val=dot(z+bu[j],k[c*256+j])+dot(z+bv[j],p[(t-1-r+c)*256+j]);
    val=simd_sum(val)*0.08838834764831845f;
    if(lane==0)dst[id]=val;
}
kernel void attention(device const float* w,device const float4* v,device float4* y,constant uint& t,
                      uint g [[threadgroup_position_in_grid]],ushort sg [[simdgroup_index_in_threadgroup]],ushort lane [[thread_index_in_simdgroup]]) {
    uint row=g*8+sg;
    uint h=row/t,r=row%t,j=h*32+lane;
    float m=-INFINITY;
    for(uint i=lane;i<t;i+=32)m=max(m,w[row*t+i]);
    m=simd_max(m);
    float s=0;
    float4 a(0);
    for(uint i=0;i<t;i++){
        float f=exp(w[row*t+i]-m);s+=f;
        a+=v[i*256+j]*f;
    }
    y[r*256+j]=a/s;
}

// Time and mel axes of a single complete utterance. The output width
// after the last stride is 16 bands in each of 256 channels.
kernel void stem(device const float* x,device const float* w,device const float* b,
                 device float* dst,constant uint& t,uint i [[thread_position_in_grid]]) {
    uint ch=i%256;
    uint r=i/16384,c=(i/256)%64;
    float a=b[ch];
    for(int y=-1;y<=1;y++)for(int z=-1;z<=1;z++){
        uint row=r*2+y,col=c*2+z;
        if(row<t && col<128)a+=w[9*ch+(y+1)*3+z+1]*x[row*128+col];
    }
    dst[i]=max(0.f,a);
}
kernel void stride2(device const float* x,device const float* w,device const float* b,
                    device float* dst,constant uint2& size,uint i [[thread_position_in_grid]]){
    uint ch=i%256;
    uint cols=size.y/2;
    uint r=i/(cols*256),c=(i/256)%cols;
    float a=b[ch];
    for(int y=-1;y<=1;y++)for(int z=-1;z<=1;z++){
        uint row=r*2+y,col=c*2+z;
        if(row<size.x && col<size.y)a+=w[9*ch+(y+1)*3+z+1]*x[(row*size.y+col)*256+ch];
    }
    dst[i]=a;
}
kernel void linear256(device const float* input,device const float* weight,device float* out,
                       uint2 g [[threadgroup_position_in_grid]],ushort sg [[simdgroup_index_in_threadgroup]]){
    uint r=g.y*16,c=g.x*64+sg*16;
    simdgroup_float8x8 acc[2][2];
    for(int i=0;i<2;i++)for(int j=0;j<2;j++)acc[i][j]=make_filled_simdgroup_matrix<float,8,8>(0.f);
    for(int k=0;k<256;k+=8){
        simdgroup_float8x8 x[2],w[2];
        for(int i=0;i<2;i++){
            simdgroup_load(x[i],input+(r+8*i)*256+k,256);
            simdgroup_load(w[i],weight+(c+8*i)*256+k,256,ulong2(0),true);
        }
        for(int i=0;i<2;i++)for(int j=0;j<2;j++)
            simdgroup_multiply_accumulate(acc[i][j],x[i],w[j],acc[i][j]);
    }
    for(int i=0;i<2;i++)for(int j=0;j<2;j++)
        simdgroup_store(acc[i][j],out+(r+i*8)*256+c+8*j,256);
}
kernel void add_relu(device float* input,device const float* b,uint i [[thread_position_in_grid]]) {
    input[i]=max(0.f,input[i]+b[i%256]);
}
kernel void finish_conv(device const float* input,device const float* b,device float* out,
                         uint i [[thread_position_in_grid]]) {
    uint ch=i%256;
    out[(i/4096)*4096+ch*16+((i/256)%16)]=max(0.f,input[i]+b[ch]);
}
kernel void pre_bias(device float4* state,device const float4* b,uint i [[thread_position_in_grid]]) {
    state[i]+=b[i%256];
}

"""#
