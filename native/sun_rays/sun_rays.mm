// OURS (docs/ascension/ray_tracing.md): the High quality look's sun shadows, traced
// with Metal's own ray tracing, which Godot does not offer on a Mac.
//
// One small class, SunRays, with one method, run(op, n, a, b) -> int, driven by
// render/SunRays.gd. Written against Godot's C interface alone, so it builds in
// seconds without godot-cpp (native/build_sun_rays.sh).
//
// THE HAND-OVER. Both pictures are made here, on Godot's device, and given to Godot as
// imported textures: Godot copies its depth into one, and its shaders read the other.
// Our work goes on Godot's own command queue once its frame is committed. Every pass
// Godot encodes declares that it reads its imported textures, and Metal tracks
// hazards on these two (Godot's own textures are not tracked), so our write to the
// shadow picture waits for the frame before it and the next frame waits for our write.
//
// THE SCENE is traced flat. The curve of the world is only a trick of drawing (each
// point sinks by drop(p) along view-up, and drop() does not change along view-up), so
// a drawn point is lifted back by its own drop and the ray runs over flat land. Then
// nothing has to be rebuilt when the camera moves.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <simd/simd.h>
#include <mach/mach_time.h>

#include <list>
#include <unordered_map>
#include <vector>

#include "gdextension_interface.h"

enum Op { START, TEXTURE, MESH, FORGET, PEOPLE, NODES, CROWD, FRAME, STAT };
enum { LAND = 1, MODEL = 2, PERSON = 4 };
static const size_t POSES_KEPT = 256;            // people's poses held as built meshes
static const int POSES_A_FRAME = 24;              // new ones built at most: a crowd that suddenly
                                                  // runs casts nearby poses for a frame or two

struct Params {                                   // render/SunRays.gd _params()
	simd_float4x4 inv_vp;
	simd_float4 eye, fwd, sun, up;                // eye.w = reach, sun.w = the sun's half-angle (rad)
	simd_float4 curve;                            // k, focus x, focus z, sin pitch
	simd_float4 axes;                             // right x, right z, forward x, forward z
	simd_float4 more;                             // cos pitch, pixel angle, person skip, mode
};

static NSString *const SOURCE = @R"MSL(
#include <metal_stdlib>
#include <metal_raytracing>
using namespace metal;
using namespace raytracing;
struct Params { float4x4 inv_vp; float4 eye, fwd, sun, up, curve, axes, more; };

static float3 lifted(constant Params &c, uint2 at, float2 size, float d) {
	float2 uv = (float2(at) + 0.5) / size;
	float4 h = c.inv_vp * float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 1.0 - 2.0 * d, 1.0);
	float3 p = h.xyz / h.w;
	float2 r = p.xz - c.curve.yz;
	float xv = dot(r, c.axes.xy);
	float zv = c.more.x * dot(r, c.axes.zw) - c.curve.w * p.y;
	return p + c.curve.x * (xv * xv + zv * zv) * c.up.xyz;
}

