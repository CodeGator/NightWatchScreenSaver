struct Uniforms {
    res: vec2f,
    time: f32,
    fade: f32,
    seed: f32,
    // 1 on the main monitor (and in the preview), 0 on the others.
    main_screen: f32,
    // Where this screen's centre sits from the main one's, in main screen heights (y up), its
    // height relative to it, and a seed that all screens share.
    offset: vec2f,
    scale: f32,
    world: f32,
    // How fast things move; 1 is as designed.
    pace: f32,
    shooting_stars: f32,
    visitor: f32,
}

@group(0) @binding(0) var<uniform> u: Uniforms;
@group(0) @binding(1) var<storage, read> data: array<f32>;

@vertex
fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {
    let uv = vec2f(f32((i << 1u) & 2u), f32(i & 2u));
    return vec4f(uv * 2.0 - 1.0, 0.0, 1.0);
}

fn hash(n: f32) -> f32 {
    var x = bitcast<u32>(n + 1.5);
    x = (x ^ (x >> 16u)) * 0x45d9f3bu;
    x = (x ^ (x >> 16u)) * 0x45d9f3bu;
    x = x ^ (x >> 16u);
    return f32(x >> 8u) / 16777216.0;
}

fn hash2(a: f32, b: f32) -> f32 {
    return hash(a + hash(b) * 4099.0);
}

// Smooth 1D value noise.
fn noise(x: f32) -> f32 {
    let i = floor(x);
    let f = x - i;
    return mix(hash(i), hash(i + 1.0), f * f * (3.0 - 2.0 * f));
}

// Looking out across the gunwale of a small ship, at the sea and the stars.

// Where the horizon sits, from the middle of the screen, in screen heights.
const HORIZON = -0.12;
// How high the eye is above the water, in the same units as the waves.
const EYE = 0.2;
// Where the top of the gunwale sits amidships.
const RAIL = -0.37;
// The haze at the horizon, which the sea fades into.
const HAZE = vec3f(0.046, 0.076, 0.124);

fn noise2(p: vec2f) -> f32 {
    let i = floor(p);
    let f = smoothstep(vec2f(0.0), vec2f(1.0), p - i);
    return mix(mix(hash2(i.x, i.y), hash2(i.x + 1.0, i.y), f.x),
               mix(hash2(i.x, i.y + 1.0), hash2(i.x + 1.0, i.y + 1.0), f.x), f.y);
}

fn fbm(p: vec2f) -> f32 {
    return noise2(p) * 0.5 + noise2(p * 2.1 + 17.0) * 0.27 + noise2(p * 4.3 + 41.0) * 0.15 + noise2(p * 8.9 + 7.0) * 0.08;
}

fn turned(p: vec2f, a: f32) -> vec2f {
    return vec2f(p.x * cos(a) - p.y * sin(a), p.x * sin(a) + p.y * cos(a));
}

// The heavens at `q`, measured from the zenith.
fn sky(q: vec2f) -> vec3f {
    // The stars wheel very slowly about a pole off to one side.
    let pole = vec2f(-0.5, 0.9);
    let s = turned(q - pole, u.time * 0.0025) + pole;

    // Brightest at the horizon, darkest overhead, and dimmed by the thick air low down.
    let alt = max(q.y - HORIZON, 0.0);
    let ext = smoothstep(0.0, 0.10, alt);
    var col = mix(HAZE, vec3f(0.008, 0.015, 0.040), smoothstep(0.0, 0.9, alt));

    // The Milky Way, with its dark lanes.
    let band = turned(s - vec2f(0.0, 0.25), 0.55);
    let spine = band.y - 0.07 * sin(band.x * 2.3 + 1.0);
    let cloud = fbm(band * vec2f(4.0, 9.0) + u.world);
    let lane = smoothstep(0.42, 0.62, fbm(band * vec2f(7.0, 17.0) + 31.0)) * exp(-pow(spine / 0.055, 2.0));
    let milk = exp(-pow(spine / 0.17, 2.0)) * (0.35 + 1.3 * cloud * cloud) * (1.0 - 0.75 * lane) * ext;
    col += vec3f(0.085, 0.092, 0.135) * milk;

    for (var layer = 0; layer < 3; layer++) {
        let fl = f32(layer);
        let n = 13.0 + 34.0 * fl * fl * 0.8 + 21.0 * fl;
        let g = s * n + fl * 37.0;
        let cell = floor(g);
        let h = hash2(cell.x + fl * 101.0, cell.y + u.world);
        // Fainter stars crowd into the Milky Way.
        let rare = select(0.92, 0.965 - 0.12 * min(milk, 1.0), layer == 2);
        if (h < rare) {
            continue;
        }
        let at = 0.2 + 0.6 * vec2f(hash(h * 991.0), hash(h * 577.0));
        let mag = pow(hash(h * 313.0), 3.0);
        let px = n / u.res.y;
        let size = (select(1.1, 0.75, layer == 2) + 1.4 * mag) * px;
        let d = length(fract(g) - at);
        let twinkle = 0.78 + 0.22 * sin(u.time * (1.0 + 2.5 * hash(h * 71.0)) + h * 900.0);
        let tint = mix(vec3f(0.72, 0.82, 1.0), vec3f(1.0, 0.86, 0.68), hash(h * 47.0));
        var light = smoothstep(size * 1.5, size * 0.2, d);
        if (layer == 0) {
            light += 0.22 * exp(-d / (size * 2.2)) * mag;
        }
        col += tint * light * twinkle * (select(0.55, 0.35, layer == 2) + 0.75 * mag) * ext;
    }
    return col;
}

