#include <metal_stdlib>
using namespace metal;
struct Node {
    float4 low, high;
};
struct Shot {
    float4 eye;     // xyz, lens
    float4 forward; // xyz, focal distance
    float4 side;    // xyz, aperture
    float4 up;      // xyz, sample count
    float4 mixin;   // micro view, TX bit, trace overlay, USB flag or negative Pico bus levels
    float4 frame;   // width, height, exposure, temporal seed
};
constexpr sampler smp(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
constant float3 cyan = float3(.035, .67, 1.);
constant float3 gold = float3(1., .49, .093);
constant float3 mint = float3(.04, 1., .61);
constant float3 white = float3(1.);
constant float3 warm = float3(1., .76, .49);
constant float3 cool = float3(.39, .66, 1.);
float hash(float2 p) {
    float3 q = fract(float3(p.xyx) * float3(.1031, .1030, .0973));
    q += dot(q, q.yzx + 33.33);
    return fract((q.x + q.y) * q.z);
}
float noise(float2 p) {
    float2 s = floor(p), u = fract(p);
    u = u * u * (3. - 2. * u);
    return mix(mix(hash(s), hash(s + float2(1, 0)), u.x), mix(hash(s + float2(0, 1)), hash(s + 1), u.x), u.y);
}
float sat(float x) { return clamp(x, 0.f, 1.f); }
float sq(float x) { return x * x; }
float3 studio(float3 v, float rough) {
    float3 a = mix(.025 * cool, .18 * float3(.54, .65, .82), sat(v.z + .3));
    // Warm strip lights and cool reflectors in a dark studio.
    float2 uv = v.xy / max(.1f, v.z + .21f);
    float3 s = warm * 2.7 * exp(-sq((uv.x - .43 * uv.y + .79) / (.20 + rough)) - .6 * sq(uv.y));
    s += cool * 2.8 * exp(-sq((uv.x + .31 * uv.y - .64) / (.16 + rough)) - .45 * sq(uv.y - .24));
    s += white * 2.1 * exp(-sq((uv.y - .08 * uv.x - .82) / (.085 + rough)) - .85 * sq(uv.x));
    s += warm * 3.1 * exp(-sq((uv.y + .15 * uv.x + .78) / (.075 + rough)) - .7 * sq(uv.x));
    s += cool * 1.6 * exp(-sq((uv.x - .15 * uv.y + .28) / (.03 + rough)) - .55 * sq(uv.y - .22));
    s += float3(.44, .55, .69) * exp(-sq(v.z / (.084 + rough)));
    return a + s / (1. + rough * 3.);
}
bool bounds(float3 o, float3 inv, float3 a, float3 b, float t, thread float &near) {
    float3 k = (a - o) * inv, l = (b - o) * inv;
    near = max(max(min(k, l).x, min(k, l).y), min(k, l).z);
    float3 hi = max(k, l);
    return near < t && min(min(hi.x, hi.y), hi.z) > max(near, 0.f);
}
// Exact finite cylinders with spherical wire joints.
float capsule(float3 o, float3 d, float3 a, float3 b, float r) {
    float3 v = b - a, w = o - a;
    float vv = dot(v, v), vd = dot(v, d), vw = dot(v, w), dw = dot(d, w);
    float A = vv - vd * vd, B = vv * dw - vw * vd, C = vv * (dot(w, w) - r * r) - vw * vw;
    float h = B * B - A * C;
    if (h < 0.)
        return 1e8;
    float t = (-B - sqrt(h)) / A;
    float k = vw + t * vd;
    if (k > 0. && k < vv)
        return t;
    w = o - ((k < 0.) ? a : b);
    float g = dot(d, w);
    h = g * g - dot(w, w) + r * r;
    return h > 0. ? -g - sqrt(h) : 1e8;
}
float query(device const Node *tree, float3 o, float3 d, float limit, bool any, thread int &hit) {
    float3 inv = 1.f / (d + float3(1e-10));
    int count = int(tree[0].high.w);
    float t = limit;
    hit = -1;
    for (int i = 0; i < count;) {
        Node b = tree[i];
        float f;
        int m = int(b.low.w);
        float3 a = b.low.xyz, c = b.high.xyz;
        if (m == 21 || m >= 32) {
            f = capsule(o, d, a, c, b.high.w);
        } else {
            bool yes = bounds(o, inv, a, c, t, f);
            if (m == 0) {
                i = yes ? i + 1 : int(b.high.w);
                continue;
            }
            if (!yes) {
                i++;
                continue;
            }
            if (m == 22 || m == 23) {
                float2 delta = (o.xy + d.xy * f - (a.xy + c.xy) * .5) * 2. / (c.xy - a.xy);
                if (dot(delta, delta) > 1.) {
                    i++;
                    continue;
                }
            }
        }
        if (f > .00001 && f < t) {
            hit = i;
            t = f;
            if (any)
                return t;
        }
        i++;
    }
    return t;
}

float3 nrm(Node b, float3 pos) {
    int m = int(b.low.w);
    float3 a = b.low.xyz, c = b.high.xyz;
    if (m == 21 || m >= 32) {
        float3 v = c - a;
        return normalize(pos - (a + v * sat(dot(pos - a, v) / dot(v, v))));
    }
    if (m == 22)
        return normalize(float3((pos.xy - (a.xy + c.xy) * .5) * .064, 1.));
    float3 r = min((c - a) * .49, float3(b.high.w));
    return normalize(pos - clamp(pos, a + r, c - r));
}
float3 maskSurface(float3 pos, float3 d, float3 R, float footprint, constant Shot &cam, texture2d<float> mask,
                   texture2d<float> wires) {
    float lod = log2(max(.01f, footprint * 9.5f));
    float2 uv = pos.xy * float2(9.5 / 8192., 9.5 / 7168.);
    float4 layers = mask.sample(smp, uv, level(lod));
    float4 smooth = mask.sample(smp, uv, level(lod + 1.9));
    float3 base = float3(.014, .019, .032);
    base += float3(.135, .076, .035) * layers.x + float3(.034, .12, .17) * layers.y;
    base = mix(base, float3(.40, .27, .15), layers.z * .72);
    base = mix(base, float3(.54, .47, .37), layers.w * .85);
    float detail = dot(layers - smooth, float4(.095, .21, .115, .22));
    base *= max(.15f, .84f + detail * 2.8f);
    float dir = dot(uv, float2(.78, -.31)) + .8 * d.x - .32 * d.y;
    float3 irid = .5 + .5 * cos(dir * 18. + float3(0, 2.1, 4.2));
    float light = exp(-sq((dir - .13) * 5.5)) + exp(-sq((dir - .86) * 4.4));
    float coat = 1. - smoothstep(.2, 2.8, cam.mixin.z * 2. + 4. * sat((90. - cam.forward.w) * .025));
    float3 reflection = studio(R, .055);
    base = base * (.56 + .9 * reflection) + (.025 + .075 * coat) * reflection;
    base += light * irid * float3(.085, .14, .18) * (.23 + .77 * coat);
    base = mix(base, base * .42, cam.mixin.z);
    if (cam.mixin.z > .001) {
        float4 w = wires.sample(smp, uv, level(lod - 2.));
        base += (cyan * w.r + gold * w.g + mint * w.b + float3(.85, .28, .96) * w.a) * cam.mixin.z * 3.5;
    }
    return base;
}

float3 shade(device const Node *tree, float3 o, float3 d, float2 ran, constant Shot &cam,
             texture2d<float> mask, texture2d<float> wires, bool micro) {
    int id;
    float t = query(tree, o, d, 50000., false, id);
    float3 p = o + t * d;
    float3 N = float3(0, 0, 1);
    float gran = 0.;
    if (id < 0) {
        if (d.z >= 0.)
            return micro ? float3(.05, .074, .115) : float3(.003, .006, .012);
        t = ((micro ? 0. : -193.) - o.z) / d.z;
        if (t < 0.)
            return float3(.035, .049, .067);
        p = o + t * d;
    } else
        N = nrm(tree[id], p);
    int m = id < 0 ? (micro ? 12 : 18) : int(tree[id].low.w);
    float foot = t * cam.eye.w / cam.frame.x;
    float3 R = reflect(d, N);
    if (m == 17)
        return maskSurface(p, d, R, foot, cam, mask, wires);
    float3 albedo = float3(.46, .51, .58);
    float shift = 1. - abs(dot(N, d));
    float rough = .10;
    float fuzz = noise((p.xy + p.z * float2(.37, 1.2)) * (micro ? 85. : .39)) - .5;
    float grain = noise((p.xy + p.z * float2(.3, 1.7)) * (micro ? float2(70., 6.) : float2(.06, .68))) - .5;
    float3 emission = 0.;
    const bool usb = cam.mixin.w > .5;
    const float3 glow = usb ? mint : gold;
    if (micro) {
        if (m == 1)
            albedo = float3(.41, .34, .30);
        if (m == 2)
            albedo = float3(.44, .5, .56);
        if (m == 3 || m == 8)
            albedo = float3(.57, .53, .46);
        if (m == 4)
            albedo = float3(.52, .56, .63);
        if (m == 5 || m == 6 || m == 7 || m == 9)
            albedo = float3(.5, .4, .32);
        if (m == 10 || m == 11)
            albedo = float3(.29, .215, .16);
        if (m == 12)
            albedo = float3(.04, .06, .09);
        if (m == 8 || m == 9) {
            albedo = usb ? float3(.035, .29, .30) : float3(.87, .41, .095);
            emission = (usb ? float3(.012, .94, .72) : float3(1., .31, .033)) * cam.mixin.y * (1.9 + shift * 1.6);
        }
        if (m != 8 && m != 9 && p.x >= (usb ? 533.18 : 547.6) && p.x < (usb ? 539.62 : 564.1))
            emission += exp(-length(float2(p.y - (usb ? 332.22 : 317.52), p.z - 3.27)) * 3.2) * cam.mixin.y * glow * .77;
    } else {
        if (m == 13 || m == 15)
            albedo = float3(.027, .038, .058);
        if (m == 16)
            albedo = float3(.047, .050, .064);
        if (m == 18) {
            albedo = float3(.021, .040, .050) * (id < 0 ? 1. : 1.65);
            rough = .225;
        }
        if (m == 19 || m == 20 || m == 21 || m == 22 || m == 23)
            albedo = float3(1., .572, .172) * (m == 19 ? .71 : 1.);
        if (m == 24)
            albedo = float3(.46, .25, .115);
        if (m == 21 || m == 22 || m == 20)
            rough = .039;
        if (m == 25 || m == 28)
            albedo = m == 25 ? float3(.012, .185, .091) : float3(.047, .34, .18);
        if (m == 26 || m == 31)
            albedo = float3(m == 26 ? .89 : .44);
        if (m == 27) {
            float2 uv = abs(p.xy - (tree[id].low.xy + tree[id].high.xy) * .5);
            float r = length(uv);
            albedo = r < 43. ? float3(.008) : (r < 53. ? float3(.27, .12, .04) : gold);
        }
        if (m == 30)
            emission = mint * 1.8;
        if (m >= 32) {
            // GP2..17 routed by signal name onto UI[7:0] and UO[7:0].
            int bit = m - 32;
            float3 color = bit == 7 ? gold : bit == 14 ? mint : bit < 8 ? cyan : float3(.74, .23, .95);
            bool high = (uint(-cam.mixin.w) & (1u << bit)) != 0;
            albedo = .053 + .20 * color;
            emission = color * (high ? 1.02 : .015);
        }
    }
    float grainWeight = 1. - smoothstep(.5, 3., foot * (micro ? 38. : .35));
    albedo *= 1. + grainWeight * (grain * .25 + fuzz * .17);
    rough += fuzz * .045 * grainWeight;
    float3 key = normalize(float3(-.72, .24, .93) + .45 * float3(ran.x - .5, ran.y - .5, 0.));
    float3 origin = p + N * (micro ? .0006 : .02);
    int blocker;
    float nd = sat(dot(N, key));
    if (nd > .001)
        query(tree, origin, key, micro ? 6. : 1700., true, blocker);
    else
        blocker = 0;
    float sunlight = blocker < 0 ? nd : 0.;
    float3 ortho = normalize(cross(N, abs(N.z) < .99 ? float3(0, 0, 1) : float3(1, 0, 0)));
    float phi = 6.283185 * ran.y;
    float3 hemi = cos(phi) * ortho + sin(phi) * cross(ortho, N);
    float3 occDir = sqrt(ran.x) * hemi + sqrt(1. - ran.x) * N;
    float radius = micro ? 1.26 : 115.;
    float ao = query(tree, origin, occDir, radius, false, blocker) / radius;
    float3 reflected = studio(R, rough);
    int bounce;
    float rdist = query(tree, origin, R, micro ? 5. : 820., false, bounce);
    if (bounce >= 0) {
        int refID = int(tree[bounce].low.w);
        float3 nn = nrm(tree[bounce], origin + R * rdist);
        reflected = .04 * cool + .26 * studio(reflect(R, nn), .205);
        if (refID == 8 || refID == 9)
            reflected += glow * 1.72 * cam.mixin.y;
        if (refID >= 19 && refID <= 22)
            reflected *= gold;
    }
    float3 lit =
        (.105 + .14 * ao) * cool + .68 * sunlight * warm + .14 * sat(dot(N, float3(.67, -.4, .62))) * cool;
    float3 f = mix(albedo, float3(.92), pow(sat(shift), 5.) * .76);
    float k = (m == 13 || m == 18 || m == 15 || m == 16 || m == 24) ? .13 : 1.;
    if (m == 25 || m == 26 || m == 28 || m >= 30)
        k = .12;
    float3 color = albedo * lit * (.35 + .65 * ao) + f * reflected * k * (.53 + .47 * ao);
    if (m == 18 || m == 16 || m == 15 || m == 13)
        color += reflected * (.02 + .1 * sq(shift));
    color += emission;
    float haze = micro ? .46 * smoothstep(3., 16., t) : .15 * smoothstep(2000., 4200., t);
    if (cam.mixin.w < 0. && !micro)
        haze *= .54;
    return mix(color, float3(.063, .087, .122), haze);
}

kernel void raytrace(device const Node *carrier [[buffer(0)]], device const Node *chip [[buffer(1)]],
                     constant Shot &c [[buffer(3)]], texture2d<float> mask [[texture(0)]],
                     texture2d<float> wires [[texture(1)]],
                     texture2d<float, access::write> hdr [[texture(2)]],
                     uint2 pix [[thread_position_in_grid]]) {
    float2 resolution = c.frame.xy;
    float2 seed = float2(hash(float2(pix)), hash(float2(pix.yx) + .53));
    float3 C = 0.;
    int samples = int(c.up.w);
    for (int s = 0; s < samples; s++) {
        float2 j = fract(seed + float(s) * float2(.754877666, .56984029));
        float2 pos = (float2(pix) + j - resolution * .5) * float2(1., -1.) / resolution.x;
        float3 dir = c.forward.xyz + (pos.x * c.side.xyz + pos.y * c.up.xyz) * c.eye.w;
        float2 lens = fract(seed.yx + float(s) * float2(.4513, .2781));
        float3 delta =
            (c.side.xyz * cos(lens.x * 6.283) + c.up.xyz * sin(lens.x * 6.283)) * sqrt(lens.y) * c.side.w;
        dir = normalize(dir * c.forward.w - delta);
        float3 eye = c.eye.xyz + delta;
        float2 v = fract(float2(.37, .95) * seed + float(s) * float2(.618, .325));
        v.x = (float(s) + seed.y) / float(samples);
        float3 color = 0.;
        if (c.mixin.x < .9999)
            color = shade(carrier, eye, dir, v, c, mask, wires, false);
        if (c.mixin.x > .0001)
            color = mix(color, shade(chip, eye, dir, v, c, mask, wires, true), c.mixin.x);
        C += color;
    }
    hdr.write(float4(C / float(samples), 1.), pix);
}
kernel void grade(texture2d<float> hdr [[texture(2)]], device uchar4 *out [[buffer(2)]],
                  constant Shot &c [[buffer(3)]], uint2 p [[thread_position_in_grid]]) {
    constexpr sampler lin(coord::pixel, filter::linear, address::clamp_to_edge);
    float2 point = float2(p) + .5;
    float2 uv = point / c.frame.xy - .5;
    float3 col = hdr.sample(lin, point).xyz;
    float3 bloom = 0.;
    float2 dir = float2(.78, .626);
    for (int i = 0; i < 32; i++) {
        float radius = .00035 * float(1 + i) * c.frame.x;
        float3 sample = hdr.sample(lin, point + dir * radius).xyz;
        bloom += max(float3(0.), sample - .53) * (.045 / (1. + .09 * float(i)));
        dir = float2(-.73737 * dir.x - .67549 * dir.y, .67549 * dir.x - .73737 * dir.y);
    }
    col = (col + bloom) * c.frame.z * (1. - .88 * dot(uv, uv));
    col = (col * (2.51 * col + .03)) / (col * (2.43 * col + .59) + .14);
    col = pow(saturate(col), float3(.46));
    col += .012 * (hash(float2(p) + c.frame.w) - .5);
    out[p.y * uint(c.frame.x) + p.x] = uchar4(float4(saturate(col) * 255., 255.));
}
