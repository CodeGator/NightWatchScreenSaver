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

// Looking straight up from the deck of a small ship.

// Where the one mast stands along the deck (negative is aft), and its height.
const STEP_AT = -0.62;
const TRUCK = 7.0;
// The masthead points a little up-screen of centre, so the mast has room.
const RAISE = 0.13;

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

    let r = length(q);
    var col = mix(vec3f(0.010, 0.018, 0.046), vec3f(0.030, 0.052, 0.092), smoothstep(0.1, 1.35, r));

    // The Milky Way, with its dark lanes.
    let band = turned(s, 0.55);
    let spine = band.y - 0.07 * sin(band.x * 2.3 + 1.0);
    let cloud = fbm(band * vec2f(4.0, 9.0) + u.world);
    let lane = smoothstep(0.42, 0.62, fbm(band * vec2f(7.0, 17.0) + 31.0)) * exp(-pow(spine / 0.055, 2.0));
    let milk = exp(-pow(spine / 0.17, 2.0)) * (0.35 + 1.3 * cloud * cloud) * (1.0 - 0.75 * lane);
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
        col += tint * light * twinkle * (select(0.55, 0.35, layer == 2) + 0.75 * mag);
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
    let life = 0.7 + 0.7 * hash(n * 3.1);
    if (since < 0.0 || since > life) {
        return vec3f(0.0);
    }
    let aspect = u.res.x / u.res.y;
    let start = vec2f((hash(n * 5.3) - 0.5) * aspect * 0.85, (hash(n * 7.9) - 0.3) * 0.75);
    let heading = 3.6 + 2.2 * hash(n * 11.3);
    let dir = vec2f(cos(heading), sin(heading));
    let head = start + dir * since * 0.62;
    let d = q - head;
    let trail = 0.22 * min(since * 3.0, 1.0);
    let back = clamp(-dot(d, dir), 0.0, trail);
    let thin = 0.0030 * (1.0 - 0.8 * back / max(trail, 0.001));
    let streak = smoothstep(thin, 0.0, length(d + dir * back)) * (1.0 - back / max(trail, 0.001));
    let glow = exp(-length(d) * 130.0) * 0.7;
    let fade = sin(since / life * 3.14159);
    return vec3f(0.85, 0.92, 1.0) * (streak + glow) * fade;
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

fn segment(p: vec2f, a: vec2f, b: vec2f) -> vec2f {
    let ab = b - a;
    let h = clamp(dot(p - a, ab) / max(dot(ab, ab), 1e-7), 0.0, 1.0);
    return vec2f(length(p - a - ab * h), h);
}

// Coverage of a line whose half width goes from `wa` to `wb`.
fn stroke(p: vec2f, a: vec2f, b: vec2f, wa: f32, wb: f32) -> f32 {
    let d = segment(p, a, b);
    let px = 1.0 / u.res.y;
    return smoothstep(px, -px, d.x - max(mix(wa, wb, d.y), 0.55 * px));
}

// Carries a line on from `from_at`, through `via`, to well past the screen's edge.
// Nothing on deck is drawn, so a line must never end where it can be seen.
fn run_off(from_at: vec2f, via: vec2f) -> vec2f {
    return from_at + (via - from_at) * 6.0;
}

// A point on the ship, `across` and `along` the deck and `high` above the eye.
fn seen(across: f32, along: f32, high: f32) -> vec2f {
    return vec2f(across, along) / high + lean() * (1.0 - 1.0 / high);
}

// How far the mastheads have swung: the roll side to side, the pitch up and down.
fn lean() -> vec2f {
    let t = u.time * u.pace;
    return vec2f(0.085 * sin(t * 0.93) + 0.030 * sin(t * 1.71 + 2.0),
                 0.045 * sin(t * 0.67 + 1.0) + 0.014 * sin(t * 1.37));
}

struct Rig {
    spar: f32,
    rope: f32,
    canvas: f32,
    shade: f32,
}

