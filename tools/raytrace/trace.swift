// OURS, a test (docs/ascension/ray_tracing.md): light one frame of the High quality
// look by ray tracing, with Metal's own (tools/raytrace/RayDump.gd writes the frame).
//   swiftc -O tools/raytrace/trace.swift -o trace
//   trace <frame dir> <out.png> [rays a pixel]     also writes <out>_raster.png,
// the same frame as the game drew it.
//
// The game's picture supplies every surface's colour; the rays supply only light:
//   sun     one ray a sample into the sun's disc, instead of shadow maps
//   sky     one ray a sample into the hemisphere: the sky's light where it gets out,
//           the lit colour of what it meets where it does not (one bounce)
//   sea     one ray a sample along the mirror direction: huts and hills in the water
import CoreGraphics
import Foundation
import ImageIO
import Metal
import simd

let args = CommandLine.arguments
guard args.count >= 3 else { print("usage: trace <dir> <out.png> [rays]"); exit(2) }
let dir = args[1], outPath = args[2]
let rays = args.count > 3 ? Int(args[3])! : 128

struct Frame: Decodable {
	let size: [Int], view: [Float], proj: [Float], eye: [Float], sun: [Float]
	let sun_colour: [Float], curve: [Float], up: [Float], sky: [Float]
}
let frame = try JSONDecoder().decode(Frame.self, from: Data(contentsOf: URL(fileURLWithPath: dir + "/frame.json")))
let w = frame.size[0], h = frame.size[1]

// --- the scene, dropped along the world's curve as the shaders drop it ---
let k = frame.curve[0], focus = SIMD2(frame.curve[1], frame.curve[2])
let rightW = SIMD2(frame.curve[3], frame.curve[4]), fwdW = SIMD2(frame.curve[5], frame.curve[6])
let sinp = frame.curve[7], cosp = frame.curve[8]
let up = SIMD3(frame.up[0], frame.up[1], frame.up[2])
func drop(_ p: SIMD3<Float>) -> Float {
	let d = SIMD2(p.x, p.z) - focus
	let xv = (d * rightW).sum(), zv = cosp * (d * fwdW).sum() - sinp * p.y
	return k * (xv * xv + zv * zv)
}
var tris: [Float] = []          // 9 a triangle
var kinds: [UInt32] = []        // 0 land, 1 model, 2 person, 3 sea
let geo = try Data(contentsOf: URL(fileURLWithPath: dir + "/geo.bin"), options: .mappedIfSafe)
geo.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
	var at = 0
	while at < raw.count {
		let cls = raw.loadUnaligned(fromByteOffset: at, as: Int32.self)
		let nv = Int(raw.loadUnaligned(fromByteOffset: at + 4, as: Int32.self))
		let ni = Int(raw.loadUnaligned(fromByteOffset: at + 8, as: Int32.self))
		func vec(_ o: Int) -> SIMD3<Float> {
			SIMD3(raw.loadUnaligned(fromByteOffset: o, as: Float.self),
				raw.loadUnaligned(fromByteOffset: o + 4, as: Float.self),
				raw.loadUnaligned(fromByteOffset: o + 8, as: Float.self))
		}
		let anchor = vec(at + 12)
		let base: Float = cls == 0 ? 0 : drop(anchor)
		let v0 = at + 24, i0 = v0 + nv * 12
		var pts: [SIMD3<Float>] = [], sea: [Bool] = []
		pts.reserveCapacity(nv)
		for i in 0..<nv {
			let p = vec(v0 + i * 12)
			sea.append(p.y <= 0.0001)
			pts.append(p - (drop(p) - base) * up)
		}
		for t in 0..<(ni / 3) {
			var wet = cls == 0
			for c in 0..<3 {
				let i = Int(raw.loadUnaligned(fromByteOffset: i0 + (t * 3 + c) * 4, as: Int32.self))
				wet = wet && sea[i]
				tris.append(pts[i].x); tris.append(pts[i].y); tris.append(pts[i].z)
			}
			kinds.append(wet ? 3 : UInt32(cls))
		}
		at = i0 + ni * 4
	}
}