// Now and then a meteor scratches across the sky.
fn shooting_star(q: vec2f, every: f32, salt: f32) -> vec3f {
    if (u.shooting_stars <= 0.0) {
        return vec3f(0.0);
    }
    let gap = every / u.shooting_stars;
    let slot = floor(u.time / gap);
    let n = slot + salt + u.world;
    let since = u.time - slot * gap - hash(n * 1.7) * (gap - 2.0);
    // Most are small and quick; now and then there is a big slow one.
    let size = 0.15 + 0.85 * pow(hash(n * 13.7), 3.0);
    let life = (0.7 + 0.7 * hash(n * 3.1)) * (0.35 + 0.65 * size);
    if (since < 0.0 || since > life) {
        return vec3f(0.0);
    }
    let aspect = u.res.x / u.res.y;
    let start = vec2f((hash(n * 5.3) - 0.5) * aspect * 0.85, (hash(n * 7.9) - 0.3) * 0.75);
    // Some fall towards the sea; others streak across the sky, either way, a little slanted.
    let falling = 3.6 + 2.2 * hash(n * 11.3);
    let across = select(0.0, 3.1416, hash(n * 17.9) > 0.5) + (hash(n * 19.3) - 0.65) * 0.7;
    let heading = select(across, falling, hash(n * 23.1) < 0.5);
    let dir = vec2f(cos(heading), sin(heading));
    let head = start + dir * since * 0.62 * (0.5 + 0.5 * size);
    let d = q - head;
    let trail = 0.22 * size * min(since * 3.0, 1.0);
    let back = clamp(-dot(d, dir), 0.0, trail);
    let thin = 0.0030 * (0.5 + 0.5 * size) * (1.0 - 0.8 * back / max(trail, 0.001));
    let streak = smoothstep(thin, 0.0, length(d + dir * back)) * (1.0 - back / max(trail, 0.001));
    let glow = exp(-length(d) * 130.0) * 0.7 * (0.3 + 0.7 * size);
    let fade = sin(since / life * 3.14159);
    return vec3f(0.85, 0.92, 1.0) * (streak + glow) * fade * (0.45 + 0.55 * size);
}

// A visitor: slides in, hangs about wobbling, then is gone.
fn saucer(q: vec2f, col: vec3f) -> vec3f {
    let every = u.visitor;
    if (every <= 0.0) {
        return col;
    }
    let visit = floor(u.time / every);
    let t = u.time - visit * every - 40.0;
    if (t < 0.0 || t > 17.0) {
        return col;
    }
    let n = visit + u.world;
    // The other half of the visits are sea serpents.
    if (hash(n * 9.7) < 0.5) {
        return col;
    }
    let aspect = u.res.x / u.res.y;
    let side = select(-1.0, 1.0, hash(n * 2.3) > 0.5);
    let hover = vec2f(side * (0.36 + 0.3 * hash(n * 4.1)), -0.12 + 0.3 * hash(n * 6.7));
    let enter = vec2f(side * (aspect * 0.5 + 0.1), hover.y + 0.25);
    let leave = vec2f(-side * aspect * 0.9, 0.85);
    var at = mix(enter, hover, 1.0 - pow(1.0 - clamp(t / 5.0, 0.0, 1.0), 3.0));
    at += vec2f(sin(t * 2.1) * 0.012, sin(t * 3.3) * 0.007);
    let dart = clamp((t - 15.2) / 1.1, 0.0, 1.0);
    at = mix(at, leave, dart * dart * dart);

    var d = turned(q - at, 0.12 * sin(t * 2.6));
    d.x /= 1.0 + dart * 2.5;
    let size = 0.050;
    var v = d / size;
    let px = 1.0 / (u.res.y * size);
    var out_col = col + vec3f(0.10, 0.55, 0.42) * exp(-length(v * vec2f(0.8, 1.8)) * 2.2) * 0.35;
    let dome = max(length((v - vec2f(0.0, 0.12)) / vec2f(0.42, 0.40)) - 1.0, -v.y + 0.10);
    out_col = mix(out_col, vec3f(0.16, 0.42, 0.46) + 0.3 * smoothstep(0.25, 0.0, length(v - vec2f(-0.13, 0.36))), smoothstep(px * 3.0, -px * 3.0, dome));
    let hull = (length(v / vec2f(1.0, 0.27)) - 1.0) * 0.27;
    let metal = mix(vec3f(0.07, 0.08, 0.11), vec3f(0.34, 0.38, 0.45), smoothstep(-0.2, 0.25, v.y));
    out_col = mix(out_col, metal, smoothstep(px, -px, hull));
    // Lights chasing round the rim.
    for (var i = 0; i < 5; i++) {
        let k = f32(i) - 2.0;
        let lamp = vec2f(k * 0.36, -0.07 + 0.012 * k * k);
        let on = 0.35 + 0.65 * pow(0.5 + 0.5 * sin(t * 6.0 - k * 1.3), 3.0);
        let tint = select(vec3f(1.0, 0.75, 0.25), vec3f(0.35, 1.0, 0.7), i % 2 == 0);
        let dl = length(v - lamp);
        out_col += tint * on * (smoothstep(0.085, 0.04, dl) + 0.25 * exp(-dl * 9.0));
    }
    return out_col;
}

