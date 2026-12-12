# Japanese and Korean-factor Windows variants

Issue [#30](https://github.com/The-team-seomin3/umacapture/issues/30) adds a
factor-first Korean application alongside the existing Japanese recognizer.
Both use the ordinary complete three-tab, owner-operated capture. The Korean
application additionally orchestrates local Korean factor candidates, explicit
pixel/coverage review and safe full-shape `record-kr.json` export. Copied
non-factor values remain unverified for Korean accuracy.

## Local builds

Use the Flutter version in `.fvmrc` at `.fvm/flutter_sdk`, provisioned MSVC,
CMake, the existing native dependencies documented in [Windows portable
builds](windows-portable.md), and a JDK with JNI headers. Set `JAVA_HOME` for
this shell to the already installed JDK; no global environment change is needed.
Run `flutter pub get` with the pinned SDK before packaging.

```powershell
.fvm/flutter_sdk/bin/flutter.bat pub get
./tool/build_ocr_apps.ps1 -OutputDirectory C:/private/new-ocr-app-build
```

The destination must not exist. Failed or partial builds are retained. The
script builds KR and creates a `kr/` package with a build log, source file
hashes and a package manifest. The bundle is local and excludes private
capture/master files. Configure an
existing local Python runtime with the pinned OCR dependencies, local Korean
ONNX model and pinned normalized master/module in the KR workflow. Packaging
includes the Python adapter source; it does not install Python or download
models. For campaign correction, the KR package also needs `tool/kr_campaign_ocr/`
including `kr_campaign.py`, `strategy.py` and `scenario_aliases.v1.json`, and the shared factor OCR helpers.
The score and five-stat reader is packaged in `tool/kr_numeric_ocr/kr_numeric.py` and uses the same Python runtime and Korean OCR model. The [Green Skills reader](../tool/kr_green_skill_ocr/README.md) is packaged in `tool/kr_green_skill_ocr/read_green_skills.py` and also requires the configured raw Korean master and its SHA-256.
Configure a separate raw KR game master and pin in **전당 기록 보정**.
See the [campaign settings](kr-factor-app.md#hall-of-fame-campaign-correction)
and the [factor producer runtime and review contract](../tool/kr_factor_ocr/README.md).

For a compile without packaging, select the variant explicitly:

```powershell
.fvm/flutter_sdk/bin/flutter.bat build windows --release --no-pub --dart-define=UMACAPTURE_VARIANT=jp
.fvm/flutter_sdk/bin/flutter.bat build windows --release --no-pub --dart-define=UMACAPTURE_VARIANT=kr
```

Flutter reuses the release tree. Copy the complete output before switching
variants. The KR packaging script excludes stale JP executables and symbols
from a reused release tree.
JP keeps `umacapture.exe` and window `umacapture`. KR uses `umacapture_kr.exe` and
window `umacapture (Korean Factor OCR)`. Native identity follows the same Dart
define as the UI, not a separate environment switch.

## Deliver the Windows KR app to the owner

For preflight, advance preparation and isolated package verification, see the
[Windows KR Hall of Fame preparation runbook](windows-kr-prepare.md).

Keep each verified Windows KR package in its own local build directory. The
owner launches `.release/umacapture_kr.exe` in the primary checkout. On this
Windows host, `.release` is a **directory symbolic link** to the selected
package's `kr/` directory. Keep both the active and previous packages available.

1. Build into a fresh output directory. Check the source revision, complete file
   inventory and SHA-256 hashes against the build manifest. Create a temporary
   sibling link to the package and verify the target, executable and bundled
   tools through that link. If verification fails, leave the current delivery in place.
2. With the app closed, rename the current delivery aside, then rename the
   verified link to `.release`. On first migration from a real directory, first
   compare its full inventory and hashes with the retained previous package.
   Stop if it contains other files. On first delivery there is no previous entry.
3. Set the saved KR workflow adapter once to the absolute path to
   `.release/tool/kr_factor_ocr/kr_factor_app.py` in the primary checkout.
   A saved version-specific adapter overrides the executable-relative default.
   Back up the settings before changing this field. Verify the launch path and
   that the configured Python resolves the adapter, OCR module and exporter
   through the stable path to the selected package.
4. If the switch or verification fails, remove only the new link, restore the
   previous entry to `.release` and restore any settings changed during the
   switch. After success, unlink the superseded link without traversing it.
   Remove a superseded physical copy only after verifying it matches the
   retained package. Future deliveries switch the link with the app closed.

### Coordinate a KR recognizer module change

When Windows Build Team performs an authorized KR recognizer module installation
or replacement, it coordinates the change window with Capture Data Team before
starting and reports successful completion on the relevant work issue. Capture
Data Team records the installed recognizer version from `version_info.json` and
the SHA-256 of both `character_card_info.json` and `character/prediction.onnx`
in a private installation baseline before the next capture. Record a new baseline
whenever either file changes, even if the version string is reused.

The owner starts the KR app in a fresh process and keeps the installed module
in place through handoff. At handoff, Capture Data Team verifies the two hashes,
the record versions, and the card-list hash bound in the reviewed bridge. Use
the factor-only fallback if the baseline or continuity cannot be verified. The
session-bound card-list hash procedure also remains available. The package
manifest and the module baseline identify different artifacts.

[Identity evidence requirements](https://github.com/The-team-seomin3/umacapture/issues/63) ·
[Owner coordination decision](https://github.com/The-team-seomin3/umacapture/issues/63#issuecomment-7350842313)

## Sequential application use and data safety

Close one variant before opening the other. The existing shared Windows startup
mutex remains the sequential-use boundary. A second same-variant launch focuses
its window; a different variant displays an explicit conflict instead of focusing
the wrong application. Failure to acquire the lock is an error. Simultaneous
operation/capture is not a supported guarantee.

KR startup must resolve its own effective data paths before maintenance or writes.
An unavailable configured KR root requires recovery rather than fallback into JP
storage. Confirm the effective paths in the application, especially when launching
through shortcuts or an environment override. Capture source selection is explicit;
never replace the original `record.json` with a derived record.

In the KR app, press **한국어 OCR 실행** once for each new run. Send the capture
identifier and the generated work path to the agent. To answer a saved question,
select that work folder and use **저장된 오너 질문 열기**.
See the [KR workflow guide](kr-factor-app.md#ocr-review-and-export).

Successful OCR candidate generation means review is pending. The producer's exit
code 2 is displayed as Needs review. A final export requires complete per-row and
coverage confirmation, successful exporter validation and the published file hash.
Retain JP/KR comparison evidence and prior outputs on failure. The derived bytes
are not round-tripped through the original app's format-upgrading record writer.

## Verification boundary

For campaign acceptance, launch the packaged KR application from outside the checkout.
Use a new owner-operated full capture to verify automatic processing and a known
historical KR record to verify reprocessing. Reopen the app and compare the four
campaign columns, filters and selected-title G1 counts to the capture evidence.
Record the installed executable/helper revision, module and master digests, queue
status and original record integrity. The offline producer fixtures alone do not
verify this installed path.

A successful compile/package is not actual OCR, capture or release acceptance.
Record both variant executable paths/hashes, fresh source provenance, startup and
restart, KR inference/review/export and rejected incomplete/stale review or failed
output replacement. Use authorized preserved captures; do not automate the game.
Document Passed / Failed / Not Tested separately. Full non-factor Korean OCR,
#29 candidate improvements, external AI services, simultaneous capture and public
distribution are outside this Phase 1.