let source = """
#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace raytracing;

struct Cfg {
	float4x4 view, proj, inv;       // inv = clip to world
	float4 eye, sun, sun_col, sky;
	uint w, h, seed, mode;
};
struct Px { float4 col, nrm; };     // linear colour + depth, view normal + roughness

// render/hq_light.gdshaderinc's sky light.
static void sky_light(float tint, float3 s, thread float3 &sky, thread float3 &bounce) {
	const float3 A = float3(0.33, 0.40, 0.53), B = float3(0.30, 0.25, 0.17), L = float3(0.2126, 0.7152, 0.0722);
	sky = mix(A, s * dot(A, L), 0.65 * tint);
	bounce = mix(B, s * dot(B, L), 0.35 * tint);
}
static float3 ambient(float3 n, float tint, float3 s) {
	float3 a, b;
	sky_light(tint, s, a, b);
	return mix(b, a, smoothstep(-0.7, 0.9, n.y));
}
static uint pcg(thread uint &s) {
	s = s * 747796405u + 2891336453u;
	uint r = ((s >> ((s >> 28u) + 4u)) ^ s) * 277803737u;
	return (r >> 22u) ^ r;
}
static float rnd(thread uint &s) { return float(pcg(s) >> 8) / 16777216.0; }
static float3x3 frame_of(float3 n) {
	float3 a = abs(n.y) < 0.9 ? float3(0, 1, 0) : float3(1, 0, 0);
	float3 t = normalize(cross(a, n));
	return float3x3(t, cross(n, t), n);
}
static float3 world_at(constant Cfg &c, float2 px, float depth) {
	float2 uv = px / float2(c.w, c.h);
	float4 p = c.inv * float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 1.0 - 2.0 * depth, 1.0);
	return p.xyz / p.w;
}
typedef intersector<triangle_data> Trace;
static bool open_to(Trace t, primitive_acceleration_structure as, float3 o, float3 d) {
	ray r(o, d, 0.0, 200.0);
	t.accept_any_intersection(true);
	return t.intersect(r, as).type == intersection_type::none;
}
static float3 tri_normal(device const packed_float3 *v, uint id, float3 d) {
	float3 a = v[id * 3], n = normalize(cross(float3(v[id * 3 + 1]) - a, float3(v[id * 3 + 2]) - a));
	return dot(n, d) > 0.0 ? -n : n;
}

// What stands at a hit: its colour from the game's own picture when that point is
// on screen, else the mean of its kind.
static float3 colour_at(constant Cfg &c, device const Px *sky, device const float4 *mean, float3 p, uint kind) {
	float4 q = c.proj * (c.view * float4(p, 1.0));
	float2 uv = q.xy / q.w;
	if (q.w > 0.0 && all(abs(uv) < 0.999)) {
		uint2 at = uint2((uv.x * 0.5 + 0.5) * c.w, (0.5 - uv.y * 0.5) * c.h);
		Px s = sky[at.y * c.w + at.x];
		if (s.col.w > 0.0 && length(world_at(c, float2(at) + 0.5, s.col.w) - p) < 0.25) {
			float3 n = normalize((float4(s.nrm.xyz * 2.0 - 1.0, 0.0) * c.view).xyz);
			return min(s.col.rgb / ambient(n, kind == 0 || kind == 3 ? 0.3 : 1.0, c.sky.rgb), 1.0);
		}
	}
	return mean[kind].rgb;
}
static float3 lit(constant Cfg &c, Trace t, primitive_acceleration_structure as, device const Px *sky,
		device const float4 *mean, float3 p, float3 n, uint kind) {
	float ndl = max(dot(n, c.sun.xyz), 0.0);
	float3 e = ambient(n, 0.3, c.sky.rgb) * 0.8;
	if (ndl > 0.0 && open_to(t, as, p + n * 0.01, c.sun.xyz)) e += c.sun_col.rgb * ndl;
	return colour_at(c, sky, mean, p, kind) * e;
}

kernel void trace(uint2 id [[thread_position_in_grid]], constant Cfg &c [[buffer(0)]],
		device const Px *sky [[buffer(1)]], device const packed_float3 *v [[buffer(2)]],
		device const uint *kinds [[buffer(3)]], device const float4 *mean [[buffer(4)]],
		device float4 *sum [[buffer(5)]], primitive_acceleration_structure as [[buffer(6)]]) {
	uint i = id.y * c.w + id.x;
	Px px = sky[i];
	if (px.col.w <= 0.0) return;                       // the sky itself
	uint s = (i * 1973u + c.seed * 9277u) | 1u;
	pcg(s);
	float3 p = world_at(c, float2(id) + 0.5, px.col.w);
	float3 n = normalize((float4(px.nrm.xyz * 2.0 - 1.0, 0.0) * c.view).xyz);
	Trace t;
	t.assume_geometry_type(geometry_type::triangle);
	t.force_opacity(forced_opacity::opaque);
	// Which triangle this pixel is: its face, to start rays clear of it.
	float3 look = normalize(p - c.eye.xyz);
	float far = length(p - c.eye.xyz);
	auto first = t.intersect(ray(c.eye.xyz, look, 0.05, far + 0.4), as);
	bool mine = first.type != intersection_type::none && abs(first.distance - far) < 0.3;
	uint kind = mine ? kinds[first.primitive_id] : 4;
	float3 face = mine ? tri_normal(v, first.primitive_id, look) : n;
	if (mine) p = c.eye.xyz + look * first.distance;
	p += face * (0.004 + far * 0.0003);
	device float4 *o = sum + i * 3;
	o[2].w = float(kind);
	if (c.mode != 2) {
		float r = 0.014 * sqrt(rnd(s)), a = 6.2832 * rnd(s);
		float3 d = normalize(frame_of(c.sun.xyz) * float3(r * cos(a), r * sin(a), 1.0));
		o[0].w += open_to(t, as, p, d) ? 1.0 : 0.0;
	}
	if (c.mode == 1) return;
	if (kind == 3) {
		float3 m = normalize(mix(n, float3(0, 1, 0), 0.5) + 0.03 * (float3(rnd(s), rnd(s), rnd(s)) - 0.5));
		float3 d = reflect(look, m);
		d.y = abs(d.y);
		auto hit = t.intersect(ray(p, d, 0.0, 200.0), as);
		if (hit.type != intersection_type::none && kinds[hit.primitive_id] != 3) {
			float3 q = p + d * hit.distance, qn = tri_normal(v, hit.primitive_id, d);
			o[1] += float4(lit(c, t, as, sky, mean, q, qn, kinds[hit.primitive_id]), 1.0);
		}
	}
	float u = rnd(s), a = 6.2832 * rnd(s);
	float3 d = frame_of(n) * float3(sqrt(u) * cos(a), sqrt(u) * sin(a), sqrt(1.0 - u));
	if (dot(d, face) <= 0.0) d = reflect(d, face);
	auto hit = t.intersect(ray(p, d, 0.0, 200.0), as);
	float3 e;
	if (hit.type == intersection_type::none) {
		float3 sk, bo;
		sky_light(kind == 0 || kind == 3 ? 0.3 : 1.0, c.sky.rgb, sk, bo);
		e = d.y > 0.0 ? sk : bo;
	} else {
		float3 q = p + d * hit.distance, qn = tri_normal(v, hit.primitive_id, d);
		e = lit(c, t, as, sky, mean, q, qn, kinds[hit.primitive_id]);
	}
	o[0].rgb += e;
}
"""