kernel void sun(uint2 at [[thread_position_in_grid]], constant Params &c [[buffer(0)]],
		instance_acceleration_structure scene [[buffer(1)]],
		texture2d<float> depth [[texture(0)]], texture2d<float, access::write> mask [[texture(1)]]) {
	uint2 last = uint2(mask.get_width() - 1, mask.get_height() - 1);
	float2 size = float2(last + 1);
	float d = depth.read(at).r;
	if (d <= 0.0) {                                    // the sky
		mask.write(float4(1.0, 1e6, 0.0, 0.0), at);
		return;
	}
	float3 p = lifted(c, at, size, d);
	float2 uv = (float2(at) + 0.5) / size;
	float4 h = c.inv_vp * float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 1.0 - 2.0 * d, 1.0);
	float away = dot(h.xyz / h.w - c.eye.xyz, c.fwd.xyz);
	if (c.more.w == 1.0) {                             // the hand-over alone, for a test
		mask.write(float4(fract(p.x) < 0.5 != fract(p.z) < 0.5 ? 1.0 : 0.0, away, 0.0, 0.0), at);
		return;
	}
	// The face this pixel lies on, from its nearer neighbours.
	float3 l = lifted(c, uint2(at.x > 0 ? at.x - 1 : 0, at.y), size, depth.read(uint2(at.x > 0 ? at.x - 1 : 0, at.y)).r) - p;
	float3 r = lifted(c, uint2(min(at.x + 1, last.x), at.y), size, depth.read(uint2(min(at.x + 1, last.x), at.y)).r) - p;
	float3 u = lifted(c, uint2(at.x, at.y > 0 ? at.y - 1 : 0), size, depth.read(uint2(at.x, at.y > 0 ? at.y - 1 : 0)).r) - p;
	float3 b = lifted(c, uint2(at.x, min(at.y + 1, last.y)), size, depth.read(uint2(at.x, min(at.y + 1, last.y))).r) - p;
	float3 dx = at.x > 0 && dot(l, l) < dot(r, r) ? -l : r;
	float3 dy = at.y > 0 && dot(u, u) < dot(b, b) ? -u : b;
	float3 n = cross(dy, dx);
	float len = length(n);
	n = len > 0.0 ? n / len : c.sun.xyz;
	if (dot(n, c.eye.xyz - h.xyz / h.w) < 0.0) n = -n;
	float foot = away * c.more.y;                      // how much ground a pixel covers
	// At the edge of a roof the smoothed picture holds a depth between the roof's and
	// the ground's: a point in mid-air, on neither. It is marked (a distance below 0)
	// for the shaders to pass over.
	bool stray = min(length(l), length(r)) > 6.0 * foot || min(length(u), length(b)) > 6.0 * foot;
	float3 o = p + n * (0.012 + 1.2 * foot) + c.sun.xyz * (0.012 + 0.5 * foot);
	float3 dir = c.sun.xyz;
	if (c.sun.w > 0.0) {                               // a point on the sun's disc
		float a = 6.2832 * fract(52.9829189 * fract(dot(float2(at), float2(0.06711056, 0.00583715))));
		float q = c.sun.w * sqrt(fract(0.7548776662 * float(at.x) + 0.5698402910 * float(at.y)));
		float3 t = normalize(cross(dir, float3(0.0, 0.0, 1.0)));
		dir = normalize(dir + q * (cos(a) * t + sin(a) * cross(dir, t)));
	}
	intersector<instancing> trace;
	trace.assume_geometry_type(geometry_type::triangle);
	trace.force_opacity(forced_opacity::opaque);
	trace.accept_any_intersection(true);
	bool lit = trace.intersect(ray(o, dir, 0.0, 60.0), scene, 2).type == intersection_type::none;
	// A person is traced in the nearest pose held, which is not quite the one drawn:
	// start past his own skin.
	if (lit) lit = trace.intersect(ray(o, dir, c.more.z, 60.0), scene, 4).type == intersection_type::none;
	// The land is flat triangles lit as a smooth hill: a face turned just past the sun
	// would go dark whole, with its corners showing. So a ray comes back down from the
	// sun's side and finds how far the light leaves the land for good; within a cell or
	// two of the point that is the hill's own curve, which the shading already darkens.
	float sunny = lit ? 1.0 : 0.0;
	if (lit) {
		intersector<instancing> down;
		down.assume_geometry_type(geometry_type::triangle);
		down.force_opacity(forced_opacity::opaque);
		auto hit = down.intersect(ray(o + dir * 60.0, -dir, 0.0, 60.0), scene, 1);
		if (hit.type != intersection_type::none) sunny = 1.0 - smoothstep(0.6, 2.5, 60.0 - hit.distance);
	}
	mask.write(float4(sunny, stray ? -away : away, 0.0, 0.0), at);
}
)MSL";