// The shape of a sea serpent as it swims to the right, drawn from the waterline up: a few humps,
// then a neck that rises to a head. 1 inside it, 0 outside.
fn serpent(d: vec2f, t: f32, px: f32) -> f32 {
    var m = 0.0;
    for (var k = 0; k < 3; k++) {
        let fk = f32(k);
        let centre = -0.085 - 0.075 * fk;
        let wide = 0.036 - 0.003 * fk;
        let high = (0.026 - 0.004 * fk) * (0.75 + 0.25 * sin(t * 1.3 - fk * 1.7));
        let r = (d.x - centre) / wide;
        let profile = high * sqrt(max(1.0 - r * r, 0.0));
        m = max(m, smoothstep(px, -px, d.y - profile));
    }
    // The neck, tapering, with a slow bend.
    let a = vec2f(-0.040, 0.0);
    let b = vec2f(0.004, 0.056);
    let ab = b - a;
    let h = clamp(dot(d - a, ab) / dot(ab, ab), 0.0, 1.0);
    let bend = 0.004 * sin(h * 3.1416 + t * 0.8);
    let neck = length(d - a - ab * h - vec2f(bend, 0.0)) - mix(0.0085, 0.0055, h);
    // The head, with its snout forward.
    let head = (length((d - vec2f(0.016, 0.060)) / vec2f(0.017, 0.0075)) - 1.0) * 0.0075;
    return max(m, smoothstep(px, -px, min(neck, head)));
}

// Now and then a sea serpent surfaces far off, swims slowly across and dives again.
fn creature(w: vec2f, col: vec3f) -> vec3f {
    let every = u.visitor;
    if (every <= 0.0) {
        return col;
    }
    let visit = floor(u.time / every);
    let t = u.time - visit * every - 40.0;
    let n = visit + u.world;
    // Half the visits are saucers instead.
    if (t < 0.0 || t > 30.0 || hash(n * 9.7) >= 0.5) {
        return col;
    }
    let aspect = u.res.x / u.res.y;
    let px = 1.0 / u.res.y;
    let side = select(-1.0, 1.0, hash(n * 2.3) > 0.5);
    let middle = (hash(n * 4.1) - 0.5) * aspect * 0.8;
    let x = middle + side * aspect * (-0.2 + 0.4 * t / 30.0);
    let water = HORIZON - 0.010;
    // It rises from beneath the surface, and sinks again at the end.
    let up = smoothstep(0.0, 4.5, t) * smoothstep(30.0, 25.0, t);
    let sink = (1.0 - up) * 0.10;
    // Drawn 1.35 times too big and shrunk, so that it stays far off.
    let d = vec2f((w.x - x) * side, w.y - water) * 1.35;

    var out_col = col;
    // A wake of pale water about the humps.
    let reach = smoothstep(-0.33, -0.29, d.x) * smoothstep(0.045, 0.02, d.x);
    let band = exp(-pow(d.y / 0.0035, 2.0)) * reach * up;
    let lap = 0.45 + 0.55 * noise2(vec2f(d.x * 80.0 - t * 2.0, 3.0));
    out_col += vec3f(0.09, 0.11, 0.14) * band * lap;

    // Its broken reflection, below the waterline.
    let wobble = 0.004 * sin(d.y * 420.0 + t * 3.0);
    let mirrored = serpent(vec2f(d.x + wobble, -d.y + sink), t, px) * exp(d.y * 40.0) * 0.45;
    out_col = mix(out_col, vec3f(0.003, 0.006, 0.010), mirrored * step(d.y, 0.0));

    // The creature itself, black against the haze, a little paler for the distance.
    let body = serpent(vec2f(d.x, d.y + sink), t, px) * smoothstep(-px, px, d.y);
    out_col = mix(out_col, mix(vec3f(0.003, 0.006, 0.010), HAZE, 0.12), body);
    // A cold glint of an eye.
    let eye = length(vec2f(d.x - 0.024, d.y + sink - 0.0625)) - 0.0013;
    out_col += vec3f(0.35, 0.75, 0.55) * smoothstep(px, -px, eye) * body * up;
    return out_col;
}

