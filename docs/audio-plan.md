# Audio processing contract (v0.2.0)
The application supplies authorized existing audio assets and a verified silent H.264 MP4. The toolkit does not generate music, effects or dialogue; it prepares, aligns and muxes supplied audio without re-encoding picture. Never overwrite an approved take.

From the application repository root, use `scripts/audio.sh preflight RUN PLAN`, then `prepare`, `mux`, `verify` independently with the same RUN and PLAN. Reserve a fresh ignored `data/output/RUN`. From inside the archived run, `scripts/audio.sh check-accepted` verifies portable run-relative receipts.

PLAN is UTF-8 tab-separated text (no quoting, eval, shell expansion, comments or duplicate keys). Accept these unique records:
- `version<TAB>1`
- `video<TAB>relative path under application data/<...><TAB>SHA-256`
- `receipt<TAB>relative path to approved video acceptance receipt<TAB>SHA-256`
- `duration_samples<TAB>integer total 48 kHz samples per channel`
- `silence<TAB>allow|reject`
- `track<TAB>relative path under application data/<...><TAB>SHA-256<TAB>source_start_sample<TAB>length_samples<TAB>timeline_offset_samples<TAB>gain_db` (1–4 records; sample units after 48 kHz stereo conversion; bounded finite gain; no implicit looping)
- `padding<TAB>allow|reject` (if allow, silence fills uncovered timeline samples; no implicit padding)

All paths must be existing regular files under application data, no traversal/symlink; preserve spaces. Validate source video against approved receipt and byte hash, continuous timeline, single silent video stream; verify exact duration against sample count. Source audio WAV/PCM or ALAC, convert to stereo 48 kHz; validate bounds, apply explicit gain and align/mix sample-accurate with clipping rejection. Output prepared lossless ALAC and new MP4 with copied H.264 video and ALAC audio. Prove video payload/PTS and decoded frame identity, audio decoded hash and sample count, exact timeline, preserved color metadata, original source/evidence unchanged. Reject unsafe or occupied output; portable receipts relative to archived output, no creative source or private absolute paths in tracked toolkit. Store input identifiers/hashes and timing evidence. Use only synthetic metadata/silence-only fixtures for automated tests; no generated music or soundtrack assets.
