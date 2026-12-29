#include <metal_stdlib>
using namespace metal;

// Keep the layout identical to Composition in Compositor.swift.
struct Composition {
    float2 size;
    float2 origin;
    float2 step;
    float2 cursor;
    float2 click;
    float cursorScale;
    float ringAge;
    float padding;
    float2 inset;
    float shadow;
    float radius;
    uint passthrough;
    uint source601;
    uint webcam601;
    uint useMask;
    float4 top;
    float4 bottom;
    float4 webcam;
    float4 caption;
};

constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);

inline float3 rgb(float luma, float2 chroma, uint use601) {
    float y = (luma * 255.0f - 16.0f) / 219.0f;
    float2 cbcr = (chroma * 255.0f - 128.0f) / 224.0f;
    float2 weights = use601 ? float2(0.299f, 0.114f) : float2(0.2126f, 0.0722f);
    float2 redBlue = y + 2.0f * (1.0f - weights) * cbcr.yx;
    float green = (y - dot(weights, redBlue)) / (1.0f - weights.x - weights.y);
    return float3(redBlue.x, green, redBlue.y);
}

inline float3 yuv709(float3 color) {
    float luma = dot(color, float3(0.2126f, 0.7152f, 0.0722f));
    float2 chroma = (color.br - luma) / float2(1.8556f, 1.5748f);
    return float3(16.0f + 219.0f * luma, 128.0f + 224.0f * chroma) / 255.0f;
}

inline bool inside(float2 point, float4 rect, float margin = 0.0f) {
    return all(rect.zw > 0.0f) && all(point >= rect.xy - margin)
        && all(point < rect.xy + rect.zw + margin);
}

inline float roundedMask(float2 position, float2 halfSize, float radius) {
    float2 offset = abs(position) - halfSize + radius;
    float distance = length(max(offset, 0.0f)) + min(max(offset.x, offset.y), 0.0f) - radius;
    return saturate(0.5f - distance);
}

// Signed distance to a cursor silhouette. Measure in cursor units, then
// anti-alias in screen pixels so the outline remains sharp during a click.
inline float cursorDistance(float2 point) {
    constexpr float2 vertices[] = {
        {0,0}, {0,27}, {7,20}, {12,31}, {17,29}, {12,18}, {22,18}
    };
    float nearest = INFINITY;
    bool interior = false;
    for (uint i = 0; i < 7; ++i) {
        float2 start = vertices[i];
        float2 end = vertices[(i + 1) % 7];
        float2 edge = end - start;
        float2 delta = point - start;
        float2 normal = delta - edge * saturate(dot(delta, edge) / dot(edge, edge));
        nearest = min(nearest, dot(normal, normal));
        if ((start.y > point.y) != (end.y > point.y) && delta.x < edge.x * delta.y / edge.y) {
            interior = !interior;
        }
    }
    return (interior ? -1.0f : 1.0f) * sqrt(nearest);
}

inline float3 pointer(float3 color, float2 pixel, constant Composition &params) {
    if (params.ringAge >= 0.0f) {
        float radius = 9.0f + 31.0f * params.ringAge;
        float width = abs(distance(pixel, params.click) - radius);
        float alpha = saturate(2.0f - width) * (1.0f - params.ringAge);
        color = mix(color, float3(1.0f, 0.55f, 0.13f), alpha);
    }
    if (params.cursorScale > 0.0f) {
        float distance = cursorDistance((pixel - params.cursor) / params.cursorScale) * params.cursorScale;
        color = mix(color, float3(0.07f, 0.10f, 0.15f), saturate(2.2f - distance));
        color = mix(color, float3(1.0f), saturate(0.5f - distance));
    }
    return color;
}