// It climbs out of the sea and across the sky every quarter of an hour.
// What hangs low in the sky tonight is chosen once, when the saver starts: nothing at all,
// a moon, a banded giant (sometimes with rings), or a small rocky planet.
fn body_roll(salt: f32) -> f32 {
    return hash(u.world * 3.7 + salt);
}

// 0 for nothing, 1 for a moon, 2 for a giant, 3 for a rocky planet.
fn body_kind() -> i32 {
    let h = body_roll(1.0);
    return select(select(select(3, 2, h < 0.80), 1, h < 0.55), 0, h < 0.18);
}

fn body_size() -> f32 {
    let h = body_roll(2.0);
    let kind = body_kind();
    if (kind == 1) {
        return 0.030 + 0.030 * h;
    }
    if (kind == 2) {
        return 0.028 + 0.034 * h;
    }
    return 0.014 + 0.020 * h;
}

// The angle between the sun and the viewer, seen from the body: 0 is full.
fn body_phase() -> f32 {
    // Small worlds are seen fuller, as they would be from nearer the sun.
    return select(0.35 + 1.9 * body_roll(4.0), 0.25 + 1.0 * body_roll(4.0), body_kind() == 3);
}

// How much light it throws on the water.
fn body_lum() -> f32 {
    let kind = body_kind();
    let lit = 0.5 + 0.5 * cos(body_phase());
    if (kind == 1) {
        return lit * body_size() / 0.045;
    }
    if (kind == 2) {
        return 0.25;
    }
    return select(0.0, 0.1, kind == 3);
}

fn moon_at() -> vec2f {
    let a = fract(u.time / 900.0 + 0.14);
    return vec2f(-0.95 + 1.9 * a, HORIZON + 0.02 + 0.70 * a);
}