let device = MTLCreateSystemDefaultDevice()!
guard device.supportsRaytracing else { print("no Metal ray tracing on this Mac"); exit(3) }
let queue = device.makeCommandQueue()!
let lib = try device.makeLibrary(source: source, options: nil)
let pipe = try device.makeComputePipelineState(function: lib.makeFunction(name: "trace")!)
func buffer(_ n: Int) -> MTLBuffer { device.makeBuffer(length: max(n, 16), options: .storageModeShared)! }
func load(_ name: String) throws -> MTLBuffer {
	let d = try Data(contentsOf: URL(fileURLWithPath: dir + "/" + name))
	return d.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: d.count, options: .storageModeShared)! }
}
let vb = device.makeBuffer(bytes: tris, length: tris.count * 4, options: .storageModeShared)!
let kb = device.makeBuffer(bytes: kinds, length: kinds.count * 4, options: .storageModeShared)!
let full = try load("full.bin"), plain = try load("plain.bin"), sky = try load("sky.bin")
let count = kinds.count
tris = []

let shape = MTLAccelerationStructureTriangleGeometryDescriptor()
shape.vertexBuffer = vb
shape.vertexStride = 12
shape.vertexFormat = .float3
shape.triangleCount = count
let desc = MTLPrimitiveAccelerationStructureDescriptor()
desc.geometryDescriptors = [shape]
let sizes = device.accelerationStructureSizes(descriptor: desc)
let accel = device.makeAccelerationStructure(size: sizes.accelerationStructureSize)!
let scratch = device.makeBuffer(length: sizes.buildScratchBufferSize, options: .storageModePrivate)!
func run(_ f: (MTLCommandBuffer) -> Void) -> Double {
	let cb = queue.makeCommandBuffer()!
	f(cb)
	cb.commit()
	cb.waitUntilCompleted()
	if let e = cb.error { print("GPU error:", e); exit(4) }
	return (cb.gpuEndTime - cb.gpuStartTime) * 1000
}
let built = run { cb in
	let e = cb.makeAccelerationStructureCommandEncoder()!
	e.build(accelerationStructure: accel, descriptor: desc, scratchBuffer: scratch, scratchBufferOffset: 0)
	e.endEncoding()
}