struct Built { id<MTLAccelerationStructure> as; };
struct People {
	int w = 0, h = 0, nv = 0;
	std::vector<__fp16> vat;
	std::vector<int> column;
	id<MTLBuffer> index;
	std::vector<float> crowd;                     // 16 floats a person (render/UnitModels.gd)
};
struct Pose { id<MTLAccelerationStructure> as; std::list<uint64_t>::iterator age; };
struct NodeRow { uint64_t node; int mesh, kind; };

static GDExtensionInterfaceObjectGetInstanceFromId object_from_id;
static GDExtensionInterfaceObjectMethodBindPtrcall ptrcall;
static GDExtensionMethodBindPtr get_transform, get_visible;

struct Rays {
	id<MTLDevice> dev;
	id<MTLCommandQueue> queue;
	id<MTLComputePipelineState> pipe;
	id<MTLTexture> depth, mask;
	std::unordered_map<int, Built> meshes;
	std::unordered_map<int, People> people;
	std::unordered_map<uint64_t, Pose> poses;
	std::list<uint64_t> ages;                     // newest first
	std::vector<NodeRow> nodes;
	NSMutableArray<MTLPrimitiveAccelerationStructureDescriptor *> *todo = [NSMutableArray new];
	NSMutableArray<id<MTLAccelerationStructure>> *todo_as = [NSMutableArray new];
	id<MTLAccelerationStructure> scene;
	id<MTLBuffer> scene_scratch;
	NSUInteger scene_room = 0;
	uint64_t bytes = 0;
	int drawn = 0, built = 0, fresh_poses = 0;
	std::atomic<int64_t> gpu_us{0}, error{0};

	id<MTLAccelerationStructure> build(id<MTLBuffer> v, id<MTLBuffer> i, NSUInteger tris, bool quick) {
		MTLAccelerationStructureTriangleGeometryDescriptor *g = [MTLAccelerationStructureTriangleGeometryDescriptor descriptor];
		g.vertexBuffer = v;
		g.vertexStride = 12;
		g.triangleCount = tris;
		if (i) {
			g.indexBuffer = i;
			g.indexType = MTLIndexTypeUInt32;
		}
		MTLPrimitiveAccelerationStructureDescriptor *d = [MTLPrimitiveAccelerationStructureDescriptor descriptor];
		d.geometryDescriptors = @[ g ];
		if (quick) d.usage = MTLAccelerationStructureUsagePreferFastBuild;
		id<MTLAccelerationStructure> as = [dev newAccelerationStructureWithSize:[dev accelerationStructureSizesWithDescriptor:d].accelerationStructureSize];
		[todo addObject:d];
		[todo_as addObject:as];
		return as;
	}

	int64_t start(id<MTLDevice> d, id<MTLCommandQueue> q) {
		dev = d;
		queue = q;
		if (!d || !q || !d.supportsRaytracing) return 0;
		NSError *e = nil;
		id<MTLLibrary> lib = [d newLibraryWithSource:SOURCE options:nil error:&e];
		if (lib) pipe = [d newComputePipelineStateWithFunction:[lib newFunctionWithName:@"sun"] error:&e];
		if (!pipe) fprintf(stderr, "SunRays: %s\n", e.localizedDescription.UTF8String);
		return pipe != nil;
	}