// One mast with its yards, furled sails, top and shrouds, standing `along` the deck.
fn mast(p: vec2f, along: f32, height: f32, rig: ptr<function, Rig>) {
    let px = 1.0 / u.res.y;
    let foot = seen(0.0, along, 0.85);
    let head = seen(0.0, along, height);
    let trunk = stroke(p, foot, head, 0.052 / 0.85, 0.052 / height);
    if (trunk > (*rig).spar) {
        (*rig).spar = trunk;
        (*rig).shade = clamp((p.x - head.x) / 0.03 + 0.5, 0.0, 1.0);
    }

    var heights = array<f32, 3>(1.4, 2.15, 3.6);
    var lengths = array<f32, 3>(0.98, 0.76, 0.48);
    for (var i = 0; i < 3; i++) {
        let h = heights[i];
        let l = lengths[i];
        let a = seen(-l, along, h);
        let b = seen(l, along, h);
        let d = segment(p, a, b);
        let x = d.y * 2.0 - 1.0;
        // Spars taper to their ends.
        (*rig).spar = max((*rig).spar, smoothstep(px, -px, d.x - (0.022 - 0.012 * x * x) / h));
        // The sail is lashed beneath in a lumpy roll.
        let gasket = abs(sin(x * 17.0));
        let lump = (0.020 + 0.020 * pow(gasket, 0.5)) * (1.0 - pow(abs(x), 3.0)) / h;
        let roll_at = segment(p, a * vec2f(0.9, 1.0) - vec2f(0.0, 0.026 / h), b * vec2f(0.9, 1.0) - vec2f(0.0, 0.026 / h));
        (*rig).canvas = max((*rig).canvas, smoothstep(px, -px, roll_at.x - lump) * (0.55 + 0.45 * gasket));
        // Lifts from the yard ends to the mast above.
        let above = seen(0.0, along, h + 0.75);
        (*rig).rope = max((*rig).rope, stroke(p, a, above, 0.0028 / h, 0.0016 / h));
        (*rig).rope = max((*rig).rope, stroke(p, b, above, 0.0028 / h, 0.0016 / h));
    }

    // The fighting top.
    let top_at = seen(0.0, along, 2.8);
    let box_d = max(abs(p.x - top_at.x) - 0.15 / 2.8, abs(p.y - top_at.y) - 0.06 / 2.8);
    (*rig).spar = max((*rig).spar, smoothstep(px, -px, box_d));

    // Shrouds climb from both rails to the top, with ratlines across them.
    for (var side = -1.0; side <= 1.0; side += 2.0) {
        var low = array<vec3f, 3>();
        for (var j = 0; j < 3; j++) {
            low[j] = vec3f(side * 1.12, along * 0.62 - sign(along) * 0.11 * f32(j), 1.0);
            let end = vec3f(side * 0.06, along, 2.8);
            let aloft = seen(end.x, end.y, end.z);
            (*rig).rope = max((*rig).rope, stroke(p, aloft, run_off(aloft, seen(low[j].x, low[j].y, low[j].z)), 0.0014, 0.0100));
        }
        let end = vec3f(side * 0.06, along, 2.8);
        for (var k = -6; k < 17; k++) {
            let s = f32(k) / 18.0;
            let a = mix(low[0], end, s);
            let b = mix(low[2], end, s);
            (*rig).rope = max((*rig).rope, stroke(p, seen(a.x, a.y, a.z), seen(b.x, b.y, b.z), 0.0019 / a.z, 0.0019 / b.z) * 0.85);
        }
        // Braces run from the yard ends down to the rails.
        for (var i = 0; i < 3; i++) {
            let yard = seen(side * lengths[i], along, heights[i]);
            let rail = seen(side * 1.25, along * -0.2 + 0.13 * f32(i), 1.05);
            (*rig).rope = max((*rig).rope, stroke(p, yard, run_off(yard, rail), 0.0016, 0.0050) * 0.8);
        }
    }
}

