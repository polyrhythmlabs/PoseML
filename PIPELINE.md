# PoseML — how the pipeline works

How a camera frame becomes 33 pose landmarks, end to end. [`PLAN.md`](./PLAN.md) is the
*plan* (phases, decisions, rationale); this is the *description* of what exists today.

> This describes the original **BlazePose** pipeline, still used by PoseMLApp and PoseLabApp. The
> dance game uses the more accurate RTMPose-based `DancerTracker`: see the README.

There are really two pipelines:

- **Offline (Python)** — turns Google's BlazePose `.tflite` files into `.mlpackage` Core ML
  models, and is the numerical reference for all the glue math. Runs on your Mac, once.
- **Runtime (Swift)** — what actually executes on the phone, every frame.

The runtime pipeline is a port of the offline one. Keeping them numerically identical is
the central engineering constraint of the project, and most of the test suite exists to
enforce it.

---

## 1. Background: BlazePose is a pipeline, not a model

MediaPipe's BlazePose is two neural nets plus a substantial amount of non-neural glue:

| Stage | Model | Input | Output |
| --- | --- | --- | --- |
| Detect | `pose_detection` | 224×224 full frame | 2254 anchor boxes + keypoints |
| Landmark | `pose_landmark_full` | 256×256 crop around the person | 39 landmarks + presence |

In MediaPipe the glue lives in C++ "calculators" — anchor generation, box decoding,
non-max suppression, ROI construction, image warping, coordinate un-projection. **Core ML
contains only the neural nets.** Everything else is reimplemented here, twice (numpy and
Swift). That glue is where essentially all the bugs live, which is why the parity harness
exists.

