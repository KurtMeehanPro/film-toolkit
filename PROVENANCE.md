# Source provenance

Film Toolkit v0.2.0 is distributed under GNU GPL version 3. The complete [license](LICENSE) is unchanged.

## Audio preparation and verification in v0.2.0

The audio plan, parser, media processing scripts and associated tests were developed for Film Toolkit on 2026-12-24. They reuse the v0.1.0 receipt functions in `scripts/receipts.sh`. The inherited implementation and its origins are listed below.

The toolkit invokes a separately installed FFmpeg to process existing inputs, copy compressed streams and inspect the output. It distributes no FFmpeg code, binaries or audio assets. Each new audio run records the toolkit release and FFmpeg release identifier in `prepare.time`, `mux.time` and `checks/verify.time`. The acceptance receipt covers these files. Unrecognized FFmpeg version labels are recorded as `unavailable`. The archive check requires no local version match.

## Inherited v0.1.0 components

On 2026-12-24 the following engineering components were adapted from or informed by the GPLv3 source of [Russian Nesting Dolls at 8fc988e3a506e2c273b3f77368ce270205afdc70](https://github.com/KurtMeehanPro/russian-nesting-dolls/tree/8fc988e3a506e2c273b3f77368ce270205afdc70). The attribution covers shared implementation patterns as well as direct adaptations.

| Source files in that release | Toolkit files and modifications |
| --- | --- |
| `src/renderer.mm`, `shaders/nv12.metal` | `src/film.mm` and `shaders/color.metal` adapt Metal resource handling, command completion timing, still capture and BT.709 conversion for configurable indexed batches and an application-supplied color function. |
| `scripts/build.sh` | `scripts/compiler.sh` separates host compilation from application linking. |
| `scripts/film.sh`, `scripts/export.sh`, `scripts/verify.sh` | `scripts/film.sh`, `scripts/receipts.sh` and `scripts/verify.sh` generalize protected outputs, hardware-only H.264 export and separate run-relative render and final checks. |
| `scripts/timeline.awk`, `scripts/proof.pl` | `scripts/timeline.awk` and `scripts/proof.awk` check configurable stream timing, device records and indexed draw counts. |

The cited files carry no separate file-specific copyright notices. The Free Software Foundation notice on the license text is preserved. The C++ interface, application-independent raster integration and synthetic test fixtures are project engineering work. No footage, scenes, sound files, SDKs, compiler binaries or FFmpeg binaries are distributed here.