fn moon(w: vec2f, col: vec3f) -> vec3f {
    let kind = body_kind();
    if (kind == 0) {
        return col;
    }
    let a = fract(u.time / 900.0 + 0.14);
    let size = body_size();
    let d = w - moon_at();
    let r = length(d);
    let shown = smoothstep(0.0, 0.04, a) * smoothstep(1.0, 0.96, a);
    let px = u.scale / u.res.y;
    let p = d / size;
    let disc = smoothstep(px, -px, r - size);

    // A sphere lit from one side, with a soft edge between day and night.
    let z = sqrt(max(1.0 - dot(p, p), 0.0));
    let n = vec3f(p, z);
    let theta = body_phase();
    let heading = body_roll(5.0) * 6.2832;
    let sun = vec3f(sin(theta) * cos(heading), sin(theta) * sin(heading), cos(theta));
    let lit = smoothstep(-0.08, 0.22, dot(n, sun));
    let seed = body_roll(6.0) * 50.0;

    var lit_col = col;
    var ring_front = 0.0;
    var ring_col = vec3f(0.0);
    var ring_back = 0.0;
    var face = vec3f(0.0);
    if (kind == 1) {
        // Grey seas and craters on pale dust.
        let uv = p * 1.3 + seed;
        let sea_ = smoothstep(0.45, 0.62, fbm(uv * 2.2));
        let g = uv * 5.0;
        let cell = floor(g);
        let h = hash2(cell.x, cell.y);
        let off = (vec2f(hash(h * 17.0), hash(h * 29.0)) - 0.5) * 0.3;
        let crater = step(0.68, h) * smoothstep(0.34, 0.06, length(fract(g) - 0.5 - off)) * 0.16;
        let albedo = 0.88 - 0.38 * sea_ - crater;
        face = vec3f(0.90, 0.88, 0.80) * albedo * (0.75 + 0.25 * z) * lit;
        face += vec3f(0.010, 0.014, 0.022) * (1.0 - lit);
        lit_col += vec3f(0.10, 0.12, 0.16) * (exp(-r * 13.0) * 0.55 + exp(-r * 45.0) * 0.5) * shown * (size / 0.045) * lit;
    } else if (kind == 2) {
        // Bands of cloud, tilted, in cream and ochre or in pale blue.
        let tilt = body_roll(7.0) * 3.1416;
        let pr = turned(p.xy, tilt);
        let band = 0.5 + 0.5 * sin(pr.y * 14.0 + 2.5 * noise2(vec2f(pr.x * 1.5, pr.y * 4.0) + seed));
        let c1 = mix(vec3f(0.80, 0.67, 0.46), vec3f(0.55, 0.68, 0.78), step(0.5, body_roll(8.0)));
        let c2 = c1 * vec3f(0.62, 0.55, 0.50);
        face = mix(c2, c1, band) * (0.45 + 0.65 * pow(z, 0.5)) * lit;
        face += vec3f(0.006, 0.008, 0.012) * (1.0 - lit);
        lit_col += vec3f(0.10, 0.12, 0.16) * exp(-r * 40.0) * 0.25 * shown;
        // Rings, a flat disc seen at a slant: the far half is hidden by the planet.
        if (body_roll(9.0) > 0.45) {
            let pr2 = turned(d, tilt);
            let rho = length(vec2f(pr2.x, pr2.y / 0.30)) / size;
            let ring = smoothstep(1.30, 1.36, rho) * smoothstep(2.00, 1.90, rho) * (0.55 + 0.45 * sin(rho * 38.0));
            ring_col = mix(vec3f(0.62, 0.54, 0.42), c1, 0.3) * (0.45 + 0.4 * lit);
            ring_front = select(0.0, ring, pr2.y < 0.0);
            ring_back = select(ring, 0.0, pr2.y < 0.0);
        }
    } else {
        // A small world of rust or sea, with a thin shining atmosphere.
        let tint = mix(vec3f(0.70, 0.38, 0.25), vec3f(0.35, 0.50, 0.62), step(0.5, body_roll(10.0)));
        let land = 0.55 + 0.45 * fbm(p * 3.0 + seed);
        face = tint * land * (0.55 + 0.45 * z) * lit;
        face += vec3f(0.35, 0.45, 0.70) * pow(1.0 - z, 4.0) * lit * 0.6;
        face += vec3f(0.004, 0.006, 0.010) * (1.0 - lit);
    }
    lit_col = mix(lit_col, ring_col, ring_back * shown * 0.85);
    lit_col = mix(lit_col, face, disc * shown);
    return mix(lit_col, ring_col, ring_front * shown * 0.85);
}

// The slope of the swell at `p` on the water, along and across it. Rolling swell with a chop
// on top, coming in towards the ship.
fn waves(p: vec2f, t: f32) -> vec2f {
    var slope = array<f32, 7>(0.24, 0.16, 0.10, 0.06, 0.03, 0.045, 0.03);
    var length_ = array<f32, 7>(3.2, 2.1, 1.3, 0.75, 0.42, 0.17, 0.11);
    var heading = array<f32, 7>(1.72, 1.02, 2.47, 0.40, 2.05, 1.30, 2.60);
    var s = vec2f(0.0);
    for (var i = 0; i < 7; i++) {
        let k = 6.2832 / length_[i];
        let dir = vec2f(cos(heading[i]), sin(heading[i]));
        let phase = dot(p, dir) * k + t * 0.55 * sqrt(k) + f32(i) * 1.7 + u.world;
        s += dir * slope[i] * cos(phase);
    }
    // The swell comes in bigger and smaller sets.
    return s * (0.70 + 0.6 * noise2(p * 0.30 + vec2f(0.0, t * 0.25)));
}

// Whatever is overhead: the stars, the moon, meteors and the odd visitor.
fn heavens(w: vec2f) -> vec3f {
    var col = sky(w);
    col = moon(w, col);
    // Meteors and visitors are placed for a taller sky than this, so lift them clear of the sea.
    let high = w - vec2f(0.0, 0.2);
    col += shooting_star(high, 13.0, 0.0) + shooting_star(high, 29.0, 500.0);
    return saucer(high, col);
}