The two nets are not run in a fixed 1:2 ratio. In steady state the detector is skipped
entirely — see [tracking](#6-detector-skip-tracking).

---

## 2. Offline: `.tflite` → `.mlpackage`

```
models/tflite/*.tflite
   │  poseml.tflite_port.parser    — read flatbuffer graph + fp16→f32 weights (LiteRT)
   ▼
   TfliteModule (torch nn.Module, NHWC-canonical, traceable)
   │  poseml.convert.to_coreml     — wrap in NCHW ImageFrontEnd, torch.jit.trace
   ▼
models/coreml/*.mlpackage          — ML Program, fp16, iOS 17+
```

Run it with `make models && make coreml`.

Rather than adapt an existing PyTorch BlazePose port, `poseml.tflite_port` is a small
generic tflite→PyTorch graph converter. Every op in these models is standard (`CONV_2D`,
`DEPTHWISE_CONV_2D`, `PAD`, `RESIZE_BILINEAR`, `DEPTH_TO_SPACE`, `LOGISTIC`, …), so
executing the parsed graph directly is both simpler and exactly faithful. Two subtleties
that were found by diffing intermediate tensors, and that you'd hit again in any re-port:

- **`DEPTH_TO_SPACE` uses DCR ordering** in TFLite, not the CRD ordering of
  `F.pixel_shuffle`. This was the detector's only structural break.
- **Resize**: TFLite `half_pixel_centers=True` ⇒ torch `align_corners=False`.

Tensors stay **NHWC** through the ported graph (matching TFLite's axis semantics);
conv/pool transpose to NCHW per op, and coremltools folds those transposes away.

### What gets baked into the Core ML graph

Two choices here matter a lot for runtime cost, because they remove per-pixel CPU work:

- **Image input.** `ct.ImageType(color_layout=RGB)` means the model takes a
  `CVPixelBuffer` directly. Normalization is baked in as `scale`/`bias`, **per role**,
  matching each MediaPipe graph's `ImageToTensorCalculator output_tensor_float_range`:
  detector **[-1, 1]** (`scale=2/255, bias=-1`), landmark **[0, 1]** (`scale=1/255`).
  Swift never touches a pixel value.
- **Heads pruned.** The landmark net's segmentation mask and heatmap outputs are dropped,
  so coremltools dead-code-eliminates them from the graph. `--all-outputs` keeps them.

Outputs are renamed for Swift: detector → `box_coords` / `box_scores`; landmark →
`landmarks` / `pose_flag` / `world_landmarks`.

> **Documented accuracy trade-off.** MediaPipe refines landmark x/y from the heatmap
> (`RefineLandmarksFromHeatmapCalculator`, kernel 7). The shipping export skips it for
> latency. The refinement *is* ported (`poseml.pipeline.landmarks.refine_from_heatmap`)
> and switches on automatically when a `heatmap` output is present, so the cost of the
> trade can be measured in Phase 5.

### Verification (`make verify`, `make coreml-verify`)

Two gates, because fp16 weights make bit-exactness impossible:

- **Torch vs tflite** — each output must satisfy
  `err(torch, ref) ≤ max(5e-3, 3 × |xnnpack − ref|)`, i.e. *match TFLite at least as well
  as TFLite matches itself*. (TFLite's own XNNPACK and reference kernels disagree by ~0.38
  on the segmentation mask, which is numerically ill-conditioned.) All 4 models pass.
- **Core ML vs tflite** — fed bit-identical inputs so input quantization isn't a confound.
  At `--precision fp32` the match is ~1e-3, proving the *graph translation* is exact; the
  shipping fp16 build then diverges by ≤~2.7 px (on the 0..256 crop scale) on adversarial
  random-noise input, which is the documented fp16 activation budget. Real frames are far
  tighter.

---

## 3. Runtime: one frame, end to end

`ios/PoseMLKit/Sources/PoseMLKit/PosePipeline.swift` drives this. It uses **`MLModel`
directly, not Vision** — a two-model tracking loop doesn't fit Vision's one-request shape,
and direct control keeps compute-unit and buffer decisions ours.

```
CVPixelBuffer (720×1280 BGRA, portrait)
   │
   ├─ tracking ROI from last frame?  ──yes──────────────────────┐   (steady state)
   │                                                            │
   no                                                           │
   │                                                            │
   ▼  PixelBufferWarp.letterbox → 224×224                       │
   detector MLModel  →  box_coords [1,2254,12], box_scores [1,2254,1]
   │                                                            │
   ▼  DetectorDecode.detect  (decode → sigmoid/threshold → weighted NMS)
   ▼  Letterbox.toSourceNorm (undo padding)                     │
   ▼  ROI.rectFromKeypoints  (kp0 = mid-hip, kp1 = scale point) │
   │                                                            │
   └──────────────────► ROIRect (cx, cy, size, rotation) ◄──────┘
                              │
                              ▼  PixelBufferWarp.extractCrop → 256×256 + crop→image affine
                              landmark MLModel → landmarks [1,195], pose_flag [1,1],
                                                 world_landmarks [1,117]
                              │
                              ├─ pose_flag < 0.5 ─► drop track, return nil (detector next frame)
                              │
                              ▼  LandmarkDecode.decode (affine un-projection)
                              PoseResult: 33 image-space landmarks + z + visibility
                                          + presence + world landmarks + ROI
                              │
                              └─ aux landmarks 33/34 ─► next frame's tracking ROI
```

### 3.1 Letterbox (detector input)

Aspect-preserving resize into a centred 224×224 square with black padding.
`Letterbox` owns the **geometry only** — one definition of the dst→src affine — so the
warp and the coordinate un-mapping cannot drift apart. Integer content size uses
round-half-to-even and floor'd pads, exactly matching the numpy reference.

### 3.2 Detector decode

`DetectorDecode` is a port of MediaPipe's `TensorsToDetectionsCalculator` +
`NonMaxSuppressionCalculator` with the pose_detection options: `num_keypoints=4`,
`x/y/w/h_scale=224`, `sigmoid_score=true`, `score_clipping_thresh=100`,
`min_score_thresh=0.5`, `reverse_output_order=true` (so the box regression is x, y, w, h).

Anchors come from `Anchors.generate` — a port of `SsdAnchorsCalculator` with
`num_layers=5`, `strides=[8,16,32,32,32]`, and the interpolated-scale anchor, yielding
exactly **2254** centres. With `fixed_anchor_size` every anchor is a unit box, so only the
(x, y) centre matters and that's all that's generated.

Two implementation notes:
- Sigmoid is monotonic, so anchors are rejected against the **raw logit** and `exp` runs
  only for the handful that survive — the 2254-anchor sweep costs almost nothing.
- NMS is **weighted** (MediaPipe's default): each kept detection is the score-weighted
  mean of its overlap cluster, not just the top box.

### 3.3 ROI construction

`ROI.rectFromAlignmentPoints` ports `AlignmentPointsRectsCalculator` +
`RectTransformationCalculator`:

```
centre   = kp0                                  (mid-hip)
box_size = 2 · ‖kp1 − kp0‖                       (kp1 = full-body scale point)
rotation = normalize(90° − atan2(−(y1−y0), x1−x0))
size     = box_size × 1.25                       (RectTransformation scale)
```

The result is a **rotated square in image pixels**. `ROI.cropAffine` turns it into the 2×3
crop→image matrix: recentre to the crop middle, scale to the ROI side, rotate, translate
to the ROI centre. That single matrix does double duty — inverted it warps the crop, and
forwards it un-projects the landmarks. They therefore cannot disagree.

### 3.4 Warping (`PixelBufferWarp`)

Both warps run on the GPU via CoreImage, with **color management disabled**
(`workingColorSpace`/`outputColorSpace` = `NSNull`) so raw pixel values pass straight
through to the models, which do their own normalization. Output buffers come from a
per-size `CVPixelBufferPool`. There is **zero per-pixel CPU work on the frame path**.

The one fiddly bit: the reference math is top-left-origin, CoreImage is bottom-left, so
the affine is conjugated with a vertical flip on each side. Out-of-source pixels composite
over black, matching MediaPipe's constant border. `WarpTests` uses gradient images to
catch a flip or transposed axis — either would blow the tolerances by two orders of
magnitude.

### 3.5 Landmark decode

`landmarks [1,195]` is **39 × (x, y, z, visibility, presence)**, where 39 = 33 body
landmarks + 6 auxiliary. x/y/z are in crop-pixel space.

- **x, y** → image pixels through the crop→image affine.
- **z** → `z · (rect.size / cropSize) / imageWidth`, i.e. MediaPipe's
  `LandmarkProjectionCalculator` convention: z is projected like the x-axis and expressed
  in image-width-normalized units, so it stays comparable across frames as the tracking
  ROI resizes.
- **visibility, presence** → sigmoid.
- **world landmarks** `[1,117]` → 33 metric (x, y, z), **de-rotated by the ROI angle**
  (`WorldLandmarkProjectionCalculator`: `x' = cos·x − sin·y`, `y' = sin·x + cos·y`,
  z unchanged), which puts them in the camera's upright frame rather than the rotated
  crop's.
- **aux landmarks 33/34** are the hip centre and full-body scale point — the landmark-space
  analogue of the detector's kp0/kp1, and the seeds for tracking.

---

## 4. Coordinate spaces

Most glue bugs are a coordinate space confusion, so it's worth being explicit. In order:

| Space | Range | Where it appears |
| --- | --- | --- |
| Source frame pixels | `[0,W]×[0,H]` | camera buffer, final landmarks, ROI rect |
| Padded-square normalized | `[0,1]²` | detector boxes and keypoints, straight out of decode |
| Source normalized | `[0,1]²` | after `Letterbox.toSourceNorm` undoes the padding |
| Crop pixels | `[0,256]²` | raw landmark model x/y |
| Metric world | metres, camera-centred | `world_landmarks`, after de-rotation |

The detector's outputs are normalized to the **padded** square, not the source image —
un-letterboxing before building the ROI is mandatory, and is the step that silently ruins
everything on non-square inputs if you forget it.

---

## 5. Threading and the frame path

The kit imposes no threading policy of its own; each app picks one to suit what it's for.
What follows is **PoseMLApp's** — see [§5.1](#51-poselabs-different-bargain) for PoseLab,
which deliberately makes the opposite trade.

- `AVCaptureVideoDataOutput` delivers BGRA buffers on a serial camera queue, rotated to
  portrait (`videoRotationAngle = 90`). The preview layer is pinned to the same angle, so
  the overlay's frame-pixel coordinates always match what's on screen.
- Inference runs **synchronously on the camera queue**. Combined with
  `alwaysDiscardsLateVideoFrames`, that *is* the frame-dropping policy: while the pipeline
  works on frame N, AVFoundation drops N+1…M, so the next callback is always the freshest
  frame. No queue builds up, no latency creeps in.
- Only the finished `OverlayState` hops to the main actor, and only when it changed — a
  no-pose frame doesn't wake the UI 60× a second.
- Core ML model loading happens off the main actor at start-up.
- `PosePipeline` is **not thread-safe** by design: it carries tracking state frame to
  frame, so it must be called from one serial queue.

Reading the model outputs is a place where it's easy to accidentally spend a millisecond.
Outputs surface as **fp16** `MLMultiArray`s with Core ML's padded strides;
`MLShapedArray<Float>(converting:)` normalizes dtype and strides in one vectorized pass.
Never index the raw backing buffer, and never per-element `NSNumber` subscript on the
frame path.

### 5.1 PoseLab's different bargain

Blocking the camera queue is fine when the only product is an overlay — a dropped frame
costs nothing you'll ever see again. It is *not* fine when you're also writing a video:
every frame the queue misses is a hole in the recording.

So PoseLab inverts it. The camera-queue delegate stays deliberately cheap — append the
buffer to the asset writer, then hand inference to a separate `inferenceQueue` with **one
frame in flight at a time**. A frame arriving while the model is busy is still encoded into
the video; it just never gets inferred. The video therefore stays a complete 30 fps while
the pose track runs at whatever rate the model can sustain, and each sample records the
presentation time of the frame it came from, which is what lets review line the two rates
back up (§7).

`alwaysDiscardsLateVideoFrames` is on in both apps, but it means different things. In
PoseMLApp it's the mechanism — it's what discards N+1…M while the pipeline works. In
PoseLab it should be nearly inert, because the delegate never blocks; a rising
`captureDrops["FrameWasLate"]` is therefore a signal that something has started blocking
the camera queue, which is exactly the regression this structure exists to prevent.

Not blocking isn't quite the same as being free of the capture layer, though. The in-flight
frame is a `CVPixelBuffer` retained across the queue hop, so for as long as the model runs,
one buffer stays checked out of the capture pool. One at a time is comfortably within a
normal pool, but it's the reason a slow model can still cost frames — as `OutOfBuffers`
rather than `FrameWasLate` (§7).

---

## 6. Detector-skip tracking

The optimization that makes this real-time: after a successful frame, aux landmarks 33/34
seed the next frame's ROI directly (MediaPipe's `pose_landmarks_to_roi`), so **steady-state
frames run only the landmark model** — one net instead of two.

The track is dropped, and the detector re-runs on the next frame, when either:
- `pose_flag < minTrackingConfidence` (0.5), or
- the crop warp fails.

One consequence worth knowing when reading test output: a detector-seeded ROI and a
landmark-seeded ROI for the *same* still frame are not identical, so the landmarks shift
slightly between frame 1 and frame 2. On a 960×1327 test image that drift is ~1% of the
ROI side (≈15 px) in the numpy reference and ≈19 px in Swift. That is model behaviour, not
a port bug — hence the integration test bounds it relative to the ROI size rather than in
absolute pixels.

---

## 7. Parity: how the Swift port is kept honest

PLAN.md names pre/post-processing mismatch as risk #1, and the mitigation is to diff
**every stage** against the numpy reference, not just the end result.

```
make fixtures   # numpy reference → seeded input/expected JSON, committed
make ios-test   # swift test replays them against the Swift port
```

`poseml.pipeline.export_fixtures` feeds deterministic seeded inputs through the reference
and records input→expected pairs for anchors, detector decode + weighted NMS, ROI
rect/affine/projection, landmark decode, letterbox geometry, and sigmoid. The fixtures are
committed, so `swift test` needs no Python and no model files.

On top of that:
- **`WarpTests`** — pixel-level checks of the CoreImage warps (colour pass-through, black
  padding, gradient-based orientation).
- **`PipelineIntegrationTests`** — loads the real `.mlpackage`s and runs the full frame
  path; includes a landmark-model I/O contract check (tensor sizes, fp16 conversion,
  finite decode) that runs without needing a photo of a person.

**If you change `poseml.pipeline`, rerun `make fixtures && make ios-test`.** That is the
whole discipline.

### On-device verification: PoseLab

The fixtures prove the Swift port reproduces the reference on *synthetic* input, and
`POSEML_TEST_IMAGE` extends that to one still photo. Neither tells you how the pipeline
behaves on a moving subject, which is where tracking, misses and jitter actually show up.
That's what **`ios/PoseLabApp`** is for: it records a take while inference runs live, keeps
every pose the pipeline produced (one sample per *inferred* frame, stamped with the source
frame's presentation time), then lets you step through frame by frame with the skeleton drawn
over the recorded video — plus the ROI the landmark model was given, behind a toggle, and a
jump straight to the next frame the pipeline missed.

Two properties make it a real check rather than a demo:
- Landmarks are stored in **video pixels** — the recorded frames and the frames the pipeline
  saw are the same pixels, so the review overlay can't hide a re-projection bug of its own.
- The scrubber indexes **pose samples, not video frames**, so a gap in the skeleton is a
  genuine model miss rather than a rendering artifact.

Takes land in `Documents/Takes/<uuid>/` (`video.mov`, `take.json`, `summary.json`,
`thumbnail.jpg`) and are browsable in Files.app / Finder. Alongside the samples,
`take.json` records the model names, ROI scale, tracking threshold, compute units and
camera position, so a result can be tied back to the build and configuration that produced
it. Its `worldLandmarks` are metric and camera-centred — i.e. already de-rotated per §3.5.

When a take looks wrong, **check the two drop counters first** — they rule the recording in
or out before you start reading landmarks. They count different stages and neither implies
the other:

- **`droppedFrames`** — frames the asset writer refused. The encoder fell behind.
- **`captureDrops`** — frames AVFoundation discarded before delivery, keyed by its reason
  string. These never reach the writer, so they're invisible to `droppedFrames`.

Only both being zero means the recording is clean. Two of the reason strings can implicate
inference, by different mechanisms, and they are worth telling apart:

- **`FrameWasLate`** — something started blocking the camera queue. The delegate appends to
  the writer and dispatches inference away precisely so it never blocks; if that stops
  holding, this is where it surfaces.
- **`OutOfBuffers`** — the capture pool ran dry. PoseLab holds exactly one `CVPixelBuffer`
  checked out at a time, for the frame currently in flight, so a slow enough model keeps a
  pool slot occupied without ever blocking anything. Nothing is late; there is simply no
  buffer free.

The distinction matters because the fixes diverge: `FrameWasLate` means work crept back onto
the camera queue, `OutOfBuffers` means inference is holding a buffer too long relative to
the pool depth. Reading the second as the first sends you auditing a queue that is behaving
exactly as designed.

### Current verification status

| Check | Status |
| --- | --- |
| `make verify` — torch vs tflite, 4 models | pass |
| `make coreml-verify` — Core ML vs tflite, fp32 + fp16 | pass |
| `make test` — numpy pipeline unit tests (17) | pass |
| `make ios-test` — Swift vs numpy fixtures + model smoke (16) | pass |
| `make ios-build` / `make lab-build` — simulator builds, models bundled as `.mlmodelc` | pass |
| End-to-end on a real photo, Python (`make pose`) | correct 33-landmark overlay |
| End-to-end on a real photo, Swift (`POSEML_TEST_IMAGE=…`) | pass; matches the numpy reference to ~5 px on a 1327 px-tall image |
| Live on-device run | **not yet done** — PoseLab is the harness for it |

The ~5 px Swift↔numpy difference on a real photo comes from two documented sources: fp16
activation rounding, and the fact that the GPU letterbox (CoreImage bilinear) and the
reference (`cv2.INTER_LINEAR`) resample a ~6× downscale differently. Both are within the
Phase 2 budget.

---

## 8. Running it

```bash
make setup                      # uv sync
make models                     # download BlazePose .tflite
make coreml                     # export both .mlpackage models   ← required before iOS
make pose IMG=person.jpg        # Python end-to-end → overlay PNG

make fixtures                   # regenerate Swift parity fixtures
make ios-test                   # swift test
POSEML_TEST_IMAGE=/path/person.jpg make ios-test   # + real end-to-end check
make ios-gen                    # regenerate ios/PoseML.xcodeproj (brew install xcodegen)
make ios-build                  # compile-check PoseMLApp for the simulator
make lab-build                  # compile-check PoseLabApp
```

To run on a device: `make coreml && make ios-gen`, open `ios/PoseML.xcodeproj`, set a
signing team on the PoseMLApp target, build and run. The `.mlpackage`s are compiled into
the bundle as `.mlmodelc` by Xcode.

The HUD shows latency, smoothed fps, `pose_flag`, and a dot that is **green on the tracking
fast path** (landmark model only) and **orange when the detector ran**. In a steady shot of
a person it should be green nearly always; constant orange means tracking is failing.

---

## 9. Known trade-offs and things not done yet

- **Heatmap refinement is off** — pruned for latency; the accuracy delta is measurable via
  `--all-outputs` (Phase 5).
- **No landmark smoothing.** MediaPipe applies OneEuro/velocity filters; if the overlay
  jitters on device, that's the fix (Phase 5).
- **Tracking state survives a stop/start.** Coming back from the background can reuse a
  stale ROI for one frame; the `pose_flag` gate clears it on the next. `PosePipeline.reset()`
  exists if you want to force it.
- **Single person only.** The pipeline takes the highest-scoring detection. Weighted NMS
  keeps disjoint clusters, so multi-person is a decode-side extension, not a re-architecture.
- **Letterbox downscaling is plain bilinear** over a ~6× reduction, which aliases. It
  matches MediaPipe's GPU path, but Lanczos or mipmapped sampling is worth measuring if
  detector recall on small/distant subjects disappoints.
- **PoseLab holds the in-flight capture buffer** for the duration of the model run (§5.1).
  One at a time is comfortably within a normal pool, so this is a mechanism rather than an
  expected failure — but if a device run reports `captureDrops["OutOfBuffers"]`, the cheap
  fix is copying the pixel buffer before dispatching to the inference queue, trading a
  memcpy for returning the pool slot immediately.
- **ANE placement is unconfirmed.** The models are fp16 ML Programs built for it, but
  nothing has been checked with Instruments yet — that's the first task of Phase 5, along
  with the latency table for lite/full/heavy.

## 10. File map

| Path | Role |
| --- | --- |
| `python/poseml/tflite_port/` | flatbuffer parser + traceable `nn.Module` |
| `python/poseml/convert/` | model download, I/O inspection, Core ML conversion |
| `python/poseml/verify/` | torch↔tflite and Core ML↔tflite parity gates |
| `python/poseml/pipeline/` | **the numpy reference** for all glue math + fixture export |
| `ios/PoseMLKit/Sources/` | the Swift port: anchors, decode, ROI, warp, `PosePipeline` |
| `ios/PoseMLKit/Tests/` | fixture parity, warp pixel tests, model integration |
| `ios/PoseMLApp/Sources/` | SwiftUI camera app: capture, overlay, HUD |
| `ios/PoseLabApp/Sources/` | record/review harness — see §7 |
| `ios/project.yml` | xcodegen spec — the `.xcodeproj` is generated and disposable |

Both apps link the same `PoseMLKit`; neither owns any pipeline math.
