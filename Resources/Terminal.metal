#include <metal_stdlib>
using namespace metal;

struct I{float2 o;
float2 s;
float2 u0;
float2 u1;
uint c;
uint k;
};
struct O{float4 p[[position]];
float2 u;
float4 c;
uint k[[flat]];
};
float4 color(uint v){return float4(float((v>>24)&255),float((v>>16)&255),float((v>>8)&255),float(v&255))/255.0;
}vertex O tv(uint v[[vertex_id]],uint n[[instance_id]],constant I*i[[buffer(0)]],constant float2&vp[[buffer(1)]]){float2 q=v==0?float2(0,0):(v==1?float2(1,0):(v==2?float2(0,1):float2(1,1)));
I a=i[n];
float2 z=a.o+q*a.s;
O o;
o.p=float4(z.x/vp.x*2-1,1-z.y/vp.y*2,0,1);
o.u=mix(a.u0,a.u1,q);
o.c=color(a.c);
o.k=a.k;
return o;
}fragment float4 tf(O i[[stage_in]],texture2d_array<float> mono[[texture(0)]],texture2d_array<float> colorGlyphs[[texture(1)]],texture2d<float> image[[texture(2)]]){constexpr sampler s(coord::normalized,filter::linear);
uint k=i.k&255;
uint page=(i.k>>16)&255;
if(k==0)return i.c;
if(k==1){float4 p=mono.sample(s,i.u,page);
return float4(i.c.rgb,i.c.a*p.r);
}if(k==3)return colorGlyphs.sample(s,i.u,page);
return image.sample(s,i.u)*i.c;
}
