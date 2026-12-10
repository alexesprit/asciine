# Aquarium

Aquarium is the public scene name and `aquarium` is its CLI identifier.
The implementation lives in [Reef](../../Sources/Asciine/Reef). `ReefScene`
owns per-view framing and publishes scene data to the rendering adapters.
`ReefWorld` advances fish, fins, clam, tentacles, bubbles, and marine snow
on the simulation clock. The fixed scene geometry includes the sand,
coral, and anemone base.

## Geometry and materials

`ReefCPU` and `ReefGPU` draw the running world through the shared raster grid.
The Metal raster and trace adapters use the same fish pose and fin control
points. Trace fish bodies and fins have indexed surfaces with rest-pose
materials. The body uses fish pigment and material detail from the rest pose.
Fin pigment tints light from both sides. In transport, a fin splits its
diffuse contribution between reflection and thin-surface transmission.

`AnemoneBase` supplies a single static body to CPU raster, Metal raster, and
path tracing. Its buried foot flares into an asymmetric, folded oral disc.
Two low rock surfaces conceal part of the foot while leaving space below the
forward-facing roots. Tentacle roots sit just inside triangles sampled on the
disc. The slender chains vary from upright to outward-facing and have
elongated swellings near their tips.
The same radius samples drive rendered geometry, fish clearance, and sand
constraints. The body pigment follows the anemone body controls.

Tentacle nodes follow their current and bend targets with two exponential
decays. Contact-induced bends fade separately. The scene projects each
updated node back to its link length and applies fish and sand constraints
before rendering.

`ReefTrace` puts fish, coral, and tentacles in a world-space deforming mesh.
Metal evaluates the uploaded fish pose and tentacle nodes into positions and
normals. Stable primitive indices and corresponding previous positions let
temporal history follow an animated surface. The GPU refits the mesh when
the pose advances. Camera motion alone leaves the mesh intact. Sand is
static, the clam uses separate rigid shell and mantle instances, and bubbles
and marine snow use small rigid instances.

## Underwater lighting