// A thin moon that climbs across the sky, from the main screen to the one above,
// every quarter of an hour.
fn moon(w: vec2f, col: vec3f) -> vec3f {
    let a = fract(u.time / 900.0 + 0.14);
    let at = vec2f(-1.15 + 2.3 * a, -0.08 + 1.25 * a * a);
    let size = 0.042;
    let d = w - at;
    let r = length(d);
    let shown = smoothstep(0.0, 0.04, a) * smoothstep(1.0, 0.96, a);
    let px = u.scale / u.res.y;
    let disc = smoothstep(px, -px, r - size);
    // The sunlit limb: the disc less a second disc set to one side.
    let bite = length(d - vec2f(-0.46, 0.22) * size) - size * 0.96;
    let limb = disc * smoothstep(-px * 2.0, px * 2.0, bite);
    let seas = 0.82 + 0.18 * noise2(d / size * 3.5 + 7.0);
    let face = vec3f(0.035, 0.045, 0.065) * seas + vec3f(0.90, 0.88, 0.76) * seas * limb;
    var lit = col + vec3f(0.10, 0.12, 0.16) * (exp(-r * 13.0) * 0.55 + exp(-r * 45.0) * 0.5) * shown;
    lit = mix(lit, face, disc * shown);
    return lit;
}

// An oil lamp hung from the middle yard, swinging as she rolls and warming
// whatever is near it.
fn lantern(v: vec2f, sky_and_ship: vec3f, rig: Rig) -> vec3f {
    let t = u.time * u.pace;
    let swing = vec2f(0.085 * sin(t * 1.86) + 0.035 * sin(t * 0.93 + 0.6), 0.030 * sin(t * 1.34 + 2.0));
    let hook = seen(-0.40, STEP_AT, 2.15);
    let at = seen(-0.40 + swing.x, STEP_AT + swing.y, 1.62);
    let down = normalize(at - hook);
    let side = vec2f(-down.y, down.x);
    let l = vec2f(dot(v - at, side), dot(v - at, down));
    let px = 1.0 / u.res.y;
    let flicker = 0.86 + 0.20 * noise(t * 7.0) + 0.06 * sin(t * 23.0);

    var col = sky_and_ship;
    let d = length(v - at);
    let warm = vec3f(1.0, 0.55, 0.18) * flicker;
    // Light falls on timber, canvas and cordage, and hazes the air a little.
    let solid = clamp(rig.spar + rig.canvas * 0.9 + rig.rope, 0.0, 1.0);
    col += warm * solid * (0.55 * exp(-d * 9.0) + 0.10 * exp(-d * 3.0));
    col += warm * 0.16 * exp(-d * 16.0);

    col = mix(col, vec3f(0.13, 0.11, 0.09), stroke(v, hook, at - down * 0.028, 0.0016, 0.0016));
    let glass = max(abs(l.x) - 0.015, abs(l.y) - 0.020);
    let flame = exp(-dot(l * vec2f(1.6, 1.0), l * vec2f(1.6, 1.0)) * 14000.0);
    col = mix(col, vec3f(0.85, 0.46, 0.12) * flicker + vec3f(0.25, 0.30, 0.20) * flame, smoothstep(px, -px, glass));
    // Cap, base and the bars of the cage.
    var frame = max(abs(l.x) - 0.020 + max(0.0, -l.y - 0.022) * 1.4, abs(l.y + 0.026) - 0.007);
    frame = min(frame, max(abs(l.x) - 0.018, abs(l.y - 0.024) - 0.004));
    frame = min(frame, max(min(abs(abs(l.x) - 0.015), abs(l.x)) - 0.0016, abs(l.y) - 0.022));
    return mix(col, vec3f(0.050, 0.030, 0.016), smoothstep(px, -px, frame));
}