// The sea at `w`, which is below the horizon. It is a mirror of the heavens, broken up by the swell.
fn sea(w: vec2f) -> vec3f {
    let depth = max(HORIZON - w.y, 0.0001);
    // How far off this part of the water is: the eye looks down at it from `EYE` above.
    let z = EYE / depth;
    let t = u.time * u.pace;
    let p = vec2f(w.x * z, z);
    // Far off, the swell is too fine to draw, so it is let go flatter.
    let far = smoothstep(4.0, 40.0, z);
    let s = waves(p, t) * mix(1.0, 0.25, far);
    let n = normalize(vec3f(-s.x, 1.0, -s.y));
    let ray = normalize(vec3f(w.x, -depth, 1.0));
    let away = reflect(ray, n);
    let ahead = max(away.z, 0.08);
    // Water reflects most where it is seen at a slant, and a wave's back can only mirror the sea.
    let cosine = clamp(dot(-ray, n), 0.0, 1.0);
    let mirror = (0.02 + 0.98 * pow(1.0 - cosine, 5.0)) * smoothstep(-0.06, 0.02, away.y);
    // A ripple smears each point of light into a short vertical streak, so the heavens are taken
    // at three heights and blended.
    var seen = vec2f(away.x / ahead, max(away.y, 0.0) / ahead + HORIZON);
    var mirrored = vec3f(0.0);
    for (var i = -1; i <= 1; i++) {
        mirrored += heavens(seen + vec2f(0.0, f32(i) * 0.016 * (1.0 + 2.0 * length(s))));
    }
    mirrored /= 3.0;
    let facing = max(dot(n, normalize(vec3f(0.3, 0.8, -0.5))), 0.0);
    var col = vec3f(0.012, 0.027, 0.047) * (0.25 + 1.3 * facing);
    col += mirrored * mirror * 2.6;
    // The moon's path across the water: wide near the ship, narrow far off, broken into glints.
    let m = moon_at();
    let width = 0.05 + 0.9 * depth;
    let path = exp(-pow((seen.x - m.x) / width, 2.0)) * smoothstep(0.0, 0.3, m.y - HORIZON + 0.1);
    let glint = pow(clamp(0.45 + 2.6 * s.y + 1.2 * s.x, 0.0, 1.0), 3.0);
    col += vec3f(0.55, 0.60, 0.70) * path * glint * mirror * 2.2 * body_lum();
    // White water on the steepest crests, in streaks along the wind.
    let foam = smoothstep(0.30, 0.46, length(s)) * smoothstep(0.45, 0.75, noise2(p * vec2f(4.0, 11.0) + vec2f(0.0, t * 0.5)));
    col += vec3f(0.11, 0.13, 0.16) * foam * (1.0 - far);
    return mix(col, HAZE, 1.0 - exp(-z * 0.10));
}

// Where the top of the gunwale is at `x`: it rises towards the ends of the ship.
fn rail_top(x: f32) -> f32 {
    let side = x / (0.5 * u.res.x / u.res.y);
    return RAIL + 0.02 * side * side;
}

// Where the lamp stands on the gunwale.
fn lamp_at() -> vec2f {
    let x = -0.27 * u.res.x / u.res.y;
    return vec2f(x, rail_top(x) + 0.040);
}

fn flicker() -> f32 {
    let t = u.time * u.pace;
    return 0.88 + 0.18 * noise(t * 7.0) + 0.05 * sin(t * 23.0);
}

// The timber in front of the ship's side: the cap rail along the top and the planked, framed
// wall below it, lit by the lamp.
fn gunwale(q: vec2f, col: vec3f) -> vec3f {
    let px = 1.0 / u.res.y;
    let h = q.y - rail_top(q.x);
    let cap_h = 0.048;
    let grain = noise2(vec2f(q.x * 4.0, q.y * 150.0));
    let knots = noise2(q * 9.0 + 3.0);

    // The wall: planks, with a frame post every so often.
    var wood = vec3f(0.040, 0.029, 0.021) * (0.5 + 1.0 * grain);
    let seam = abs(fract(q.y / 0.058 + 0.5) - 0.5) * 0.058;
    wood *= 0.35 + 0.65 * smoothstep(0.0015, 0.005, seam);
    let post_x = abs(fract(q.x / 0.62 + 0.5) - 0.5) * 0.62;
    wood = mix(wood, vec3f(0.060, 0.044, 0.032) * (0.5 + 1.0 * grain), 0.8 * smoothstep(0.030, 0.026, post_x));
    // The cap shades what is under it.
    wood *= 1.0 - 0.7 * exp((h + cap_h) * 25.0);

    // The cap: its top faces the sky, and catches the moon along its outer edge.
    var cap = vec3f(0.085, 0.068, 0.052) * (0.4 + 1.2 * grain);
    cap += vec3f(0.05, 0.06, 0.08) * smoothstep(-0.02, 0.0, h) * (0.5 + 0.5 * knots);
    let on_cap = smoothstep(-cap_h - px, -cap_h + px, h);
    var lit = mix(wood, cap, on_cap);

    // The lamp's light, strongest on what is near it.
    let to = (q - lamp_at()) * vec2f(1.0, 1.5);
    let warm = vec3f(1.0, 0.55, 0.18) * flicker();
    lit += warm * exp(-length(to) * 7.0) * (0.15 + 0.35 * on_cap) * (0.4 + grain);
    return mix(col, lit, smoothstep(px, -px, h));
}

