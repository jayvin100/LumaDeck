#include <metal_stdlib>
using namespace metal;

// Tidal Array. Coordinates are in display pixels, RGB is linear BT.2020 in cd/m².
// All random fields are functions of world coordinates, never the frame index.
float hash(int2 cell) {
    uint h = uint(cell.x) * 0x9e3779b1u + uint(cell.y) * 0x85ebca77u;
    h = (h ^ (h >> 16)) * 0x7feb352du;
    h = (h ^ (h >> 15)) * 0x846ca68bu;
    return float(h ^ (h >> 16)) * (1.0f / 4294967296.0f);
}
float noise(float2 p) {
    int2 i = int2(floor(p));
    float2 f = smoothstep(0.0f, 1.0f, fract(p));
    return mix(mix(hash(i), hash(i + int2(1,0)), f.x),
               mix(hash(i + int2(0,1)), hash(i + int2(1,1)), f.x), f.y);
}
float terrain(float2 p) {
    return 0.52f * noise(p) + 0.27f * noise(p * 2.13f) +
           0.14f * noise(p * 4.27f) + 0.07f * noise(p * 9.7f);
}
float coverage(float distance) {
    return saturate(0.5f - distance);
}
float line(float offset, float width) {
    return coverage(abs(offset) - 0.5f * width);
}
float repeatCenter(float x, float pitch) {
    return pitch * (fract(x / pitch + 0.5f) - 0.5f);
}
float box(float2 p, float2 halfSize) {
    float2 d = abs(p) - halfSize;
    return coverage(max(d.x, d.y));
}
float3 estuary(float2 p, float t, bool night) {
    float depth = p.y - 913.0f;
    float2 light = p - (night ? float2(810, 386) : float2(2200, 660));
    float3 sun = night ? float3(520,675,780) : float3(1000,817,455);
    float3 horizon = night ? float3(0.6,2,5) : float3(133,78,42);
    float3 col;
    if (depth < 0.0f) {
        float v = p.y / 913.0f;
        col = mix(night ? float3(0.001,0.002,0.012) : float3(2,8,25), horizon, v*v*v);
        if (night) {
            float2 sky = p / 29.0f;
            int2 cell = int2(floor(sky));
            float2 star = 0.1f + 0.8f * float2(hash(cell), hash(cell + 1));
            float power = hash(cell + 3);
            if (power > 0.82f)
                col += (5.0f + 130.0f * (power - 0.82f)) *
                       coverage(length((fract(sky) - star) * 29.0f) - power * 0.84f);
        }
        float radius = length(light);
        col += sun * (night ? 0.00045f : 0.18f) * exp(-radius / 327.0f);
        col = mix(col, sun, coverage(radius - (night ? 76.0f : 121.0f)));
        float2 uv = (p - float2(t * 0.8f,0)) / float2(417,86);
        float vapour = terrain(uv + 0.39f * noise(uv * 0.62f));
        col = mix(col, horizon * (0.37f + 0.26f * vapour),
                  0.78f * smoothstep(0.47f,0.67f,vapour) * smoothstep(115.0f,295.0f,p.y));

        // Multiple overlapping ridges, small buildings and a broken line of harbor lights.
        for (int layer = 0; layer < 3; layer++) {
            float ridge = 877.0f - (347.0f - 104.0f * layer) *
                terrain(float2(p.x / 420.0f, 23.4f * layer + 9.2f)) -
                3.8f * noise(float2(p.x / 4.5f,layer));
            float3 rock = (night ? float3(0.025,0.081,0.155) : float3(5,8,12)) *
                          (3.3f - layer) * (0.4f + terrain(p / float2(54,87)));
            col = mix(col, rock, coverage(ridge - p.y));
        }
        if (p.y > 814.0f) {
            float roof = 908.0f - 92.0f * hash(int2(floor(p.x / 29.0f),12));
            float lit = hash(int2(floor(p / float2(6,9))));
            float3 wall = night ? float3(0.004,0.012,0.019) : float3(1,2,3);
            if (lit > 0.57f) wall += float3(189,95,39) * lit *
                box(float2(repeatCenter(p.x,6), repeatCenter(p.y,9)),float2(1.7,1.1));
            col = mix(col, wall, coverage(roof - p.y));
        }
    } else {
        float2 uv = float2(p.x - 1.4f * t,depth) / float2(55,7);
        float wave = terrain(uv + float2(3.8f * noise(uv * 0.113f),0.03f * t));
        float ripple = noise(uv * float2(4.2,2.9) + 5.0f * wave);
        float3 water = night ? float3(0.003,0.042,0.088) : float3(1.6,6.5,12);
        col = mix(horizon * 0.34f,water,smoothstep(-185.0f,390.0f,depth)) *
              (0.19f + 2.0f * wave * wave + 0.8f * ripple);
        float reflection = exp(-abs(light.x + (wave - 0.5f) * 215.0f) / (82.0f + 0.32f * depth));
        col += sun * reflection * (0.01f + smoothstep(0.71f,0.89f,0.5f * (wave + ripple)));
    }
    return col;
}