Grounded is Aquarium's production path-tracing calibration. It uses a strong
overhead key, reduced sky fill and sand bounce, and light-responsive sand glyphs.
`ReefSunlit` supplies the solar-phase directional light, environment
radiance, RGB water absorption, and scattering. A local spotlight fills the
underside of the open clam. The tracer uses a planar waterline, homogeneous
water with refractive index 1.333, and an eight-scene-unit optical range for
distant light. It integrates single scattering along the primary water path,
including up to a bubble hit. Bubbles instance an air-filled sphere and use
the tracer's dielectric transport. See the [shared optical transport
contract](../scene-rendering.md#optical-transport-and-presentation) for ray
attenuation, visibility, history, and volume diagnostics.

Three shallow wave modes follow Reef simulation time. For direct sunlight
at a primary surface, the caustic calculation estimates focusing through a
refracted connection to the water sheet, with Fresnel transmission and a
visibility test along the finite water path. The sky side is assumed clear.
The gain is bounded and blends back to broad directional light at depth,
at low sun angles, and when the connection is poorly conditioned.
Environment light, secondary paths, and volume scattering use broad
lighting. The wave sheet leaves the intersection geometry and planar bulk
medium boundary intact.

## Time of day and backdrop

Aquarium consumes the shared [Time of Day](../scene-rendering.md#time-of-day)
preference through `SceneClock`. Its live cycle uses uncapped elapsed time
after the first callback. Fish and other world animation follow simulation
ticks. `ReefEnvironment` samples civil time for the raster tint and water
gradient. Sunlit Reef interpolates its own directional light, transport sky,
and backdrop across four solar phases.

A seeded variation follows Reef simulation ticks and blends the Sunlit
backdrop toward blue, clear, or quiet color gradients. It continues at fixed
civil time and across midnight wraps. The variation is a backdrop effect.
Transport gets its environment radiance from the current solar phase.

## ASCII presentation

Grounded applies a 1× linear gain at resolve (0.8× on the reference gain of 1.25×). Ordinary surface glyphs
follow perceptual steps in relative illumination. Fixed marks and material
highlights keep their glyph selection. The compositor blends glyph coverage,
glow, and the decoded water gradient in linear light before sRGB encoding.
On trace misses, in-scattering can produce dim glyphs without surface
coverage. Raster and trace geometry diagnostic views retain the decorative
light bands and their raster-style presentation.

## Capture and verification

Run `make run` for the standalone development host. Select Aquarium and
use Playback to switch between the saved renderer, Metal raster, and Metal
path tracing. The shared Time of Day Override offers a fixed civil time for
lighting inspection while fish continue swimming. Playback Pause also holds
the simulation pose.

### Standalone diagnostics

The **Aquarium Diagnostics** panel shows multipliers relative to the
reference inputs at the current time of day. Grounded is the initial calibration. The light readout shows the
effective RGB direct and zenith radiance in path tracing or the current tint
gain in raster.

| Control | Range | Effect |
| --- | --- | --- |
| Direct light | 0–4× | Scales the main directional light in path tracing, including its contribution to volume scattering. |
| Sky light | 0–2× | Scales the path-traced sky radiance at both endpoints. |
| Exposure | 0.1–2× | Scales the reference 1.25× resolve gain before output mapping. |
| Water optics | On / Off | Bypasses water absorption, scattering, and surface refraction and caustics when off. The backdrop and scene geometry remain visible. On by default. |
| Scattering | 0–2× | Scales water scattering, including its contribution to extinction. |
| Waves | 0–2× | Scales the three caustic wave amplitudes in path tracing. At zero the sheet is flat and still refracts light. |
| Key side | 0–2 | Adds `value - 1` to the key direction's X component before normalization. One uses the unshifted direction. |
| Arm body / Arm tips | 0–2× | Independently scale reflectance along the existing tentacle material gradient. Components are bounded to one. |
| Light-responsive sand | On / Off | Uses the existing material glyph ramp for sand instead of fixed dots. On by default. |
| Sand | 0–4× | Scales sand diffuse reflectance. |
| Sand warmth | 1–2 | Blends from authored sand pigment toward a warmer reflectance. Values below one preserve the authored tint. |
| Fish G/B | 0–2× | Scales green and blue reflectance in warm fish pigments; white bars and dark markings retain their pigments. |
| Backdrop | 0–2× | Scales the water gradient colors in CPU raster, Metal raster, and path tracing. |
| Turquoise | 1–2 | Blends toward brighter turquoise upper water and a deeper teal lower stop in path tracing, retaining dynamic variation. Values below one preserve the authored palette. |
| Variation | 0–1× | Scales the path-traced gradient's independent seeded blend. Zero selects the reference gradient for the current solar phase. The underlying variation keeps advancing. |
| Glow | 0–2× | Scales the compositor's glow contribution in all three techniques. |

Path-tracing light and wave controls appear when that technique is drawing.
Variation is disabled in raster. **Reset Aquarium** restores Grounded and
preserves Playback and Time of Day Override. Aquarium overrides are held by the
standalone view for the current session and resume when switching back to Aquarium.

Slider changes take effect on the next rendered frame, including while
Playback is paused. Transport edits restart path-tracing history. Backdrop,
variation, and glow edits apply in the compositor and retain that history.
Reflectance edits replace the pigment buffer and clear transport and glyph
history without rebuilding geometry or acceleration structures. Exposure and
scattering rebuild the Aquarium tracer when the adjustment is committed, as does
toggling Water optics. Scattering and Waves retain their settings while Water
optics is off and resume when it is turned back on.
The running simulation, camera, civil time and background variation continue.

Light-responsive sand pairs the original materials with ramp-glyph alternatives
and switches only their face material indices through the existing appearance
update. Geometry and acceleration structures remain intact. Changed sand material
identities reject incompatible per-cell history; other bounded histories remain
valid. Reflectance controls update both paired materials together.

Setting Turquoise above one selects additive presentation of uncovered volume
glyphs as well as blending the palette; unity selects the authored gradient and ordinary blending. Dim positive in-scattering then adds to bright water instead of cutting
dark strokes into it. Surface glyph blending, glow weighting, linear-light
composition and sRGB encoding retain their existing behavior. The gradient remains a presentation effect independent of medium transport.

The raytrace command accepts lighting, material and presentation multipliers as JSON through
`--aquarium-diagnostics`. Set `"waterOptics": false` in that object for a
matched capture with water optics bypassed. Capture-only `--aquarium-inspection` probes can also
vary RGB absorption independently, scattering, exposure, warm fish
pigment, object reflectance, key direction, and clam fill. Run `raytrace --help`
for keys and ranges. These probes construct a fresh tracer; they are not live
medium controls. In Sunlit transport inspection, decorative raster bands remain
suppressed even at zero scattering so the comparison isolates the medium.

```sh
build/asciine-render raytrace --scene aquarium --mode path-tracing --samples 4 \
  --temporal bounded --seed 7 --time-of-day 12:00 --time 7.25 \
  --glyph-style lines --cell-scale 0.5 \
  --aquarium-diagnostics '{"directional":1.6,"sky":0.6,"background":2}' \
  --out build/reef-candidate.png --diagnostics build/reef-candidate
```

```sh
make build/asciine-render
build/asciine-render --scene aquarium --backend gpu --time-of-day 12:00 \
  --times 7.25 --no-hud --out build/reef-raster.png
build/asciine-render raytrace --scene aquarium --mode path-tracing --samples 4 \
  --temporal bounded --time-of-day 12:00 --time 7.25 --out build/reef-trace.png
make check-reef
make check-raytrace
make check-visual
```

Use a fixed seed and civil time for comparisons. Follow the [visual
regression workflow](../visual-regression.md) to compare with an approved
reference or a pre-change build.
