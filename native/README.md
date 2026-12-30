# Route planning in C++ and GDScript

In large battles, several groups may search for routes in the same turn.
An unreachable destination can be particularly expensive because the
search tries several ways around the world and two limits on steepness.

The [C++ extension](src/route_core.cpp) accelerates these searches. The
[GDScript planner](../sim/RoutePlanner.gd) handles them when the extension
is unavailable. Both implementations must return identical routes.

## How a route is calculated

| Stage | Responsibility |
|---|---|
| Preparation | GDScript selects destinations across the map edges and checks whether travel on foot or by vehicle is possible. |
| Search | C++ tries the available routes, follows obstacles on either side and checks the slopes along each route. |
| Terrain checks | C++ reads heights and movement restrictions directly. GDScript handles exceptions such as permission to pass through a building. |
| Simplification | The planner removes unnecessary waypoints wherever a direct path is clear. |
| Result | GDScript returns the route and records failed searches so they can be reused while the terrain remains unchanged. |

An uncached search can make about 4,500 terrain queries. At roughly
10 microseconds per call across the language boundary, those calls alone
can cost 45 milliseconds. Sharing the terrain arrays lets C++ answer most
queries directly. Changes to terrain or building footprints invalidate
the affected cached results.

## Building the extension

The extension is optional. The [dependency script](fetch_godot_cpp.sh)
fetches the pinned `godot-cpp` release, `godot-4.5-stable` at `e83fd09`.
Run the commands from the repository root with Git, Python 3, SCons and
a C++ compiler installed. macOS also requires the Xcode Command Line Tools.

```bash
python3 -m pip install scons
native/fetch_godot_cpp.sh
```

### Linux x86-64

```bash
scons -C native platform=linux arch=x86_64 target=template_debug -j4
```

### macOS on Apple silicon

```bash
scons -C native platform=macos arch=arm64 target=template_debug -j8
```

The editor loads the debug library from `native/bin/`. For a release
build, repeat the platform command with `target=template_release`.
[NativeRoute.gd](../sim/NativeRoute.gd) loads the extension when the
matching library is present.

## Release builds

Every release build ships the release library, so players get the C++
search. An exported game cannot load a library from inside its PCK, so
[build.sh](../tools/release/build.sh) puts it beside the executable on
Windows and Linux, and in `Contents/Frameworks` inside the macOS app,
where Godot's loader looks when the `res://` path is missing. The PCK
carries only the config file, and the build fails without the library or
the config.

| Platform | Where the library comes from |
|---|---|
| macOS | `native/bin/`, built on the Mac with the release command above (`--native DIR` to use another folder) |
| Windows | the `native-windows` artifact of the linux-build workflow (cross-built with mingw-w64), passed as `--native` |
| Linux | the `native-linux` artifact, built in an Ubuntu 20.04 container so it runs on the same distributions as the game |

An exported build logs `ROUTE_LIB native` at start-up when the library
loaded, or `ROUTE_LIB missing` with the reason. The Linux smoke test and
the workflow's Windows check both fail on anything but `native`.

## Comparing results

The [route tests](../tests/native_route_tests.gd) cover islands, narrow
straits, steep ridges, map edges and changes to the terrain. They compare
routes, failed searches and cached results. A deliberate difference in
the test terrain checks that the comparison detects a mismatch.

```bash
POP_TEST_ONLY=test_native_route tools/run_tests.sh
tools/run_tests.sh
```

A skipped native test usually means the library was unavailable.

| Source build option | Purpose |
|---|---|
| `--gfx route_native=auto` | Load the extension when available. This is the default. |
| `--gfx route_native=off` | Run all searches in GDScript. |
| `--route-native-check` | Compare both planners during play. Differences produce a `ROUTE_NATIVE_MISMATCH` message. |
| `--route-native-gd-oracle` | Send terrain queries through GDScript to compare performance. |

### Recording a search

After converting the original game files, the following example records
up to 160 searches on level 14. Recordings contain terrain data from
the level and must remain local.

```bash
mkdir -p tests/data/route_searches
godot --headless --fixed-fps 60 --path . -- --campaign --campaign-level 14 \
  --autoplay-player --no-flyby --no-start-cam --msg-auto-ok --deterministic \
  --quit-on-endgame --route-record "$PWD/tests/data/route_searches/L14.bin" 160 \
  --quit-tick 9000
```

## The Mac's traced shadows

[sun_rays.mm](sun_rays/sun_rays.mm) is a second, separate library, for the High quality
look on a Mac: it traces the sun's shadows with Metal. It needs no `godot-cpp`. Build it
with the Xcode Command Line Tools:

```bash
native/build_sun_rays.sh
```

Without it the look uses shadow maps.