float3 turbines(float3 col, float2 p, float t, bool night) {
    float spacing = 810.0f;
    float local = repeatCenter(p.x,spacing);
    float id = floor(p.x / spacing + 0.5f);
    float h = hash(int2(id,6));
    float2 q = float2(local, p.y - 569.0f + 173.0f * h);
    float3 steel = night ? float3(0.13,0.35,0.61) : float3(69,72,62);
    float3 rim = night ? float3(12,21,32) : float3(370,289,202);
    float tower = 8.0f + 0.013f * q.y;
    float seam = line(repeatCenter(q.y,44),1.2f);
    float3 surface = steel * (0.13f + 0.53f * smoothstep(-tower,tower,local)) * (1 - seam * 0.7f);
    surface += rim * line(local - tower + 1.1f,2);
    col = mix(col,surface,coverage(max(abs(local) - tower,max(-q.y,p.y - 1001.0f))));
    float angle = t * (0.019f + 0.021f * h) + id;
    for (int blade = 0; blade < 3; blade++) {
        float2 dir = float2(cos(angle),sin(angle));
        float a = dot(dir,q);
        float b = dot(float2(-dir.y,dir.x),q) - a * a * 0.00017f;
        float width = 12.0f - 0.031f * a;
        float dist = max(abs(b) - width,max(-a,a - 314.0f));
        float3 coat = a > 286.0f ? float3(46,4,1) : steel;
        col = mix(col,coat * (0.28f + 0.5f * smoothstep(-width,width,b)) +
                  rim * line(b - width + 1.1f,1.7f),coverage(dist));
        angle += 2.0943951f;
    }
    col = mix(col,steel * 0.22f,coverage(length(q) - 17.0f));
    col = mix(col,float3(907,46,13),coverage(length(q) - 3.7f));
    return col;
}

float3 railing(float3 col, float2 p, bool night) {
    float height = p.y - 1210.0f;
    if (height < -11.0f) return col;
    float3 base = night ? float3(0.005,0.011,0.025) : float3(0.2,0.46,0.71);
    float3 edge = night ? float3(3,7,11) : float3(94,153,172);
    float2 strands = float2(p.x + 0.68f * height,p.x - 0.68f * height) / 1.2093f;
    float mesh = min(abs(repeatCenter(strands.x,24)),abs(repeatCenter(strands.y,24)));
    col = mix(col,base,coverage(max(-height,mesh - 1.12f)));
    float post = repeatCenter(p.x,342);
    float rail = min(abs(height),abs(height - 326.0f));
    float3 steel = base * (1 + 2.0f * noise(p / float2(8,2)));
    steel += edge * (line(rail - 8,1.6f) + line(post - 12,1.2f));
    col = mix(col,steel,coverage(max(-10.0f-height,min(rail - 10.0f,abs(post) - 14.0f))));
    col = mix(col,edge,coverage(length(float2(post,rail - 2.0f)) - 3.2f));
    return col;
}

// Original 5 × 7 bitmap lettering. Each byte holds one row.
//                         T  I  D  A  L     0  7     /     1  2  .  5
constant uchar label[7][15] = {
    {31,31,30,14,16,0,14,31,0, 1,0, 4,14,0,31},
    { 4, 4,17,17,16,0,17, 1,0, 1,0,12,17,0,16},
    { 4, 4,17,17,16,0,19, 2,0, 2,0, 4, 1,0,16},
    { 4, 4,17,31,16,0,21, 4,0, 4,0, 4, 2,0,30},
    { 4, 4,17,17,16,0,25, 8,0, 8,0, 4, 4,0, 1},
    { 4, 4,17,17,16,0,17, 8,0,16,0, 4, 8,0,17},
    { 4,31,30,17,31,0,14, 8,0,16,0,14,31,4,14}
};
float lettering(float2 p, float scale) {
    if (any(p < 0.0f)) return 0;
    int2 pixel = int2(p / scale);
    if (pixel.x >= 90 || pixel.y >= 7 || pixel.x % 6 == 5) return 0;
    return float((label[pixel.y][pixel.x / 6] >> (4 - pixel.x % 6)) & 1);
}
float3 overlay(float3 col, float2 p) {
    float3 white = float3(203);
    float3 accent = float3(17,276,194);
    if (p.x < 520 && p.y < 182) {
        col = mix(col,float3(0.009,0.016,0.034),box(p - float2(280,115),float2(224,57)));
        col = mix(col,white,lettering(p - float2(78,80),4));
        col = mix(col,accent,lettering(p - float2(78,129),2));
        for (int i = 0; i < 16; i++)
            col = mix(col,i < 11 ? accent : float3(2),
                      box(p - float2(295 + 10 * i,136),float2(3,7)));
    }
    float2 q = abs(p - float2(1512,850.5));
    if (all(q < 86.0f)) {
        float radius = length(q);
        float ring = line(radius - 49.0f,1.5f) * smoothstep(6.0f,10.0f,min(q.x,q.y));
        float tick = box(float2(max(q.x,q.y) - 59.0f,min(q.x,q.y)),float2(19,1));
        col = mix(col,white,max(ring,tick));
        col = mix(col,accent,coverage(radius - 2.1f));
    }
    if (q.x < 464 && p.y < 105) {
        float extent = abs(repeatCenter(q.x,90)) < 2.0f ? 12.0f : 5.0f;
        col = mix(col,white,box(float2(repeatCenter(q.x,18),p.y - 83.0f + extent),
                                float2(0.8,extent)));
    }
    return col;
}