struct Cfg {
	var view, proj, inv: simd_float4x4
	var eye, sun, sunCol, sky: SIMD4<Float>
	var w, h, seed, mode: UInt32
}
func mat(_ a: [Float]) -> simd_float4x4 {
	simd_float4x4(columns: (SIMD4(a[0], a[1], a[2], a[3]), SIMD4(a[4], a[5], a[6], a[7]),
		SIMD4(a[8], a[9], a[10], a[11]), SIMD4(a[12], a[13], a[14], a[15])))
}
func v4(_ a: [Float]) -> SIMD4<Float> { SIMD4(a[0], a[1], a[2], 0) }
let view = mat(frame.view), proj = mat(frame.proj)
var cfg = Cfg(view: view, proj: proj, inv: (proj * view).inverse, eye: v4(frame.eye), sun: v4(frame.sun),
	sunCol: v4(frame.sun_colour), sky: v4(frame.sky), w: UInt32(w), h: UInt32(h), seed: 0, mode: 0)

let n = w * h
let sum = buffer(n * 48), mean = buffer(16 * 5)
func pass(_ mode: UInt32, _ seed: Int) -> Double {
	cfg.mode = mode
	cfg.seed = UInt32(seed)
	return run { cb in
		let e = cb.makeComputeCommandEncoder()!
		e.setComputePipelineState(pipe)
		e.setBytes(&cfg, length: MemoryLayout<Cfg>.stride, index: 0)
		for (i, b) in [sky, vb, kb, mean, sum].enumerated() { e.setBuffer(b, offset: 0, index: i + 1) }
		e.setAccelerationStructure(accel, bufferIndex: 6)
		e.useResource(accel, usage: .read)
		e.dispatchThreads(MTLSize(width: w, height: h, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
		e.endEncoding()
	}
}

func px(_ b: MTLBuffer) -> UnsafeMutablePointer<SIMD4<Float>> { b.contents().bindMemory(to: SIMD4<Float>.self, capacity: b.length / 16) }
let S = px(sky), P = px(plain), F = px(full), O = px(sum), M = px(mean)
let skyTint = SIMD3(frame.sky[0], frame.sky[1], frame.sky[2])
func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> { a + (b - a) * t }
func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float { let t = min(max((x - a) / (b - a), 0), 1); return t * t * (3 - 2 * t) }
func ambient(_ y: Float, _ tint: Float) -> SIMD3<Float> {
	let A = SIMD3<Float>(0.33, 0.40, 0.53), B = SIMD3<Float>(0.30, 0.25, 0.17), L = SIMD3<Float>(0.2126, 0.7152, 0.0722)
	return mix(mix(B, skyTint * (B * L).sum(), 0.35 * tint), mix(A, skyTint * (A * L).sum(), 0.65 * tint), smooth(-0.7, 0.9, y))
}
func rgb(_ v: SIMD4<Float>) -> SIMD3<Float> { SIMD3(v.x, v.y, v.z) }
func worldY(_ i: Int) -> Float {                      // the up part of a pixel's normal
	let m = rgb(S[i * 2 + 1]) * 2 - 1
	let l = max((m * m).sum().squareRoot(), 1e-4)
	return (view.columns.1.x * m.x + view.columns.1.y * m.y + view.columns.1.z * m.z) / l
}

// One pass to learn each pixel's kind, then the mean colour of each kind.
let warm = pass(0, 1)
var tally = [SIMD4<Float>](repeating: .zero, count: 5)
for i in stride(from: 0, to: n, by: 7) where S[i * 2].w > 0 {
	let kind = Int(O[i * 3 + 2].w)
	let a = rgb(S[i * 2]) / ambient(worldY(i), kind == 0 || kind == 3 ? 0.3 : 1)
	tally[kind] += SIMD4(min(a.x, 1), min(a.y, 1), min(a.z, 1), 1)
}
for j in 0..<5 { M[j] = tally[j].w > 0 ? tally[j] / tally[j].w : SIMD4(0.2, 0.18, 0.14, 1) }
let sunMs = (0..<5).map { pass(1, 10 + $0) }.sorted()[2]
let allMs = (0..<5).map { pass(0, 20 + $0) }.sorted()[2]
memset(sum.contents(), 0, sum.length)
let t0 = Date()
for r in 0..<rays { _ = pass(0, 100 + r) }
print(String(format: "TRACE triangles=%d build=%.1fms sun_ray=%.1fms sun+sky+sea=%.1fms (one ray each, %dx%d) %d rays in %.1fs",
	count, built, sunMs, allMs, w, h, rays, Date().timeIntervalSince(t0)))
_ = warm

func save(_ path: String, _ at: (Int) -> SIMD3<Float>) {
	var o = [UInt8](repeating: 255, count: n * 4)
	for i in 0..<n {
		let c = at(i)
		for j in 0..<3 {
			let x = min(max(c[j], 0), 1)
			o[i * 4 + j] = UInt8((x <= 0.0031308 ? x * 12.92 : 1.055 * pow(x, 1 / 2.4) - 0.055) * 255 + 0.5)
		}
	}
	let ctx = CGContext(data: &o, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
		space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
	let d = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)!
	CGImageDestinationAddImage(d, ctx.makeImage()!, nil)
	CGImageDestinationFinalize(d)
}
let inv = 1 / Float(rays)
let base = outPath.replacingOccurrences(of: ".png", with: "")
save(base + "_raster.png") { rgb(F[$0 * 2]) }
save(outPath) { i in
	let painted = rgb(P[i * 2]), amb = rgb(S[i * 2])
	if S[i * 2].w <= 0 { return painted }
	let kind = Int(O[i * 3 + 2].w)
	let sun = O[i * 3].w * inv
	if kind == 4 { return rgb(F[i * 2]) }              // drawn, but not in the scene: grass, effects
	let e = rgb(O[i * 3]) * inv / ambient(worldY(i), kind == 0 || kind == 3 ? 0.3 : 1)
	let c = (painted - amb) * sun + amb * e
	if kind != 3 { return c }
	let m = O[i * 3 + 1] * inv                           // .w = how often the mirror met something
	let cx = (Float(i % w) + 0.5) / Float(w) * 2 - 1
	let cy = 1 - (Float(i / w) + 0.5) / Float(h) * 2
	let p4: SIMD4<Float> = cfg.inv * SIMD4<Float>(cx, cy, 1 - 2 * S[i * 2].w, 1)
	let v = rgb(cfg.eye) - rgb(p4) / p4.w
	let f = 0.04 + 0.96 * pow(1 - max(v.y / (v * v).sum().squareRoot(), 0), 4)
	return c * (1 - f * m.w) + rgb(m) * f
}
