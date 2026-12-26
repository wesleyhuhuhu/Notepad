#include <metal_stdlib>
#include <SwiftUI/SwiftUI_Metal.h>
using namespace metal;

// The website's orb (docs/index.html, FRAG), for the iPhone's own graphics.
static float h3(float3 p) { p = fract(p * .3183099 + .1); p *= 17.; return fract(p.x * p.y * p.z * (p.x + p.y + p.z)); }
static float n3(float3 x) {
    float3 i = floor(x), f = fract(x);
    f = f * f * (3. - 2. * f);
    return mix(mix(mix(h3(i), h3(i + float3(1, 0, 0)), f.x), mix(h3(i + float3(0, 1, 0)), h3(i + float3(1, 1, 0)), f.x), f.y),
               mix(mix(h3(i + float3(0, 0, 1)), h3(i + float3(1, 0, 1)), f.x), mix(h3(i + float3(0, 1, 1)), h3(i + float3(1, 1, 1)), f.x), f.y), f.z);
}
static float fbm(float3 p) { return .55 * n3(p) + .28 * n3(p * 2.03 + 7.) + .17 * n3(p * 4.1 + 3.); }

[[ stitchable ]] half4 orb(float2 position, half4 color, float2 r, float t, float e, float light, float3 a, float3 b, float3 c) {
    float2 p = (position - .5 * r) / (.5 * min(r.x, r.y));
    p.y = -p.y;
    float R = .70 + .012 * sin(t * 1.7) * (1. + e), d = length(p);
    if (d > 1.) return half4(0);
    float z = sqrt(max(0., R * R - d * d)) / R;
    float3 q = float3(p / R, z);
    float s = t * .22, k = cos(s), m = sin(s);
    q.xz = float2x2(float2(k, -m), float2(m, k)) * q.xz;
    float3 w = float3(fbm(q * 1.7 + t * .16), fbm(q * 1.7 + 4.7 - t * .13), fbm(q * 1.7 + 9.2 + t * .1));
    float f = fbm(q * 1.5 + 2.4 * w);
    float3 col = mix(a, b, smoothstep(.28, .66, f));
    col = mix(col, c, smoothstep(.46, .74, w.y) * .85);
    float vein = pow(max(0., 1. - abs(2. * fbm(q * 1.6 + 1.5 * w + t * .08) - 1.)), 5.);
    col += vein * (.16 + .2 * e) * mix(float3(1.), c, .35);
    float rim = pow(max(0., 1. - z), 2.6);
    col = col * (.50 + .62 * z) + rim * mix(b, c, .5 + .5 * p.y) * .95;
    float2 hl = p / R - float2(-.34, .42);
    col += exp(-dot(hl, hl) * 9.) * .42;
    float edge = 1. - smoothstep(R - 3. / r.x * 1.2, R + 1. / r.x * 1.2, d);
    float g = exp(-max(0., d - R) * (9. - 2.5 * e)) * (1. - smoothstep(.82, 1., d)) * (light > .5 ? .30 : .48);
    float3 halo = mix(b, c, .5 + .5 * p.y);
    float al = max(edge, g);
    return half4(half3(mix(halo * g, min(col, 1.), edge)), half(al));
}