float3 pq(float3 nits) {
    float3 v = pow(nits / 10000.0f, float3(2610.0f/16384.0f));
    return pow((3424.0f/4096.0f + (2413.0f/128.0f) * v) /
               (1.0f + (2392.0f/128.0f) * v), float3(2523.0f/32.0f));
}

kernel void renderScene(constant uint &frame [[buffer(0)]],
                        device float4 *image [[buffer(1)]], device ushort *rgb [[buffer(2)]],
                        uint2 xy [[thread_position_in_grid]]) {
    bool night = frame >= 60;
    float t = float(frame % 60);
    float acceleration = clamp(t - 19.0f,0.0f,16.0f);
    float pan = 0.375f * t + 0.625f * acceleration * acceleration + 20.0f * max(t - 35.0f,0.0f);
    if (night) pan = 670.0f - pan;
    float2 p = float2(xy) + 0.5f;
    float3 col = estuary(p + float2(pan,0),t,night);
    col = turbines(col,p + float2(1.24f * pan,0),t,night);
    col = railing(col,p + float2(1.91f * pan,0),night);
    col = clamp(overlay(col,p),0.0f,1000.0f);
    uint i = xy.y * 3024 + xy.x;
    image[i] = float4(col,1);
    if (frame % 6 == 0) {
        ushort3 codes = ushort3(round(pq(col) * 1023.0f));
        rgb[3*i] = codes.r;
        rgb[3*i+1] = codes.g;
        rgb[3*i+2] = codes.b;
    }
}

// The ratio is 63/40 on both axes. Intersect pixel boxes on a common integer
// lattice so that endpoints, odd height and fractional phases all line up.
kernel void downsample(constant uint &frame [[buffer(0)]],
                       device const float4 *image [[buffer(1)]], device float4 *planes [[buffer(2)]],
                       uint2 xy [[thread_position_in_grid]]) {
    uint2 lo = xy * 63;
    uint2 hi = lo + 63;
    float3 sum = 0;
    for (uint y = lo.y / 40; y * 40 < hi.y; y++) {
        uint dy = min(hi.y,(y+1)*40) - max(lo.y,y*40);
        for (uint x = lo.x / 40; x * 40 < hi.x; x++) {
            uint dx = min(hi.x,(x+1)*40) - max(lo.x,x*40);
            sum += image[y * 3024 + x].rgb * float(dx * dy);
        }
    }
    float3 code = pq(sum / 3969.0f);
    float y = dot(code,float3(0.2627,0.6780,0.0593));
    planes[xy.y * 1920 + xy.x] = float4(y,(code.b-y)/0.9407f,(code.r-y)/0.7373f,0);
}

// Left-sited chroma. A symmetric 1:2:1 low-pass at even x and two rows
// centered between luma rows. Only quantize after the chroma filter.
kernel void pack420(constant uint &frame [[buffer(0)]],
                    device const float4 *planes [[buffer(1)]], device ushort *out [[buffer(2)]],
                    uint2 xy [[thread_position_in_grid]]) {
    float2 chroma = 0;
    for (uint row = 0; row < 2; row++) {
        uint i = (xy.y * 2 + row) * 1920 + xy.x * 2;
        float4 a = planes[i], b = planes[i+1];
        chroma += planes[xy.x == 0 ? i : i-1].yz + 2.0f * a.yz + b.yz;
        out[i] = ushort(round(64.0f + 876.0f * a.x));
        out[i+1] = ushort(round(64.0f + 876.0f * b.x));
    }
    uint i = 1920 * 1080 + xy.y * 960 + xy.x;
    out[i] = ushort(round(512.0f + 56.0f * chroma.x));
    out[i + 960 * 540] = ushort(round(512.0f + 56.0f * chroma.y));
}