	int64_t texture(int which, int w, int h) {
		MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:which ? MTLPixelFormatRG32Float : MTLPixelFormatR32Float
				width:w height:h mipmapped:NO];
		t.storageMode = MTLStorageModePrivate;
		t.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
		t.hazardTrackingMode = MTLHazardTrackingModeTracked;
		id<MTLTexture> x = [dev newTextureWithDescriptor:t];
		(which ? mask : depth) = x;
		return (int64_t)(uintptr_t)(__bridge void *)x;
	}

	// The pose at VAT row `row` of people kind `u`, built when first met.
	id<MTLAccelerationStructure> pose(int u, int row) {
		People &p = people[u];
		row = std::min(std::max(row, 0), p.h - 1);
		uint64_t key = ((uint64_t)u << 32) | (uint32_t)row;
		auto at = poses.find(key);
		if (at != poses.end()) {
			ages.splice(ages.begin(), ages, at->second.age);
			return at->second.as;
		}
		if (fresh_poses >= POSES_A_FRAME) {
			for (int off = 1; off <= 24; off++)
				for (int near : { row - off, row + off }) {
					at = poses.find(((uint64_t)u << 32) | (uint32_t)near);
					if (near >= 0 && at != poses.end()) {
						ages.splice(ages.begin(), ages, at->second.age);
						return at->second.as;
					}
				}
			return nil;
		}
		fresh_poses++;
		id<MTLBuffer> v = [dev newBufferWithLength:p.nv * 12 options:MTLResourceStorageModeShared];
		float *o = (float *)v.contents;
		const __fp16 *r = p.vat.data() + (size_t)row * p.w * 4;
		for (int i = 0; i < p.nv; i++) {
			const __fp16 *s = r + p.column[i] * 4;
			o[i * 3] = s[0];
			o[i * 3 + 1] = s[1];
			o[i * 3 + 2] = s[2];
		}
		id<MTLAccelerationStructure> as = build(v, p.index, p.index.length / 12, true);
		ages.push_front(key);
		poses[key] = { as, ages.begin() };
		return as;
	}

	int64_t frame(const Params &c) {
		if (!pipe || !depth || !mask) return -1;
		std::vector<MTLAccelerationStructureInstanceDescriptor> list;
		NSMutableArray<id<MTLAccelerationStructure>> *parts = [NSMutableArray new];
		std::unordered_map<void *, uint32_t> seat;
		simd_float2 focus = { c.curve.y, c.curve.z };
		float reach = c.eye.w;
		auto drop = [&](float x, float y, float z) {
			float dx = x - focus.x, dz = z - focus.y;
			float xv = dx * c.axes.x + dz * c.axes.y;
			float zv = c.more.x * (dx * c.axes.z + dz * c.axes.w) - c.curve.w * y;
			return c.curve.x * (xv * xv + zv * zv);
		};
		// `m` = Godot's rows: three of the turn, then the origin.
		auto put = [&](id<MTLAccelerationStructure> as, const float *b, const float *o, int kind) {
			void *k = (__bridge void *)as;
			auto s = seat.find(k);
			if (s == seat.end()) {
				s = seat.emplace(k, (uint32_t)parts.count).first;
				[parts addObject:as];
			}
			float lift = kind == LAND ? 0.0f : drop(o[0], o[1], o[2]);
			MTLAccelerationStructureInstanceDescriptor d = {};
			for (int col = 0; col < 3; col++)
				d.transformationMatrix.columns[col] = MTLPackedFloat3Make(b[col], b[3 + col], b[6 + col]);
			d.transformationMatrix.columns[3] = MTLPackedFloat3Make(o[0] + lift * c.up.x, o[1] + lift * c.up.y, o[2] + lift * c.up.z);
			d.options = MTLAccelerationStructureInstanceOptionOpaque | MTLAccelerationStructureInstanceOptionDisableTriangleCulling;
			d.mask = kind;
			d.accelerationStructureIndex = s->second;
			list.push_back(d);
		};
		for (const NodeRow &r : nodes) {
			auto m = meshes.find(r.mesh);
			GDExtensionObjectPtr node = m == meshes.end() ? nullptr : object_from_id(r.node);
			if (!node) continue;
			float t[12];
			ptrcall(get_transform, node, nullptr, t);
			float slack = r.kind == LAND ? 12.0f : 0.0f;
			float cx = t[9] + (r.kind == LAND ? 8.0f : 0.0f), cz = t[11] - (r.kind == LAND ? 8.0f : 0.0f);
			if (hypotf(cx - focus.x, cz - focus.y) > reach + slack) continue;
			uint8_t seen = 0;
			ptrcall(get_visible, node, nullptr, &seen);
			if (seen) put(m->second.as, t, t + 9, r.kind);
		}
		fresh_poses = 0;
		for (auto &u : people) {
			const std::vector<float> &f = u.second.crowd;
			for (size_t i = 0; i + 16 <= f.size(); i += 16) {
				const float *q = f.data() + i;
				float b[9] = { q[0], q[1], q[2], q[4], q[5], q[6], q[8], q[9], q[10] }, o[3] = { q[3], q[7], q[11] };
				if (b[4] < 0.0001f || hypotf(o[0] - focus.x, o[2] - focus.y) > reach) continue;
				id<MTLAccelerationStructure> as = pose(u.first, (int)((q[14] < 0.5f ? q[12] : q[13]) + 0.5f));
				if (as) put(as, b, o, PERSON);
			}
		}
		drawn = (int)list.size();
		built = (int)todo.count;

		id<MTLCommandBuffer> cb = [queue commandBuffer];
		cb.label = @"Sun rays";
		if (todo.count) {
			NSUInteger most = 0;
			std::vector<NSUInteger> off;
			for (MTLPrimitiveAccelerationStructureDescriptor *d in todo) {
				off.push_back(most);
				most += ([dev accelerationStructureSizesWithDescriptor:d].buildScratchBufferSize + 255) & ~(NSUInteger)255;
			}
			id<MTLBuffer> scratch = [dev newBufferWithLength:most options:MTLResourceStorageModePrivate];
			id<MTLAccelerationStructureCommandEncoder> e = [cb accelerationStructureCommandEncoder];
			for (NSUInteger i = 0; i < todo.count; i++)
				[e buildAccelerationStructure:todo_as[i] descriptor:todo[i] scratchBuffer:scratch scratchBufferOffset:off[i]];
			[e endEncoding];
			[todo removeAllObjects];
			[todo_as removeAllObjects];
		}
		MTLInstanceAccelerationStructureDescriptor *top = [MTLInstanceAccelerationStructureDescriptor descriptor];
		top.instanceCount = list.size();
		top.instancedAccelerationStructures = parts;
		if (list.empty()) list.push_back({});
		top.instanceDescriptorBuffer = [dev newBufferWithBytes:list.data() length:list.size() * sizeof(list[0]) options:MTLResourceStorageModeShared];
		if (!scene || list.size() > scene_room) {
			scene_room = list.size() + list.size() / 2 + 64;
			NSUInteger n = top.instanceCount;
			top.instanceCount = scene_room;
			MTLAccelerationStructureSizes z = [dev accelerationStructureSizesWithDescriptor:top];
			top.instanceCount = n;
			scene = [dev newAccelerationStructureWithSize:z.accelerationStructureSize];
			scene_scratch = [dev newBufferWithLength:z.buildScratchBufferSize options:MTLResourceStorageModePrivate];
		}
		id<MTLAccelerationStructureCommandEncoder> a = [cb accelerationStructureCommandEncoder];
		[a buildAccelerationStructure:scene descriptor:top scratchBuffer:scene_scratch scratchBufferOffset:0];
		[a endEncoding];

		id<MTLComputeCommandEncoder> e = [cb computeCommandEncoder];
		[e setComputePipelineState:pipe];
		[e setBytes:&c length:sizeof(c) atIndex:0];
		[e setAccelerationStructure:scene atBufferIndex:1];
		for (id<MTLAccelerationStructure> p in parts) [e useResource:p usage:MTLResourceUsageRead];
		[e setTexture:depth atIndex:0];
		[e setTexture:mask atIndex:1];
		[e dispatchThreads:MTLSizeMake(mask.width, mask.height, 1) threadsPerThreadgroup:MTLSizeMake(8, 8, 1)];
		[e endEncoding];
		std::atomic<int64_t> *us = &gpu_us, *bad = &error;
		id keep = pipe;                           // (this object may go first)
		[cb addCompletedHandler:^(id<MTLCommandBuffer> done) {
			(void)keep;
			if (done.error) {
				if (bad->fetch_add(1) == 0) fprintf(stderr, "SunRays: %s\n", done.error.localizedDescription.UTF8String);
			}
			us->store((int64_t)((done.GPUEndTime - done.GPUStartTime) * 1e6));
		}];
		[cb commit];
		last = cb;
		while (ages.size() > POSES_KEPT) {         // (Metal keeps what the buffer above uses)
			poses.erase(ages.back());
			ages.pop_back();
		}
		return drawn;
	}
	id<MTLCommandBuffer> last;
	~Rays() { [last waitUntilCompleted]; }

	int64_t stat(int which) {
		uint64_t b = 0;
		switch (which) {
			case 0: return gpu_us.load();
			case 1: return drawn;
			case 2: return built;
			case 3: return error.load();
			case 4: return (int64_t)poses.size();
			case 5:
				for (auto &m : meshes) b += m.second.as.size;
				return (int64_t)b;
			case 6:
				for (auto &p : poses) b += p.second.as.size;
				return (int64_t)b;
		}
		return -1;
	}

	int64_t run(int op, int n, const uint8_t *a, int64_t an, const uint8_t *b, int64_t bn) {
		switch (op) {
			case START: {
				if (an < 16) return 0;
				const int64_t *p = (const int64_t *)a;
				return start((__bridge id<MTLDevice>)(void *)p[0], (__bridge id<MTLCommandQueue>)(void *)p[1]);
			}
			case TEXTURE:
				return an < 8 ? 0 : texture(n, ((const int32_t *)a)[0], ((const int32_t *)a)[1]);
			case MESH: {
				NSUInteger tris = b ? bn / 12 : an / 36;
				if (!tris || !a) return 0;
				id<MTLBuffer> v = [dev newBufferWithBytes:a length:an options:MTLResourceStorageModeShared];
				id<MTLBuffer> i = b ? [dev newBufferWithBytes:b length:bn options:MTLResourceStorageModeShared] : nil;
				meshes[n] = { build(v, i, tris, false) };
				return (int64_t)tris;
			}
			case FORGET:
				return (int64_t)meshes.erase(n);
			case PEOPLE: {                         // a = the positions, b = w, h, points, indices; columns; indices
				const int32_t *h = (const int32_t *)b;
				if (bn < 16 || bn < 16 + ((int64_t)h[2] + h[3]) * 4 || an < (int64_t)h[0] * h[1] * 8) return 0;
				People &p = people[n];
				p.w = h[0];
				p.h = h[1];
				p.nv = h[2];
				p.vat.assign((const __fp16 *)a, (const __fp16 *)a + (size_t)p.w * p.h * 4);
				p.column.assign(h + 4, h + 4 + p.nv);
				p.index = [dev newBufferWithBytes:h + 4 + p.nv length:h[3] * 4 options:MTLResourceStorageModeShared];
				return h[3] / 3;
			}
			case NODES: {                          // a = instance ids, b = (mesh, kind) for each
				nodes.clear();
				for (int i = 0; i < n && (i + 1) * 8 <= an && (i + 1) * 8 <= bn; i++)
					nodes.push_back({ ((const uint64_t *)a)[i], ((const int32_t *)b)[i * 2], ((const int32_t *)b)[i * 2 + 1] });
				return (int64_t)nodes.size();
			}
			case CROWD:
				if (!people.count(n)) return 0;
				people[n].crowd.assign((const float *)a, (const float *)a + an / 4);
				return an / 64;
			case FRAME: {
				Params c;
				if (an != sizeof(c)) return -1;
				memcpy(&c, a, sizeof(c));
				return frame(c);
			}
			case STAT:
				return stat(n);
		}
		return -1;
	}
};

