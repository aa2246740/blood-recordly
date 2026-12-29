#include <metal_stdlib>
using namespace metal;

constexpr sampler linearClamp(coord::normalized, filter::linear, address::clamp_to_edge);
constant float2 size = float2(1920., 1080.);
constant float3 ember = float3(1., .283, .052);
constant float3 titanium = float3(.56, .771, 1.0);

struct Optics {
    float4 camera; // seconds, floor y, reflection gain, door travel
    float4 scan;   // scanner y, left, right, grid density
    float4 light;  // negative plate, exposure, dispersion, gate
    float4 clean;  // native image bounds in output pixels
};

kernel void isolate(texture2d<float, access::sample> src [[texture(0)]],
                    texture2d<float, access::write> out [[texture(1)]],
                    uint2 p [[thread_position_in_grid]]) {
    float2 uv = (float2(p) + .5) / float2(out.get_width(), out.get_height());
    float3 v = src.sample(linearClamp, uv).rgb;
    float peak = max(v.r,max(v.g,v.b));
    out.write(float4(v * smoothstep(.11, .82, peak), 1.), p);
}

// Separable Gaussian, sigma = 3.5 texels. The same lens kernel runs at 1/2 and 1/12.
kernel void gaussian(texture2d<float, access::sample> src [[texture(0)]],
                     texture2d<float, access::write> out [[texture(1)]],
                     constant uint &axis [[buffer(0)]], uint2 p [[thread_position_in_grid]]) {
    float2 extent = float2(out.get_width(), out.get_height());
    float2 uv = (float2(p) + .5) / extent;
    float2 d = (axis == 0 ? float2(1,0) : float2(0,1)) / extent;
    float3 sum = src.sample(linearClamp,uv).rgb;
    float weights = 1.;
    for (int i=1; i<=11; ++i) {
        float w = exp(-.5 * float(i*i) / 12.25);
        float2 offset = float(i) * d;
        sum += (src.sample(linearClamp,uv+offset).rgb + src.sample(linearClamp,uv-offset).rgb) * w;
        weights += 2. * w;
    }
    out.write(float4(sum/weights, 1), p);
}

float hash(float2 p) {
    float3 q = fract(p.xyx * float3(.1031, .1030, .0973));
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}
float noise(float2 p) {
    float2 cell = floor(p), f = fract(p);
    f = f*f*(3. - 2.*f);
    return mix(mix(hash(cell),hash(cell+float2(1,0)),f.x),
               mix(hash(cell+float2(0,1)),hash(cell+1.),f.x),f.y);
}
float glow(float x, float radius) { return exp(-abs(x)/radius); }

float3 shutter(float2 p, float travel, float t, float3 behind) {
    float split = abs(p.x-960.);
    float edge = split - travel * 1040.;
    float y = p.y - 540.;
    float brass = noise(float2(p.x*.006,p.y*1.6));
    float turn = 1. + sin(edge * .009 + y*.001 + t);
    float3 door = titanium * (.015 + .019*brass + .029*turn + .092*glow(edge,104.));
    door *= .50 + .50 * glow(y-94.*sin(t*3.),390.);
    door += titanium * (.51*glow(edge-13.,2.) + .23*glow(edge-37.,1.));
    door += titanium * .08*glow(edge-180.,1.);
    float holes = step(0.,edge-59.) * step(edge,74.) * step(25.,fmod(p.y+edge*.27,33.));
    door += holes*titanium*.22;
    float3 col = edge >= 0. ? door : behind;
    float power = smoothstep(.025,.36,t) * smoothstep(.0,.15,1.1-travel);
    col += power * (ember * (glow(edge,50.)*.61+glow(edge,8.)*.88)
        + float3(1., .83, .51)*glow(edge,1.7)*1.7);
    col += power*glow(y,2.2)*glow(edge,240.)*ember*.79;
    return col;
}

