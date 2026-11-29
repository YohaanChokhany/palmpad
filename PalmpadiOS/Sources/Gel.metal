#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The trackpad's gel (2026-11-28): each finger presses a dent into a lit surface with a fine
// texture, so the dent shows by its light and by how it bends the texture. Moving, the dent
// stretches into a wake with a small bulge in front, and the texture near the finger is
// dragged along with it. `SurfaceFeel` springs the depths; after a lift a depth overshoots
// below zero, and the dent becomes a bump.
//
// Dents are six floats each: x, y, depth, radius, vx, vy (points and points per second).

struct GelField {
    float height;     // 0 flat, about -1 at a full dent's centre
    float2 drag;      // how far the texture is pulled with the fingers, in points
};

static GelField gelField(float2 p, device const float *dents, int count) {
    GelField field = { 0, float2(0) };
    for (int i = 0; i + 5 < count; i += 6) {
        float depth = dents[i + 2];
        if (fabs(depth) < 0.0005) continue;
        float2 q = p - float2(dents[i], dents[i + 1]);
        float r = dents[i + 3];
        float2 v = float2(dents[i + 4], dents[i + 5]);
        float speed = length(v);
        float2 u = speed > 1.0 ? v / speed : float2(1, 0);
        float along = dot(q, u);
        float across = q.x * u.y - q.y * u.x;
        float stretch = min(speed / 1400.0, 0.9);
        // Longer behind the finger (the wake), a little tighter ahead of it.
        float ra = along < 0 ? r * (1.0 + 1.6 * stretch) : r * (1.0 - 0.25 * stretch);
        float well = exp(-(along * along / (ra * ra) + across * across / (r * r)));
        float2 b = float2(along - r * 0.95, across);
        float bulge = 0.45 * stretch * exp(-(b.x * b.x / (0.18 * r * r) + b.y * b.y / (0.55 * r * r)));
        field.height += depth * (bulge - well);
        // The texture under the finger moves with it, fading out around the dent: up to
        // about 18 pt at a brisk drag.
        float2 pulled = v * 0.015;
        float pulledLength = length(pulled);
        if (pulledLength > 18.0) pulled *= 18.0 / pulledLength;
        float grip = exp(-dot(q, q) / (2.2 * r * r));
        field.drag += clamp(depth, 0.0, 1.0) * grip * pulled;
    }
    return field;
}

// A smooth, slowly varying field for the contour and aurora textures.
static float waves(float2 q) {
    return sin(q.x * 0.011 + sin(q.y * 0.007) * 2.0)
         + sin(q.y * 0.013 - q.x * 0.004 + 1.3)
         + 0.6 * sin((q.x + q.y) * 0.019 + 2.1);
}

// How much ink a texture puts at `q` (0 to 1), with lines about 1 pt wide.
static float silk(float2 q) {
    // Fine diagonal threads with a gentle wave, like a woven sheet.
    const float spacing = 7.0;
    float t = (q.x * 0.7071 + q.y * 0.7071 + 4.0 * sin(q.y * 0.017 - q.x * 0.009)) / spacing;
    float d = fabs(fract(t) - 0.5) * spacing;
    return 1.0 - smoothstep(0.25, 0.95, d);
}

static float contours(float2 q) {
    const float levels = 3.2;
    float n = waves(q) * levels;
    // The line's width in field units, from the field's slope (a fixed width looked blotchy).
    float slope = length(float2(waves(q + float2(1, 0)) - waves(q - float2(1, 0)),
                                waves(q + float2(0, 1)) - waves(q - float2(0, 1))) * 0.5) * levels;
    float d = fabs(fract(n) - 0.5) / max(slope, 0.0005);
    return 1.0 - smoothstep(0.3, 1.1, d);
}

static float3 aurora(float2 q) {
    // A soft iridescent wash: hue drifts across the pad and with the field.
    float h = waves(q * 0.6) * 0.18 + (q.x + q.y) * 0.0006;
    return 0.5 + 0.5 * cos(6.2832 * (h + float3(0.0, 0.33, 0.67)));
}

[[ stitchable ]] half4 gel(float2 position, half4 color, float2 size,
                           device const float *dents, int count, half4 ink, float texture, float scale) {
    const float e = 1.5;
    GelField here = gelField(position, dents, count);
    float h = here.height;
    float2 grad = float2(gelField(position + float2(e, 0), dents, count).height - gelField(position - float2(e, 0), dents, count).height,
                         gelField(position + float2(0, e), dents, count).height - gelField(position - float2(0, e), dents, count).height) / (2.0 * e);
    // A full dent is about 14 pt deep (less on a smaller pad, so it keeps its shape).
    float2 slope = grad * 14.0 * scale;
    float3 n = normalize(float3(-slope, 1.0));

    // Light from the top left, as Apple's glass is lit.
    float3 light = normalize(float3(-0.35, -0.6, 1.0));
    float diffuse = dot(n, light) - light.z;
    float3 halfway = normalize(light + float3(0, 0, 1));
    float spec = max(pow(max(dot(n, halfway), 0.0), 90.0) - pow(halfway.z, 90.0), 0.0);
    float shade = clamp(-h, 0.0, 1.0) * 0.10;
    float pressed = clamp(-h, 0.0, 1.0);

    // The texture, seen through the gel: bent by the slope and dragged with the fingers.
    // In the pattern's own units: a smaller pad (`scale` below 1) shows it finer, as the real
    // trackpad's would look shrunk.
    float2 q = (position - slope * 22.0 - here.drag * scale) / max(scale, 0.05);
    float3 rgb = float3(color.rgb);
    if (texture < 0.5) {
        rgb = mix(rgb, float3(ink.rgb), silk(q) * (0.07 + 0.08 * pressed));
    } else if (texture < 1.5) {
        rgb = mix(rgb, float3(ink.rgb), contours(q) * (0.10 + 0.10 * pressed));
    } else if (texture < 2.5) {
        rgb = mix(rgb, aurora(q), 0.10 + 0.12 * pressed);
    }
    // 3 and above: plain, no texture.

    rgb += diffuse * 0.35 - shade + spec * 0.5;
    return half4(half3(clamp(rgb, 0.0, 1.0)), color.a);
}