fn scene(p: vec2f) -> vec3f {
    let aspect = u.res.x / u.res.y;
    let t = u.time;
    let q = p - vec2f(aspect * 0.5, 0.5);
    let tip = lean();

    // The heavens shift only slightly as the ship moves.
    // Every screen looks into the same sky, each at its own place in it.
    let w = turned(q * u.scale + u.offset + tip * 0.10, 0.004 * sin(t * 0.41));
    var col = sky(w);
    col = moon(w, col);
    col += shooting_star(w, 13.0, 0.0) + shooting_star(w, 29.0, 500.0);
    // And some higher up, for a monitor mounted above.
    let higher = w - vec2f(0.0, 1.0);
    col += shooting_star(higher, 17.0, 900.0) + shooting_star(higher, 31.0, 1300.0);
    // Other monitors are open sky: the ship and its visitor stay on the main one.
    if (u.main_screen < 0.5) {
        return col;
    }
    col = saucer(w, col);

    // The ship rolls, pitches and yaws, and drifts so no rope rests on the same pixels.
    let drift = vec2f(0.028 * sin(t / 97.0), 0.014 * sin(t / 67.0));
    let v = turned(q - vec2f(0.0, RAISE) + drift + tip * 0.22, 0.030 * sin(t * 0.47) + 0.010 * sin(t * 1.13));
    var rig = Rig(0.0, 0.0, 0.0, 0.0);
    mast(v, STEP_AT, TRUCK, &rig);
    // Stays run forward from the mast to the bow, with a jib furled on the longest.
    let bow = vec3f(0.0, 1.15, 1.0);
    let hounds = vec3f(0.0, STEP_AT, 4.2);
    let fore_top = seen(0.0, STEP_AT, TRUCK);
    let bow_at = seen(bow.x, bow.y, bow.z);
    rig.rope = max(rig.rope, stroke(v, fore_top, run_off(fore_top, bow_at), 0.0016, 0.0080));
    let hounds_at = seen(hounds.x, hounds.y, hounds.z);
    let inner = seen(0.0, 0.62, 1.0);
    rig.rope = max(rig.rope, stroke(v, hounds_at, run_off(hounds_at, inner), 0.0014, 0.0070));
    let jib_low = mix(bow, hounds, 0.12);
    let jib_high = mix(bow, hounds, 0.62);
    let jib = segment(v, seen(jib_low.x, jib_low.y, jib_low.z), seen(jib_high.x, jib_high.y, jib_high.z));
    let ties = 0.6 + 0.4 * abs(sin(jib.y * 26.0));
    let px = 1.0 / u.res.y;
    rig.canvas = max(rig.canvas, smoothstep(px, -px, jib.x - mix(0.017, 0.006, jib.y) * ties) * ties);
    // Backstays to the quarters.
    for (var side = -1.0; side <= 1.0; side += 2.0) {
        rig.rope = max(rig.rope, stroke(v, fore_top, run_off(fore_top, seen(side * 0.75, -0.55, 1.0)), 0.0012, 0.0080));
    }

    // A long pennant stirring at the main truck.
    let truck = seen(0.0, STEP_AT, TRUCK);
    let d = v - truck;
    let run = d.x * 0.83 + d.y * 0.55;
    let off = -d.x * 0.55 + d.y * 0.83 - 0.011 * sin(run * 55.0 - t * 3.2) * smoothstep(0.0, 0.12, run);
    let flag = step(0.0, run) * step(run, 0.17) * smoothstep(1.0 / u.res.y, -1.0 / u.res.y, abs(off) - 0.008 * (1.0 - run / 0.17));

    col = mix(col, vec3f(0.125, 0.112, 0.100), rig.rope);
    col = mix(col, vec3f(0.135, 0.140, 0.165) * (0.55 + 0.6 * noise2(v * 90.0)), min(rig.canvas, 1.0));
    col = mix(col, mix(vec3f(0.018, 0.012, 0.012), vec3f(0.090, 0.062, 0.046), rig.shade * rig.shade), rig.spar);
    col = mix(col, vec3f(0.19, 0.045, 0.050), flag);
    return lantern(v, col, rig);
}

// p: y runs 0 (bottom) to 1 (top), x runs 0 to the aspect ratio.
@fragment
fn fs(@builtin(position) pos: vec4f) -> @location(0) vec4f {
    let p = vec2f(pos.x, u.res.y - pos.y) / u.res.y;
    var col = scene(p);
    col += (fract(52.9829189 * fract(dot(pos.xy, vec2f(0.06711056, 0.00583715)))) - 0.5) / 255.0;
    return vec4f(col * u.fade, 1.0);
}
