# PoseML

An extremely optimized on-device pose detector for iOS. First milestone: port MediaPipe
**BlazePose** to **CoreML** and run it on the Apple Neural Engine. **Performance/latency is the
overriding priority** — see [`PLAN.md`](./PLAN.md).

📖 **[`PIPELINE.md`](./PIPELINE.md) — how the whole thing works** (offline conversion, the
per-frame runtime path, coordinate spaces, the parity harness). Start there.

## Toolchain (Python, conversion side)

Fully self-contained via [`uv`](https://docs.astral.sh/uv/) — pinned to Python 3.11, project-local
`.venv`, locked deps in `uv.lock`.

```bash
make setup     # uv sync — create/sync the venv (all dependency groups)
make models    # download official BlazePose .tflite models -> models/tflite/
make inspect   # dump each model's I/O contract -> models/tflite/io_contract.json
make verify    # parity test: PyTorch port vs every .tflite reference
make coreml        # convert detector + landmark(full) -> models/coreml/*.mlpackage (fp16, ANE)
make coreml-verify # Core ML vs tflite parity (fp16 budget + strict fp32 fidelity)
make pose IMG=person.jpg  # end-to-end: image -> detector -> ROI -> landmark -> overlay PNG
make lint      # ruff
```

## iOS (Phase 4)

- **`ios/PoseMLKit`** — Swift package: the on-device pipeline (anchors, detector decode +
  weighted NMS, ROI affine, landmark un-projection, GPU letterbox/crop) and `PosePipeline`,
  the two-stage `MLModel` driver with detector-skip tracking.
- **`ios/PoseMLApp`** — minimal SwiftUI camera app with a live skeleton overlay + latency HUD.
- **`ios/PoseLabApp`** — the record/review harness. See [PoseLab](#poselab-recordreview-app).

```bash
make fixtures  # regenerate numpy-reference JSON fixtures for the Swift parity tests
make ios-test  # swift test — Swift port vs numpy fixtures (+ real-model smoke test on macOS)
make ios-gen   # regenerate ios/PoseML.xcodeproj from ios/project.yml (brew install xcodegen)
make ios-build # compile-check PoseMLApp for the iOS simulator (run `make coreml` first)
make lab-build # compile-check PoseLabApp
```

To run on a device: `make coreml && make ios-gen`, open `ios/PoseML.xcodeproj`, set your
signing team on the app target you want, pick its scheme, build & run. The Swift pipeline is
fixture-tested against the numpy reference stage-by-stage — if you change `poseml.pipeline`,
rerun `make fixtures && make ios-test`.

## PoseLab (record/review app)

`PoseMLApp` answers "is the pipeline running?". **PoseLab** answers "is it *right*?" — record
a dancer, keep every pose the pipeline produced, then step through the take frame by frame
and judge each one.

**Record.** Inference runs live on the capture stream while the video is written in parallel.
The two run at different rates on purpose: every camera frame is encoded into the video, and
a frame goes to the model only if the previous one has finished, so the recording stays a
smooth 30 fps and the pose track is as dense as the model can manage. Each sample stores the
presentation time of the frame it came from, which is what lets review line the two rates
back up. Landmarks are in video pixels — the recorded frames and the frames the pipeline saw
are the same pixels — so the review overlay is a real check on accuracy rather than a
re-projection that could hide its own bug.

**Review.** The scrubber indexes *pose samples*, not video frames: every position on it is a
frame the model actually saw, so a gap in the skeleton is a genuine miss. Step frame by
frame, jump straight to the next miss, toggle the ROI the landmark model was given, and read
per-frame confidence / detector-vs-track / inference time. "Export this frame" renders the
still plus its skeleton to a full-resolution PNG.

**Getting takes off the phone.** Each take is a directory under `Documents/Takes/<uuid>/`:

```
video.mov     H.264 (chosen so OpenCV/ffmpeg on the Python side read it without argument)
take.json     schema v1: summary, video info, pipeline config, one sample per inferred frame
              (video info carries two drop counters — see PIPELINE.md §7 before trusting a take)
summary.json  the light index the take list reads
thumbnail.jpg
```

The app sets `UIFileSharingEnabled`, so the takes are browsable in Files.app and in Finder
when the phone is plugged in — drag a take onto a Mac, no code involved. The share sheet
(video + JSON, or a single rendered frame) is the other path.

Landmark coordinates in `take.json` are video pixels; `worldLandmarks` are metric and
camera-centered. `pipeline` records the model names, ROI scale and tracking threshold the
take was captured with, so a result can be tied back to the build that produced it.

The tflite→PyTorch port lives in `poseml.tflite_port` — `build("models/tflite/pose_landmark_full.tflite")`
returns a traceable `nn.Module` numerically equivalent to the .tflite (no separate checkpoint).

Dependency groups (in `pyproject.toml`):
- **core** — `coremltools`, `torch`, `numpy`, `opencv`, `pillow` (port + convert)
- **reference** — `ai-edge-litert` (run original `.tflite` for parity checks only)
- **inspect** — `netron`
- **dev** — `ruff`, `pytest`

## Layout

```
models/{tflite,pytorch,coreml}/   model binaries (not committed; reproduced via make)
python/poseml/{convert,verify,pipeline}/  conversion toolchain (importable as `poseml`)
ios/PoseMLKit/                    the on-device pipeline (Swift package, shared)
ios/PoseMLApp/                    minimal live-demo app
ios/PoseLabApp/                   record/review harness
PLAN.md                           full implementation plan
```

## Status
- **Phase 0 (env + assets + I/O contract): done.** See `models/tflite/io_contract.json`.
- **Phase 1 (PyTorch parity): done.** Generic tflite→PyTorch port; all 4 models pass `make verify`.
- **Phase 2 (CoreML conversion): done.** `make coreml` → fp16 ML Programs with a `CVPixelBuffer`
  image input (per-role normalization baked in: detector `[-1,1]`, landmark `[0,1]`),
  Swift-friendly output names, mask+heatmap pruned (a documented accuracy trade — see PLAN.md).
  `make coreml-verify` passes (fp32 conversion exact to ~1e-3; fp16 within the documented budget).
- **Phase 3 (pre/post-processing): done (numpy reference).** `poseml.pipeline` — SSD anchors,
  detector decode + weighted NMS, ROI affine crop, landmark un-projection. Unit-tested + validated
  end-to-end (`make pose IMG=...` draws a correct 33-landmark overlay). The spec for the Swift port.
- **Phase 4 (iOS integration): code-complete, validated on a real image.** `ios/PoseMLKit`
  (Swift pipeline port, fixture-tested against the numpy reference; two-stage `MLModel`
  driver with detector-skip tracking) + `ios/PoseMLApp` (SwiftUI camera app, live skeleton
  overlay). Simulator build green with both models bundled as `.mlmodelc`; the Swift port
  reproduces the numpy reference end-to-end on a real photo to ~5 px on a 1327 px image
  (fp16 + resampling budget). Awaiting an on-device visual check.
- **PoseLab (record/review harness): code-complete.** `ios/PoseLabApp` — live capture with
  parallel recording, per-frame pose persistence, frame-accurate review scrubber, Files.app
  + share-sheet export. Simulator build green and the review overlay's coordinate mapping is
  verified against a synthetic take; recording itself needs a device (no simulator camera).
- Next: Phase 5 — on-device benchmarking & optimization (ANE placement, quantization, variants).