kernel void expose(texture2d<float, access::sample> plate [[texture(0)]],
                   texture2d<float, access::sample> nearField [[texture(1)]],
                   texture2d<float, access::sample> farField [[texture(2)]],
                   texture2d<float, access::write> dst [[texture(3)]],
                   constant Optics &o [[buffer(0)]], uint2 id [[thread_position_in_grid]]) {
    float2 p = float2(id)+.5, uv = p / size, q = uv*2.-1.;
    float t = o.camera.x, h = o.camera.y;
    float3 col = plate.sample(linearClamp,uv).rgb;
    // Preserve UI type and actual footage. Keep optical effects on the surrounding set.
    if (all(p >= o.clean.xy) && all(p < o.clean.zw)) {
        float2 d = min(p-o.clean.xy, o.clean.zw-p);
        float r = o.clean.w-o.clean.y < 200. ? .5*(o.clean.w-o.clean.y) : 0.;
        if (length(max(r-d, 0.)) <= r) {
            dst.write(float4(col, 1.), id);
            return;
        }
    }
    if (o.light.z > 0.) {
        float2 dx = q * o.light.z / size;
        col.r = plate.sample(linearClamp,uv+dx).r;
        col.b = plate.sample(linearClamp,uv-dx).b;
    }
    float3 n = nearField.sample(linearClamp,uv).rgb;
    float3 b = farField.sample(linearClamp,uv).rgb;
    float3 bloom = .44*n + .62*b;
    float vignette = dot(q,q);
    if (o.light.x < .5) {
        // A selective shoulder holds saturated oranges at the edge of the emulsion.
        col += bloom * (1.-.75*col) * o.light.y;
        col += float3(.09,.012,.002)*max(0.,b.r-b.b);
        float2 grid = abs(fract((p - .5*size)/80. + .5)-.5)*80.;
        col += (.021 * titanium) * (1.-step(1.,min(grid.x,grid.y))) * o.scan.w;
        col += (.012*titanium) * max(0.,1.-vignette) * o.scan.w;
        if (h > 0.) {
            float depth = max(0.,p.y-h);
            float env = max(0.,1.-q.x*q.x);
            if (p.y > h) {
                // Reproject the title into a gently disturbed, foreshortened plane.
                float f = depth / 410.;
                float z = log(1.+depth*.022) * 11.;
                float wave = noise(float2(p.x*.007 + t*.46,z-t*1.23))-.5;
                float ripple = noise(float2(p.x*.014 - t*.25,z*3.2+t*1.9))-.5;
                float slope = wave+.34*ripple;
                float2 ref = float2(p.x+(.8+f)*slope*22.,
                                    h-depth*.89+(8.+59.*f)*slope-3.) / size;
                float3 mirror = plate.sample(linearClamp,ref).rgb;
                float3 haze = nearField.sample(linearClamp,ref).rgb;
                float3 veil = farField.sample(linearClamp,ref).rgb;
                // Leave the lower line of product copy on quiet black.
                float fade = (1.-smoothstep(.01,h < 500. ? .51 : .64,f))*o.camera.z;
                col += (mix(mirror,haze,.28+f*.39)+.33*veil)*(.46+.31*slope)*fade;
                float caustic = pow(saturate(.42+1.28*slope),7.);
                col += caustic*(ember*.57+veil*.64)*env*fade;
                col += titanium * .073 * (ripple+.5)*glow(depth,132.)*env;
            } else {
                float rays = noise(float2(p.x*.018+t*.06, t*.12));
                col += ember * (.042+ .064*rays*rays) * env * glow(p.y-h,285.);
            }
            col += (.17*glow(p.y-h,15.) + .39*glow(p.y-h,1.2))*env*ember;
        }
        if (o.scan.x > 0.) {
            float dy = p.y-o.scan.x;
            float u = (p.x-o.scan.y)/(o.scan.z-o.scan.y);
            float lens = smoothstep(-.055,.06,u)*smoothstep(-.055,.06,1.-u);
            float node = glow(u-fract(t*1.4),.075);
            col += lens * ((glow(dy,1.35)*1.45+glow(dy,10.)*.75+glow(dy,45.)*.22)*ember
                         + (glow(dy,1.2)*.88+node*glow(dy,5.)*.92)*titanium);
        }
        col *= 1. - .168*vignette;
    } else {
        col *= 1. - .052*vignette;
    }
    if (o.camera.w < 1.05) { col = shutter(p,o.camera.w,t,col); }
    float grain = hash(p+float2(117.,-79.)*fract(t*12.43))-.5;
    col *= 1.+.018*cos(p.y*2.094395);
    col += grain*(.012+.018*min(1.,col.g));
    dst.write(float4(saturate(col)*o.light.w,1.),id);
}
