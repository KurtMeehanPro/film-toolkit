# Source provenance

Film Toolkit v0.1.0 is distributed under GNU GPL version 3. The complete [license](LICENSE) is unchanged.

On 2026-12-24 the following engineering components were adapted from or informed by the GPLv3 source of [Russian Nesting Dolls at 8fc988e3a506e2c273b3f77368ce270205afdc70](https://github.com/KurtMeehanPro/russian-nesting-dolls/tree/8fc988e3a506e2c273b3f77368ce270205afdc70). The attribution covers shared implementation patterns as well as direct adaptations.

| Source files in that release | Toolkit files and modifications |
| --- | --- |
| `src/renderer.mm`, `shaders/nv12.metal` | `src/film.mm` and `shaders/color.metal` adapt Metal resource handling, command completion timing, still capture and BT.709 conversion for configurable indexed batches and an application-supplied color function. |
| `scripts/build.sh` | `scripts/compiler.sh` separates host compilation from application linking. |
| `scripts/film.sh`, `scripts/export.sh`, `scripts/verify.sh` | `scripts/film.sh`, `scripts/receipts.sh` and `scripts/verify.sh` generalize protected outputs, hardware-only H.264 export and separate run-relative render and final checks. |
| `scripts/timeline.awk`, `scripts/proof.pl` | `scripts/timeline.awk` and `scripts/proof.awk` check configurable stream timing, device records and indexed draw counts. |

The cited files carry no separate file-specific copyright notices. The Free Software Foundation notice on the license text is preserved. The C++ interface, application-independent raster integration and synthetic test fixtures are project engineering work. No footage, scenes, sound files, SDKs, compiler binaries or FFmpeg binaries are distributed here.
