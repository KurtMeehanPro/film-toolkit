# Film Toolkit

Version 0.2.0 adds sample-based audio preparation and guide muxing. The toolkit also provides an Apple silicon Metal renderer and a hardware-only H.264 export and verification path. Applications supply their own C++ data and Metal shaders.

## Host build

Use macOS on Apple silicon with the Command Line Tools SDK, upstream LLVM 23.1.4 with lld, Git, Bash and the system shasum and awk tools. Set `LLVM_BIN` to the absolute directory containing `clang++` and `ld64.lld`. Override `SDKROOT` for another Mac SDK location. LTO is disabled.

```bash
git clone https://github.com/KurtMeehanPro/film-toolkit.git
cd film-toolkit
# For a pinned application, check out its exact reviewed commit here.
export FILM_TOOLKIT="$PWD"
export LLVM_BIN="/absolute/path/to/llvm/bin"
/bin/bash tests/host.sh
```

This builds `build/film.o` and runs host-only tests with synthetic records under `data/tmp`. No GPU or codec session starts. The toolkit has no built-in scene. Rendering requires a visible unified-memory Metal device. Export requires FFmpeg with h264_videotoolbox, MP4 and framecrc support. No FFprobe dependency.

## Application contract

Use a clean checkout at a recorded commit. In a Bash build script run from the application root, enable `set -euo pipefail`, source `"$FILM_TOOLKIT/scripts/compiler.sh"`, then link your C++17 adapter with the resulting object. For example,

```bash
source "$FILM_TOOLKIT/scripts/compiler.sh"
"${cc[@]}" src/main.cpp "$stage/film.o" "${link[@]}" -o build/film
shasum -a 256 build/film src/main.cpp shaders/main.metal >build/products.sha256
```

Include all application sources, shader inputs and dependency lock in the build manifest. The sample assumes a fresh build destination. The driver calls `build/film check RUN COLOR_PATH SETTINGS` for host checks and `build/film render RUN COLOR_PATH SETTINGS` for production. Validate the supplied run name and settings in both modes. Settings is one space-separated argument containing movie filename, WxH, fps, frame count, samples, comma-separated instance counts, comma-separated still indices and audio policy.

Construct a `film_toolkit::Job` using [film.hpp](include/film_toolkit/film.hpp). Keep arrays alive during the call. Append a newline and the text at `COLOR_PATH` to the application's Metal source. Use `validate(job,run)` for check and `render(job,run)` for render. Keep stdout for the render evidence. Stop on exceptions.

- Supply indexed triangle batches using `batch` with 32-bit indices and a contiguous array of uniform records, one per frame up to 4096 bytes each. Vertex slots 0, 1, 2 hold the frame record, vertices and instances. Each batch emits one instanced draw per frame.
- Provide `meshVertex` and `meshFragment` with reversed depth (greater, clear zero). Optional `backgroundVertex` and `backgroundFragment` draw a fullscreen triangle first. Color is linear RGBA16Float with 1, 2 or 4 samples.
- Optional `prepareColor` runs once per 4×4 tile with full-resolution input and quarter-size output textures at 0 and 1. Both dimensions must then be multiples of four. Define `FT_CUSTOM_COLOR` and implement `filmColor` with the signature in [color.metal](shaders/color.metal) to return display-linear RGB in [0,1]. Default conversion clamps the resolved color.
- Metal produces centered limited-range BT.709 NV12 and display-ready sRGB RGBA for PNG capture. Host code writes files, compresses stills and checks completion timestamps. There is no CPU renderer.

## Stages and receipts

From the application root, pass the same arguments to each stage. This example reserves `data/output/sample-02` only at render time.

```bash
args=(sample-02 sample.mp4 640 360 25 50 2 3,1 0,24,49 silent)
/bin/bash "$FILM_TOOLKIT/scripts/film.sh" preflight "${args[@]}"
# Run the next stages separately when ready for device execution.
/bin/bash "$FILM_TOOLKIT/scripts/film.sh" render "${args[@]}"
/bin/bash "$FILM_TOOLKIT/scripts/film.sh" encode "${args[@]}"
/bin/bash "$FILM_TOOLKIT/scripts/film.sh" verify "${args[@]}"
```