// --- Godot's side --------------------------------------------------------------

static GDExtensionClassLibraryPtr library;
static GDExtensionInterfaceClassdbConstructObject2 construct;
static GDExtensionInterfaceObjectSetInstance set_instance;
static GDExtensionInterfacePackedByteArrayOperatorIndexConst bytes_at;
static GDExtensionPtrBuiltInMethod bytes_size;
static GDExtensionPtrDestructor bytes_free;
static GDExtensionTypeFromVariantConstructorFunc to_int, to_bytes;
static GDExtensionVariantFromTypeConstructorFunc from_int;
static void *CLASS_NAME, *PARENT_NAME, *METHOD_NAME, *EMPTY;      // StringNames, one pointer each

static GDExtensionObjectPtr make(void *, GDExtensionBool) {
	GDExtensionObjectPtr o = construct(&PARENT_NAME);
	set_instance(o, &CLASS_NAME, new Rays());
	return o;
}
static void unmake(void *, GDExtensionClassInstancePtr p) {
	@autoreleasepool { delete (Rays *)p; }
}
static int64_t go(Rays *r, int64_t op, int64_t n, const void *a, const void *b) {
	int64_t an = 0, bn = 0;
	bytes_size((void *)a, nullptr, &an, 0);
	bytes_size((void *)b, nullptr, &bn, 0);
	@autoreleasepool {
		return r->run((int)op, (int)n, an ? bytes_at(a, 0) : nullptr, an, bn ? bytes_at(b, 0) : nullptr, bn);
	}
}
static void call(void *, GDExtensionClassInstancePtr self, const GDExtensionConstVariantPtr *args, GDExtensionInt count,
		GDExtensionVariantPtr ret, GDExtensionCallError *err) {
	if (count != 4) {
		err->error = count < 4 ? GDEXTENSION_CALL_ERROR_TOO_FEW_ARGUMENTS : GDEXTENSION_CALL_ERROR_TOO_MANY_ARGUMENTS;
		err->expected = 4;
		return;
	}
	int64_t op, n;
	uint64_t a[2], b[2];                          // two PackedByteArrays
	to_int(&op, (void *)args[0]);
	to_int(&n, (void *)args[1]);
	to_bytes(a, (void *)args[2]);
	to_bytes(b, (void *)args[3]);
	int64_t out = go((Rays *)self, op, n, a, b);
	bytes_free(a);
	bytes_free(b);
	from_int(ret, &out);
	err->error = GDEXTENSION_CALL_OK;
}
static void fast_call(void *, GDExtensionClassInstancePtr self, const GDExtensionConstTypePtr *args, GDExtensionTypePtr ret) {
	*(int64_t *)ret = go((Rays *)self, *(const int64_t *)args[0], *(const int64_t *)args[1], args[2], args[3]);
}