kernel void compose_nv12(
    texture2d<float, access::sample> srcY [[texture(0)]],
    texture2d<float, access::sample> srcUV [[texture(1)]],
    texture2d<float, access::write> outY [[texture(2)]],
    texture2d<float, access::write> outUV [[texture(3)]],
    texture2d<float, access::sample> webcamY [[texture(4)]],
    texture2d<float, access::sample> webcamUV [[texture(5)]],
    texture2d<float, access::sample> mask [[texture(6)]],
    texture2d<float, access::read> caption [[texture(7)]],
    texture2d<float, access::sample> wallpaper [[texture(8)]],
    constant Composition &params [[buffer(0)]],
    uint2 quad [[thread_position_in_grid]]) {
    if (quad.x >= outUV.get_width() || quad.y >= outUV.get_height()) {
        return;
    }
    uint2 base = quad * 2;
    float2 center = float2(base) + 1.0f;
    float2 halfSize = params.size * 0.5f - params.inset;
    float2 edge = halfSize - abs(center - params.size * 0.5f);
    bool screen = all(edge >= 1.0f) && any(edge >= params.radius + 1.0f);
    bool cursorNearby = params.cursorScale > 0.0f &&
        all(abs(center - params.cursor) < 35.0f * params.cursorScale + 4.0f);
    bool ringNearby = params.ringAge >= 0.0f && all(abs(center - params.click) < 44.0f);
    bool decorated = cursorNearby || ringNearby || inside(center, params.webcam, 1.0f)
        || inside(center, params.caption, 1.0f);

    if (!decorated && params.passthrough) {
        outY.write(srcY.read(base), base);
        outY.write(srcY.read(base + uint2(1,0)), base + uint2(1,0));
        outY.write(srcY.read(base + uint2(0,1)), base + uint2(0,1));
        outY.write(srcY.read(base + uint2(1,1)), base + uint2(1,1));
        outUV.write(srcUV.read(quad), quad);
        return;
    }
    // The linear BT.709 transform cancels exactly away from overlays. Sample
    // luma at each pixel center and chroma at the center of the 2x2 footprint.
    if (screen && !decorated && !params.source601) {
        for (uint i = 0; i < 4; ++i) {
            uint2 pixel = base + uint2(i & 1, i >> 1);
            float2 uv = params.origin + (float2(pixel) + 0.5f) * params.step;
            outY.write(srcY.sample(linearSampler, uv), pixel);
        }
        outUV.write(srcUV.sample(linearSampler, params.origin + center * params.step), quad);
        return;
    }
    float2 chroma = 0.0f;
    for (uint i = 0; i < 4; ++i) {
        uint2 pixel = base + uint2(i & 1, i >> 1);
        float2 point = float2(pixel) + 0.5f;
        float2 uv = params.origin + point * params.step;
        float3 color = rgb(srcY.sample(linearSampler, uv).r, srcUV.sample(linearSampler, uv).rg,
                           params.source601);
        float alpha = roundedMask(point - params.size * 0.5f, halfSize, params.radius);
        float3 background = mix(params.top.rgb, params.bottom.rgb, point.y / params.size.y);
        if (alpha < 1.0f) {
            if (wallpaper.get_width() > 1) {
                float2 imageSize = float2(wallpaper.get_width(), wallpaper.get_height());
                float2 ratio = params.size / imageSize;
                float2 loc = (point / params.size - 0.5f) * ratio / max(ratio.x, ratio.y) + 0.5f;
                background = wallpaper.sample(linearSampler, loc).rgb;
            }
            float blur = max(1.0f, params.size.x * 0.018f);
            float2 distance = abs(point - params.size * 0.5f - float2(0, blur * 0.4f)) - halfSize + params.radius;
            float outside = max(0.0f, length(max(distance, 0.0f)) - params.radius);
            background *= 1.0f - params.shadow * exp(-outside * outside / (blur * blur));
        }
        color = mix(background, color, alpha);
        if (cursorNearby || ringNearby) {
            color = pointer(color, point, params);
        }
        if (inside(point, params.webcam)) {
            float2 location = (point - params.webcam.xy) / params.webcam.zw;
            float3 camera = rgb(webcamY.sample(linearSampler, location).r,
                                webcamUV.sample(linearSampler, location).rg, params.webcam601);
            float opacity = params.useMask ? mask.sample(linearSampler, location).r : 1.0f;
            color = mix(color, camera, opacity);
        }
        if (inside(point, params.caption)) {
            float4 layer = caption.read(uint2(point - params.caption.xy));
            color = layer.rgb + color * (1.0f - layer.a);
        }
        float3 result = yuv709(color);
        outY.write(float4(result.x), pixel);
        chroma += result.yz;
    }
    outUV.write(float4(chroma * 0.25f, 0.0f, 1.0f), quad);
}