Choose a fresh alphanumeric run and movie stem (also allowing underscores and hyphens after the first character). Use even dimensions up to 8192 per axis, 1–240 integer fps, 1–999999 frames and one or more strictly increasing zero-based still indices. Actual device and encoder limits apply. For multi-frame motion verification, at least two decoded CRCs must differ. The disk check budgets two raw streams plus RGBA stills and 384 MiB. Raw bytes equal width × height × frames × 3/2.

Audio policy `silent` excludes audio. For `copy-alac` put an existing exact-duration 48 kHz ALAC track in `audio.m4a` in the reserved run after render. Only its first audio track is copied. No sound is generated. The hardware encoder uses Q90, `-allow_sw 0 -require_sw 0` and no automatic pixel conversion. Verification checks the encoder log, packet timestamps, color tags, decoded frame sizes, full timeline and audio policy. Device or encoder failure stops the stage. Preserve failed runs for diagnosis. No stage overwrites an existing take or switches to software encoding.

Run receipts list paths relative to the run directory. After relocation, even without an application checkout, run the following from inside the archived take with the original arguments.

```bash
/bin/bash "$FILM_TOOLKIT/scripts/film.sh" check-accepted "${args[@]}"
shasum -a 256 -c checks/verified.sha256
/bin/bash "$FILM_TOOLKIT/scripts/film.sh" check-render "${args[@]}"
```

Keep the movie, PNGs, settings, manifests, logs, timings and checks. The final receipt hashes the render receipt as a file without following its entries. Removing `frames.nv12` leaves final verification valid. Render checks and further encoding require the original raw file. The toolkit never rebuilds a receipt during a check. The build manifest is retained as evidence and only checked against application files during production. Receipts detect changes against a trusted copy, without authenticating the author.

## Add authorized audio to an accepted silent movie

Run these commands from the application root with an existing silent H.264 MP4 and one to four authorized PCM WAV or ALAC assets. Use the [tab-separated plan](docs/audio-plan.md). Keep the plan and inputs under `data/`. For an accepted movie in a run directory, use the SHA-256 receipt beside the movie or in the run's `checks/` directory. One entry must identify that exact movie relative to the run root. Supply the trusted SHA-256 of the receipt and each input in the plan. Unrelated receipt paths are never followed.

```bash
driver="$FILM_TOOLKIT/scripts/audio.sh"
plan="data/inputs/guide.tsv"
/bin/bash "$driver" preflight guide-01 "$plan"
/bin/bash "$driver" prepare guide-01 "$plan"
/bin/bash "$driver" mux guide-01 "$plan"
/bin/bash "$driver" verify guide-01 "$plan"
```

Proceed only after each stage succeeds. Preflight checks the approved video, input hashes, source bounds, coverage, mix and capacity. Prepare repeats the checks and reserves a fresh `data/output/guide-01`. The stages use the existing FFmpeg installation with the ALAC encoder, framehash, hash, showinfo and audio filters. No GPU or hardware video encoder is required for this workflow.

- Trimming, offsets and duration use samples per channel after conversion to stereo 48 kHz. Offsets are zero-based. Gain is in dB. Overlapping tracks sum with no automatic normalization. Uncovered intervals require explicit padding permission. No loops or synthesized sounds are added.
- The mix must be finite and peak below 0 dBFS. Lower the specified gains if needed. The silence policy applies to the combined mix and its decoded 24-bit ALAC track. `prepared.m4a` is that track. `guide.mp4` copies the original H.264 and the prepared ALAC streams. No picture is re-encoded.
- Verification checks stream counts and codecs, continuous packet and decoded timelines from zero, exact sample count, packet SHA-256 including presentation timestamps, decoded video frames and color metadata, and the SHA-256 of decoded stereo signed 32-bit PCM. Input hashes are checked again. `inputs.tsv`, stage timings and `checks/identity.log` preserve provenance and results.
- Keep the entire run, including the prepared track and evidence. A failed stage leaves its files for diagnosis. Choose a fresh name before another attempt. Keep the accepted receipt trusted separately.

From inside the complete run, even after relocation and without original inputs, check the fixed list of run-relative files with either command.

```bash
/bin/bash "$FILM_TOOLKIT/scripts/audio.sh" check-accepted
shasum -a 256 -c checks/verified.sha256
```

See [provenance](PROVENANCE.md) and the [GPLv3 license](LICENSE).