static GDExtensionInterfaceGetProcAddress proc;
template <class T> static T find(const char *name) { return (T)proc(name); }

static void begin(void *, GDExtensionInitializationLevel level) {
	if (level != GDEXTENSION_INITIALIZATION_SCENE) return;
	auto name = find<GDExtensionInterfaceStringNameNewWithUtf8Chars>("string_name_new_with_utf8_chars");
	auto bind = find<GDExtensionInterfaceClassdbGetMethodBind>("classdb_get_method_bind");
	auto to = find<GDExtensionInterfaceGetVariantToTypeConstructor>("get_variant_to_type_constructor");
	auto from = find<GDExtensionInterfaceGetVariantFromTypeConstructor>("get_variant_from_type_constructor");
	construct = find<GDExtensionInterfaceClassdbConstructObject2>("classdb_construct_object2");
	set_instance = find<GDExtensionInterfaceObjectSetInstance>("object_set_instance");
	object_from_id = find<GDExtensionInterfaceObjectGetInstanceFromId>("object_get_instance_from_id");
	ptrcall = find<GDExtensionInterfaceObjectMethodBindPtrcall>("object_method_bind_ptrcall");
	bytes_at = find<GDExtensionInterfacePackedByteArrayOperatorIndexConst>("packed_byte_array_operator_index_const");
	bytes_free = find<GDExtensionInterfaceVariantGetPtrDestructor>("variant_get_ptr_destructor")(GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY);
	void *size, *node, *xf, *vis;
	name(&size, "size");
	name(&node, "Node3D");
	name(&xf, "get_global_transform");
	name(&vis, "is_visible_in_tree");
	name(&CLASS_NAME, "SunRays");
	name(&PARENT_NAME, "RefCounted");
	name(&METHOD_NAME, "run");
	name(&EMPTY, "");
	bytes_size = find<GDExtensionInterfaceVariantGetPtrBuiltinMethod>("variant_get_ptr_builtin_method")(
			GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY, &size, 3173160232);
	get_transform = bind(&node, &xf, 3229777777);
	get_visible = bind(&node, &vis, 36873697);
	to_int = to(GDEXTENSION_VARIANT_TYPE_INT);
	to_bytes = to(GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY);
	from_int = from(GDEXTENSION_VARIANT_TYPE_INT);
	if (!bytes_size || !get_transform || !get_visible) return;       // a Godot this was not made for

	GDExtensionClassCreationInfo4 c = {};
	c.is_exposed = true;
	c.create_instance_func = make;
	c.free_instance_func = unmake;
	find<GDExtensionInterfaceClassdbRegisterExtensionClass4>("classdb_register_extension_class4")(library, &CLASS_NAME, &PARENT_NAME, &c);

	static void *names[4], *hint;
	const char *text[4] = { "op", "n", "a", "b" };
	find<GDExtensionInterfaceStringNewWithUtf8Chars>("string_new_with_utf8_chars")(&hint, "");
	GDExtensionPropertyInfo args[4], ret = { GDEXTENSION_VARIANT_TYPE_INT, &EMPTY, &EMPTY, 0, &hint, 6 };
	GDExtensionClassMethodArgumentMetadata meta[4] = {};
	for (int i = 0; i < 4; i++) {
		name(&names[i], text[i]);
		args[i] = { i < 2 ? GDEXTENSION_VARIANT_TYPE_INT : GDEXTENSION_VARIANT_TYPE_PACKED_BYTE_ARRAY, &names[i], &EMPTY, 0, &hint, 6 };
	}
	GDExtensionClassMethodInfo m = {};
	m.name = &METHOD_NAME;
	m.call_func = call;
	m.ptrcall_func = fast_call;
	m.method_flags = GDEXTENSION_METHOD_FLAGS_DEFAULT;
	m.has_return_value = true;
	m.return_value_info = &ret;
	m.argument_count = 4;
	m.arguments_info = args;
	m.arguments_metadata = meta;
	find<GDExtensionInterfaceClassdbRegisterExtensionClassMethod>("classdb_register_extension_class_method")(library, &CLASS_NAME, &m);
}

static void end(void *, GDExtensionInitializationLevel level) {
	if (level == GDEXTENSION_INITIALIZATION_SCENE && CLASS_NAME)
		find<GDExtensionInterfaceClassdbUnregisterExtensionClass>("classdb_unregister_extension_class")(library, &CLASS_NAME);
}

extern "C" __attribute__((visibility("default"))) GDExtensionBool sun_rays_init(GDExtensionInterfaceGetProcAddress p,
		GDExtensionClassLibraryPtr lib, GDExtensionInitialization *init) {
	proc = p;
	library = lib;
	init->minimum_initialization_level = GDEXTENSION_INITIALIZATION_SCENE;
	init->initialize = begin;
	init->deinitialize = end;
	return true;
}