// The handrail above the gunwale: posts, a top rail and a rope that sags between the posts.
fn railing(q: vec2f, col: vec3f) -> vec3f {
    let px = 1.0 / u.res.y;
    let top = rail_top(q.x);
    let grain = noise2(vec2f(q.x * 5.0, q.y * 170.0));
    let warm = vec3f(1.0, 0.55, 0.18) * flicker();
    let near = exp(-length((q - lamp_at()) * vec2f(1.0, 1.4)) * 6.0);
    var out_col = col;

    // Posts stand every so often on the cap, clear of the lamp.
    let span = (q.x + 0.31) / 0.62;
    let post_d = abs(fract(span + 0.5) - 0.5) * 0.62;
    let height = 0.15;
    let post_in = smoothstep(top - 0.02 - px, top - 0.02 + px, q.y) * smoothstep(top + height + 0.009 + px, top + height + 0.009 - px, q.y);
    // A turned post: fatter at the foot, with a swell halfway up.
    let belly = 0.0075 + 0.003 * exp(-pow((q.y - top - 0.02) / 0.03, 2.0)) + 0.0025 * exp(-pow((q.y - top - 0.085) / 0.018, 2.0));
    let post = smoothstep(px, -px, post_d - belly) * post_in;
    let across = clamp((abs(fract(span + 0.5) - 0.5) * 0.62 * sign(fract(span + 0.5) - 0.5)) / belly, -1.0, 1.0);
    let post_col = vec3f(0.050, 0.037, 0.027) * (0.6 + 0.8 * grain) * (0.55 + 0.45 * (1.0 - across)) + vec3f(0.030, 0.036, 0.050) * smoothstep(0.1, -0.9, across);
    out_col = mix(out_col, post_col + warm * near * 0.3, post);

    // The rope between posts, in a gentle curve.
    let f = fract(span);
    let sag = 0.022 * 4.0 * f * (1.0 - f);
    let rope_y = top + 0.095 - sag;
    let rope = smoothstep(px * 1.2, -px * 1.2, abs(q.y - rope_y) - 0.0028);
    let rope_twist = 0.7 + 0.3 * sin(q.x * 420.0 + q.y * 60.0);
    out_col = mix(out_col, vec3f(0.085, 0.066, 0.046) * rope_twist + warm * near * 0.2, rope);

    // The top rail: a round timber, lit along its upper edge by the sky.
    let rail_y = top + height;
    let c = (q.y - rail_y) / 0.0095;
    let rail = smoothstep(px, -px, abs(q.y - rail_y) - 0.0095);
    let rail_col = vec3f(0.050, 0.038, 0.028) * (0.6 + 0.8 * grain) + vec3f(0.05, 0.06, 0.085) * smoothstep(0.1, 0.9, c) + vec3f(0.02, 0.016, 0.012) * smoothstep(-0.1, -0.9, c);
    out_col = mix(out_col, rail_col + warm * near * 0.35, rail);
    return out_col;
}

