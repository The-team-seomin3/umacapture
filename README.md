<div align="center"><img src="logo.png" width="400" alt="umacapture_logo"/></div>

# umacapture

<div align="center">

[![License](https://img.shields.io/github/license/The-team-seomin3/umacapture)](LICENSE)
![platform](https://img.shields.io/badge/platform-Windows-blue)

</div>

umacapture is a software that extracts in-game information from the game [ウマ娘](https://umamusume.jp/) using only image recognition.
This software is designed not to interfere with the game client or server and is not intended to violate the terms of use.

This fork starts the Windows application UI in Korean, with Japanese resources retained.
The built-in game recognizer remains Japanese. The optional
[Korean-factor Windows variant](docs/windows-ocr-variants.md) connects local Korean
OCR, explicit pixel review and safe export after the ordinary three-tab capture.
The [offline OCR and reviewed JSON export](tool/kr_factor_ocr/README.md) verifies
factors. Copied non-factor values remain unverified.
After [registering a completed KR review](tool/kr_factor_ocr/README.md#register-a-reviewed-factor-result-for-hall-of-fame-management),
the KR Hall of Fame grid uses the reviewed factors for display, filtering,
sorting, scripts and grid CSV. Records without a compatible registration
show labeled native values. Registration preserves the original capture.
The [private Python handoff](tool/kr_capture_handoff/README.md) resumes reviewed KR batches
and packages representative evidence for Evaluator. It can additionally
[check private KR load receipts](tool/kr_capture_handoff/README.md#representative-load-receipts)
against the registered installation before packaging.
[Resolve the designated SID mapping](tool/kr_capture_handoff/README.md#resolve-a-designated-mapping-for-scout-and-evaluator)
from the public catalog for Scout and Evaluator using the private batch pins.
The [certified handoff finalization procedure](tool/kr_capture_handoff/README.md#supplier-field-verification-and-receiver-check)
binds pixel-reviewed training values to the exact batch without rewriting records
and checks the detached certificate before recording certified upload intent.
Automatic Korean factor OCR currently has low recognition accuracy. AI models are
being used to supplement recognition while this workflow is being refined.
The automatic OCR diagnostic pass covered **14 captures** and **1,234 factor rows**,
with **255 unresolved OCR cases**. Subsequent source-pixel review resolved the saved
corpus, and all 14 KR records were exported and reader-verified; see the
[verification and delivery status](docs/implementation-status.md#current-workflow).
New inputs still require verification or explicit confirmation before final export.
See [implementation status and remaining acceptance](docs/implementation-status.md)
for delivery and validation details.


## System requirements

The Windows build imposes no CPU requirement beyond the x86-64 baseline. No `/arch:` switch appears anywhere in
this repository's build files, so every first-party translation unit is compiled for MSVC's default x64 baseline,
and the bundled native libraries select wider instruction sets at run time rather than requiring them: the shipped
`opencv_world4130.dll` records `Baseline: SSE SSE2 SSE3`, with SSE4.1 / SSE4.2 / AVX / AVX2 / AVX-512 built as
runtime-dispatched code paths, and ONNX Runtime likewise chooses its kernels from a CPU-feature probe.

The web build is the stricter of the two. The recognition core is compiled with WebAssembly SIMD (`-msimd128`) and
pthreads, and ONNX Runtime is loaded as its SIMD + threaded build, so the browser must support both WebAssembly
SIMD and `SharedArrayBuffer`. Browsers gate `SharedArrayBuffer` behind cross-origin isolation, so the page has to
be served with `COOP: same-origin` and `COEP: require-corp`; without it the worker refuses the session rather than
falling back to a slower path.


## Docs

| Need | Start here |
| --- | --- |
| Current delivery, evidence and remaining work | [Implementation status](docs/implementation-status.md) |
| Korean application UI and its validation | [Korean localization](docs/korean-ui-localization.md) |
| KR app paths, factor review/export and Hall of Fame campaign, race strategy, score, stat and green skill correction | [Korean factor application workflow](docs/kr-factor-app.md) |
| Japanese and Korean-factor app builds | [Two Windows OCR variants](docs/windows-ocr-variants.md) |
| Windows local delivery | [Install-free build and verification](docs/windows-portable.md), [#15 integration validation](docs/validation/windows-isolation-integration-2026-10-31.md) |
| Approved factor workflow, contracts and task entrypoints | [AGENTS.md](AGENTS.md) |
| Native capture/recognition architecture | [Native backend overview](docs/native-recognition-backend.md) |
| Reporting/update isolation and permitted module traffic | [Fork network policy](docs/fork-network-policy.md) |

The status page links the OCR implementation and validation results and Windows delivery work.
The optional OCR tool is included in this source change; packaging instructions and
validation records are available through the delivery links above.


## Support and upstream

Fork issues: [The-team-seomin3/umacapture](https://github.com/The-team-seomin3/umacapture/issues).

This fork derives from [umasagashi/umacapture](https://github.com/umasagashi/umacapture).
Upstream attribution and MIT notices are retained.

Reporting and application updates are disabled; their existing controls remain
crossed out and locked. See [fork network policy](docs/fork-network-policy.md)
for permitted module downloads and validation limits.

## Licence

MIT License