// An oil lamp standing on the gunwale, warming the air and the timber near it: a brass base on
// feet, a caged glass with a flame in it, a vented dome and a bail to carry it by.
fn lantern(q: vec2f, col: vec3f) -> vec3f {
    let px = 1.0 / u.res.y;
    let l = q - lamp_at();
    let flk = flicker();
    let t = u.time * u.pace;
    let brass = vec3f(0.16, 0.100, 0.038);
    let shade = 0.65 + 0.55 * smoothstep(0.02, -0.02, l.x);

    // Light in the air about it, in a wide haze and a tight bloom.
    var out_col = col + vec3f(1.0, 0.55, 0.18) * flk * (0.10 * exp(-length(l) * 11.0) + 0.22 * exp(-length(l) * 40.0));

    // The glass: warm at its heart, darkening to the edges, with soot at the top.
    let half = 0.016 + 0.002 * (l.y / 0.026);
    let glass = max(abs(l.x) - half, abs(l.y) - 0.026);
    let core = exp(-length(l * vec2f(1.5, 0.9)) * 48.0);
    var inside = mix(vec3f(0.42, 0.17, 0.04), vec3f(1.0, 0.68, 0.24), exp(-length(l * vec2f(1.3, 0.7)) * 55.0));
    inside *= flk;
    inside *= 1.0 - 0.45 * smoothstep(0.010, 0.026, l.y);
    // The flame itself: a teardrop that leans and licks.
    let lean = 0.0022 * sin(t * 9.0) + 0.0012 * sin(t * 23.0);
    let fy = clamp((l.y + 0.012) / 0.030, 0.0, 1.0);
    let wick = abs(l.x - lean * fy * fy) - 0.0050 * sqrt(max(1.0 - fy, 0.0)) * (0.35 + 1.4 * fy * (1.0 - fy) * 3.0);
    let flame = smoothstep(px, -px, wick) * step(-0.012, l.y) * step(l.y, 0.018);
    inside = mix(inside, vec3f(1.0, 0.86, 0.50), flame * 0.9);
    inside = mix(inside, vec3f(1.0, 0.98, 0.85), flame * core * 0.8);
    out_col = mix(out_col, inside, smoothstep(px, -px, glass));

    // The cage: two bars to the sides, a waist band, and a ring at the top and foot.
    var cage = min(abs(abs(l.x) - half) - 0.0012, abs(l.y) - 0.0011);
    cage = max(cage, max(abs(l.y) - 0.026, abs(l.x) - half - 0.0012));
    out_col = mix(out_col, brass * shade * 0.5, smoothstep(px, -px, cage));

    // The base: a plinth on three feet.
    var base = max(abs(l.x) - 0.021, abs(l.y + 0.0295) - 0.0035);
    base = min(base, max(abs(l.x) - 0.026, abs(l.y + 0.0375) - 0.0045));
    for (var i = -1; i <= 1; i++) {
        base = min(base, max(abs(l.x - f32(i) * 0.016) - 0.0035, abs(l.y + 0.043) - 0.0025));
    }
    out_col = mix(out_col, brass * shade, smoothstep(px, -px, base));

    // The dome: a rounded cap with a vent collar, a knob, and a bail folded over it.
    let dome_d = length(vec2f(l.x / 0.0225, (l.y - 0.0275) / 0.0160)) - 1.0;
    let dome = smoothstep(px / 0.02, -px / 0.02, dome_d) * step(0.0265, l.y);
    out_col = mix(out_col, brass * (0.6 + 0.7 * smoothstep(0.020, -0.012, l.x)) * (0.7 + 0.5 * smoothstep(0.030, 0.042, l.y)), dome);
    let collar = max(abs(l.x) - 0.0235, abs(l.y - 0.0262) - 0.0017);
    out_col = mix(out_col, brass * shade * 0.8, smoothstep(px, -px, collar));
    let vents = step(0.55, fract(l.x * 130.0)) * smoothstep(px, -px, max(abs(l.x) - 0.014, abs(l.y - 0.0325) - 0.0020));
    out_col = mix(out_col, vec3f(0.01, 0.006, 0.003), vents * dome * 0.7);
    out_col = mix(out_col, brass * shade, smoothstep(px, -px, length(l - vec2f(0.0, 0.0445)) - 0.0035));
    // The bail: a ring that stands up from the dome's shoulders.
    let ring = abs(length(vec2f(l.x, (l.y - 0.0275) * 0.72)) - 0.0212) - 0.0021;
    out_col = mix(out_col, brass * shade * 0.7, smoothstep(px, -px, ring) * step(0.0285, l.y));
    return out_col;
}

fn scene(p: vec2f) -> vec3f {
    let aspect = u.res.x / u.res.y;
    let q = p - vec2f(aspect * 0.5, 0.5);
    let t = u.time * u.pace;

    // The ship rolls and heaves, and the horizon and the sky with it, against the gunwale.
    let roll = 0.028 * sin(t * 0.55) + 0.010 * sin(t * 1.31 + 2.0);
    let heave = 0.010 * sin(t * 0.83 + 1.0) + 0.005 * sin(t * 1.9);
    let w = turned(q * u.scale + u.offset, roll) + vec2f(0.0, heave);

    var col: vec3f;
    if (w.y > HORIZON) {
        col = heavens(w);
    } else {
        col = sea(w);
    }
    col = creature(w, col);
    col = gunwale(q, col);
    col = railing(q, col);
    return lantern(q, col);
}

// p: y runs 0 (bottom) to 1 (top), x runs 0 to the aspect ratio.
@fragment
fn fs(@builtin(position) pos: vec4f) -> @location(0) vec4f {
    let p = vec2f(pos.x, u.res.y - pos.y) / u.res.y;
    var col = scene(p);
    col += (fract(52.9829189 * fract(dot(pos.xy, vec2f(0.06711056, 0.00583715)))) - 0.5) / 255.0;
    return vec4f(col * u.fade, 1.0);
}
