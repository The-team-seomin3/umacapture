# Korean factor application workflow (Phase 1)

The KR Windows build selects `UMACAPTURE_VARIANT=kr`. Its home screen is **한국어
인자 OCR**, rather than the ordinary dashboard. It invokes the local Korean
PP-OCRv5 producer through `tool/kr_factor_ocr/kr_factor_app.py`; translating the UI
does not change the native Japanese recognizer. The default build retains the JP
workflow. Windows executable/window identity and package validation are owned by
the variant build/package integration; a source change alone is not a release or
proof of end-to-end Windows operation.

## First launch and local configuration

The KR bootstrap is `data_root_kr.json` in the application-support directory,
separate from JP's `data_root.json`. By default all KR settings, temporary data,
storage and capture modules live in `kr-factor-app/` under application support.
`UMACAPTURE_KR_DATA_ROOT` selects an existing absolute KR root; the shared JP
`UMACAPTURE_DATA_ROOT` is not inherited. Startup rejects known JP-root overlap and
unavailable/malformed KR settings before opening Hive or startup maintenance.
It checks the JP product's application-support directory and relocation setting
for overlapping paths.
The recovery screen can save an existing root or restore the KR default, then
retry; it never migrates files. An environment override takes precedence and must
be corrected in the launching environment. The generic JP data-migration UI is
not offered in the KR app.

The storage manager leaves the KR bootstrap, default root and active KR
workflow settings, review runs and default results out of unclassified cleanup.
An unclassified directory containing the active KR root is also excluded,
including when a symlink or junction redirects the app support directory.
Keep saved review data and exports with their corresponding capture evidence.

The home screen shows the actual executable, data/settings/capture/module paths.
Configure the local Python executable (with the producer's pinned dependencies),
adapter script, completed three-tab capture folder, Korean ONNX model, read-only
Scout normalized master and SHA256, matching `factor_info.json` and SHA256, and
matching `version_info.json`. Set a result directory outside protected inputs. The default script is relative to the executable's
package directory; a development checkout can be explicitly selected instead.
**KR 경로 설정 저장** stores only this app's configuration under its KR data root.
No runtime, Korean model or master is automatically installed or downloaded.
See the [producer manual](../tool/kr_factor_ocr/README.md) for exact pins and
input/namespace contracts.

Open **캡처** from the navigation rail or drawer and select **화면 캡처**.
During automatic restoration, a start can wait for the current reader to finish.
Select **취소** on the waiting control to cancel the request. A conflicting
storage or module operation displays a reason below the controls when it
blocks screen capture. If only **동영상 가져오기** is blocked by a busy folder,
hover over the disabled button or press **Tab** to focus the help icon beside
it. Both show the reason. **Enter** and **Space** on the help icon show help
without opening the video picker.

A fresh KR root
needs its existing capture module installed using the settings screen's local
module-ZIP import. KR reads its local capture module and does not automatically
update it; this keeps review/module byte bindings stable. Capturing still creates
the baseline `record.json` using the unchanged native Japanese path. Complete all
three tabs; this phase adds no factor-tab-only or agent-operated game control.
Preserved compatible captures can be selected directly in the KR workflow.

## Hall of Fame campaign correction

Open **전당 기록 보정** on the KR home screen. Under **보정 설정**, enter the local
Python executable with the [campaign reader's dependencies](../tool/kr_campaign_ocr/README.md),
pinned Korean PP-OCRv5 model, **raw Korean game master** (`master.mdb`) and its approved SHA-256,
the current KR app's `modules` directory and the capture-compatible `recognizer.json` configuration. The factor
workflow uses a different, normalized Scout database. Choose **보정 설정 저장**.
The KR package supplies the campaign helper and scenario aliases relative to its executable.

After ordinary live three-tab capture, a record accepted into KR storage is queued for campaign
OCR. Continue capturing while it runs. Under **기존 기록**, check progress and input errors.
To process existing records:

1. Choose **새로고침** to check the active and archive shelves. An eligible campaign capture needs
   its native record, prediction history, stitched campaign PNG and geometry, plus matching
   local references. A record-only export cannot supply these inputs.
2. Use **확인된 KR 기록 모두 처리** for eligible records whose KR provenance is known.
   Alternatively, select individual rows and choose **선택한 기록 처리**. For older records with
   unknown capture language, confirm **한국어 캡처로 확인** only for records you know came from
   the Korean game. Some KR captures carry JPN metadata.
3. Fix missing or incompatible inputs, refresh and select the affected eligible records to retry.
   **대기 작업 취소** cancels waiting records between runs. Reopening the KR app reuses current
   bound results and lets you retry incomplete work.

### Registration date and owned inheritance records

In **전당 입성 관리**, add **등록일** from the campaign columns. This date comes
only from the explicit **등록일** field in 육성 정보. It can differ from both the
training date and capture time. Sort by the column or set a calendar range and save
the preset. A missing, disputed or unreadable registration date displays **미확인**,
has an empty CSV cell and does not pass an active date range. An older Standard
report without this field supplies no registration date.

An owned **InheritanceOnly** capture follows the same live KR admission or
explicit historical confirmation above. The queue runs Campaign alone. Evaluation
and stats, and learned green skills, show **해당 없음**. A scenario needs positive
reader evidence even when the stored scenario index is zero. A resolved zero is
valid. Either verified field can display independently. Both must resolve for a
complete inheritance result. Reopening restores the report without a derived JSON
record. Select a partial result to retry. Friend inheritance remains ineligible.

The KR scenario picker and filter tooltip use the first Korean alias for each
exact module title, even before any campaign has been read. Unmapped titles keep
their module text. The selection still uses the original scenario IDs. A translated
option does not verify a record. An unknown scenario stays visible with all
options enabled and does not match a restricted selection.

### Standard campaign values

In the Hall of Fame table, fans, scenario and training date can be verified independently.
Unrestricted G1 wins requires complete race/win coverage and classified winning grades.
A selected-title G1 count requires enough title evidence to decide membership for every
potentially qualifying win. An unresolved G3 winner can leave the race list partial while
the unrestricted G1 total is known. A confirmed zero is a usable count. An unresolved field on a queued or attempted record
shows **미확인** and cannot satisfy a restricted filter. Before a record enters correction,
its original values remain visible. Sorting and filters use the same effective values
as the displayed campaign columns. CSV for these four columns retains the native values,
and native JSON/ZIP exports continue to use the original data.

The **작전** column, strategy filters and **작전 채택률** use the first displayed race.
For records in KR correction, the campaign reader compares the race text with the four
Korean style names on the same image. A verified first race and matching race/win
coverage are required. An unreadable first race stays **미확인** even if later races
agree. Title completion and strategy evidence are independent. Before KR correction,
a native value needs a matching first race. CSV and the derived record keep the saved
strategy. After a reader update, refresh and process eligible existing captures as
above. Old campaign receipts do not contain verified strategy evidence.

The KR data root stores the local queue and bound results under `storage/kr_campaign/`.
The reader keeps the original capture and its native record. A partial diagnostic can supply
verified display fields. Only a complete Standard campaign result can produce a derived record.
Factor review and its export gate operate separately.

### Restore and inspect saved corrections

On reopening, **저장 결과 확인 중** checks the capture ID and date, record,
small reader and configuration inputs, master pin, model change hints and
saved outputs. **저장됨 (완료)** and **저장됨 (부분)** identify previous results.
The normal display path skips hashing the stitched images, raw master and
unchanged model. It assumes the owner keeps the originals intact. It does
not certify offline edits. Unresolved fields stay unknown. New captures and
unfinished readers continue through normal processing. A missing previously
recorded result or a damaged report needs attention. Other readers can still
supply their values.

In **전당 기록 보정 → 기존 기록**:

- **캡처 UUID 복사** copies only the displayed ID, even for disabled and
  archived records. Check the success or failure message. Copying does not
  select the row or start work.
- **선택 검사** checks selected confirmed KR records, including completed rows.
  **전체 검사** covers confirmed Standard and owned InheritanceOnly records
  on both shelves. An owned inheritance record contributes one Campaign pair.
  Wait until startup work and capture finish. Inspection checks the full
  bindings and saved outputs without running OCR or repairing results.
  Close the dialog and continue using the app. The app-wide status shows
  checked/total reader-record pairs, pause, cancellation and the final result.
  Capture requests get the next turn after the current reader boundary. Checks
  resume automatically after capture and its queued work finish, including a
  cancelled or failed capture start. New admissions and changed/deleted records
  are reconciled before resuming. A settings change cancels the sweep.
  **검사 취소** stops the sweep at a reader boundary, including while paused.
  Inspection progress is in-memory for the current app session. Only a successful full sweep advances
  **마지막 전체 검사 성공**. Valid partial results count as checked.
  Older results that pass all checks and need only a proof upgrade stay
  visible and count as checked. Inspection leaves their receipts unchanged.
- For **확인 필요**, review the affected reader and inputs before choosing
  **선택한 기록 처리**. When startup flags a missing or damaged result, you
  can use this action directly. Repair preserves valid partial results from
  the other readers. This action can run OCR. Processing a partial result
  explicitly can retry unresolved values. **새로고침** inventories records.

For an approved model or master replacement, including at the same path,
close the app before deployment. Update the approved master pin if needed.
Use the [packaged preflight](windows-kr-prepare.md) against the intended
root before relying on scores and apply only authorized work. Alternatively
run **전체 검사** after reopening and explicitly process affected records.
This signal matters for older receipts and replacements that preserve size
and modification time. The path, size and time hint on newer model receipts
only schedules checks. Reader changes affect their own bindings. An app
version change alone does not request OCR. Real OCR and publication retain
full input verification.

If only parent links or the relation bonus change, Campaign, Numeric and Green Skills
can reuse saved results when their receipts prove that all other record data and
reader inputs match. The app can display an exact-match older receipt without
writing a proof. Use guarded preparation to add the proof before changing
parent links. A change without the required proof still needs full validation.
For a complete Standard Campaign result, the app can refresh the derived record with the
current parent metadata without changing the original OCR report or its output.
A partial result remains partial and does not produce a complete derived record.
An explicit partial-result retry shows **재시도 준비 중** during setup.
**보정 중** means the app is invoking that reader. **판독 결과 확인 중** means the
reader has returned and the app is checking its output. The dialog counts verified
results across the three readers and shows their individual status for each record.

If capture is requested while existing records are being restored, the active
reader finishes its current check or write before capture starts. The start
control shows the waiting request and allows cancellation before it is sent.
The app reserves the capture paths before starting and holds them until
capture stops. A cancelled request or failed start lets restoration resume.
Moving the data root is refused while Windows capture is starting. Once
capture is active, relocation uses its usual stop-before-move procedure.
New records captured during the session enter the correction queue as usual.
Automatic work on earlier records waits until capture stops, including a
completion from an earlier session that the store ingests late. Storage or
module operations that block capture still take precedence.

## Hall of Fame score, stats and rank

The same KR correction queue also reads the evaluation score and the five stats
from the saved skill-tab image. This reader needs the Python executable, pinned
Korean OCR model, and the original `record.json`, `prediction.json`, and
`skill.png`. Configure Python and the model in **보정 설정**. A missing campaign
master or campaign image does not prevent numeric correction. Historical captures
use the same KR-origin confirmation described above.

Each verified number is available independently for display, sorting and filters.
A queued KR record shows **미확인** for a number the reader could not verify.
Management rank uses the verified score and the module’s rank thresholds.
The trainee badge and aptitude columns keep their original values. CSV and native
record exports retain their original numeric values. Bound numeric results under
`storage/kr_campaign/numeric-results/` can be reused after reopening the app.

## Hall of Fame green skills

In **전당 기록 보정**, supply the same Python executable, pinned Korean OCR model,
raw KR master and SHA-256 used for campaign correction. The green skill reader
uses the original skill-tab image, prediction history and record. The queue
shows its status separately and reuses matching results after reopening.

The default Green Skills preset includes a corrected KR record when at least
one position has a verified green icon. It displays a verified Korean name when
the reader identifies the skill. **미확인** marks unresolved evidence, including
a green icon whose name could not be verified. A record with only uncertain
positions does not pass the preset. The all-skills column also displays verified
green names. Custom native-ID selections and exports use the saved native
skills. Numeric and campaign correction can finish independently.

## Inspect saved OCR in the Hall of Fame

Double-click an owned trainee in **전당 입성 관리** to open **미리 보기**.
The dialog opens on the original images. Choose **JP 인식 결과** or the adjacent
**KR 인식 결과**. Select the active button again to return to the original view.
The JP view keeps the native labels and confidence. The KR view shows saved raw
text, including misreads, and labels later readings separately. When the report
binds the exact image, a verified crop can have an unfilled outline and its
first saved text and measured score below it. A caption must fit below the crop
without covering another known reading or caption.

For the six Standard numeric header values, the caption sits immediately
below the crop. It shows the first saved KR text with the measured score
rounded to two decimals in parentheses on a half-transparent background.
The list retains the original precision. Decorative color transitions are
allowed here. A caption that would cross a known header region, another
caption or an image edge stays in the list. A mark without a saved region
can still fall under a caption.

For other fields, the clear-strip check permits small, gradual differences in opaque background
pixels. It checks every pixel for local edges and the full strip for color
range. Abrupt marks or uncertain placement keep the reading in the list.
Very faint details can resemble background variation, so the number of
captions depends on the source image and is not an OCR coverage measurement.
Use the mouse wheel to enlarge KR captions in a narrow window. The labeled list keeps
every reading, including retries, readings without scores, and crowded or
clipped captions. Race and green skill names use the list. Scores appear only
beside the reading that has a stored score, including a measured zero.

For **계승 전용 기록**, the KR view shows only saved Campaign readings for
**육성 시나리오** and **등록일** when they match the current capture and image.
Each field has its own availability or failure state. Other fields show
**KR 미지원** for this record type. The list and captions use the saved raw
text, even when it differs from the corrected scenario or date.

- **KR 미지원** means the reader does not cover the field for this record.
- **KR 결과 없음** means matching raw evidence is unavailable, for example
  while a result is being checked, when stored inputs have changed, or when
  the reader did not save raw text.
- **KR 판독 실패** means the saved result records an unresolved field. Any
  retained text is still shown. An unresolved match or validation can have
  readable text. A parsed race summary that disagrees with the race count
  or wins also shows this warning alongside its original text and score.

New numeric reports pair each reading with its view and measured OCR score.
Race titles, badges, title retries and course readings have separate scores per row.
The list shows the stored number. Lower scores use more of the theme's error
color (full emphasis at 0.80 and below). This visual cue does not change reader
thresholds or measure the reliability of a corrected value or a catalog match.
Only the original numeric view has a verified header rectangle. Race readings
stay in the list. Older reports without scores retain their available text
when valid. Reader changes can invalidate prior results. Use the existing
preparation workflow for selected records. Preview never backfills old data.
New green skill reports show the original and padded readings at each attempted
skill position, with the icon classification and detected circle shown separately.
The position number starts at one and follows the capture order. A missing name
does not negate a green icon. Older reports cannot supply discarded readings.
Race strategy stores a class without raw OCR text, so its raw result is unavailable.
Opening the preview and switching modes only displays existing evidence.

### Reviewed factors in Hall of Fame management

For an owned Standard or InheritanceOnly record, register a completed review
against its current KR library. An agent can register the CLI result directly.
Use the KR data root and the capture folder under its active or archive shelf.

```powershell
& $Python tool/kr_factor_ocr/register_reviewed_factors.py --root $KrRoot --capture $Capture --review $Review --output $RecordKr --receipt $Comparison
```

For a verified handoff package use `--package $Package --package-sha256 $Sha256`
in place of the output and receipt arguments. To replace an existing registration,
supply its current registration digest with `--replace-sha256`. A rejected replacement
leaves the previous selection in effect. Keep the private registrations under
`kr-results/reviewed-factors` with the library.

Open **전당 입성 관리** or use **검수 인자 새로고침** after registration or an
external input change. Wait for verification to finish before filtering or exporting.
**검수** uses all three registered groups. **원본** uses the saved capture while
checking, when registration is absent, or when the registration conflicts, cannot
be read, or no longer matches the capture or module. Hover over the source for details.
The counts cover the selected shelf before filtering. A review draft or a raw OCR
preview alone supplies no reviewed groups.

When the KR desktop app archives a capture, it keeps a digest receipt alongside
the registrations. Both archive options still discard the original prediction
and either remove images or resize them. The receipt links the original inputs
to the remaining archive files so an existing selection survives and an agent
can register a compatible completed review later. Keep this receipt with the
library. If earlier archiving already discarded inputs without a receipt, or
if a retained file changes, the grid falls back to **원본**. No lost pixels
are recovered and no additional copy of the original images is kept.

The factor columns, available choices, comparisons, scripts and grid CSV use
the same selection. Statistics, ancestry matching, enhancement merge, learned
skills, raw previews and original JSON/ZIP exports continue to use their existing inputs.

### Factor readings from the local workflow

Use **한국어 OCR 실행** on an owned three-tab record in the active KR library.
An adapter run that reaches review can supply raw factor readings even at exit
2. Inspect **KR 인식 결과** for the initial text and score by self, parent 1
and parent 2, with any saved retry listed separately. The name rectangle uses
the original reading. A candidate or an agent's answer is never substituted.
The preview grants no confirmation, export or statistics eligibility.

A successful association writes a small `kr-runs/preview-<key>.json` pointer
for that shelf and record ID. The next verified explicit run for that record
replaces the pointer, preserving previous run directories. The pointer uses a
relative run UUID and the adapter's original bindings. Keep the whole KR root
together when moving it. The app checks the capture files, diagnostic, row
positions and both sets of crops on read. Missing or mismatched evidence
withholds factor text. Changes to the editable review do not replace raw text.

Older runs, separate CLI directories and captures outside the app's library
are not linked automatically. Opening an owner question never registers a run.
If linking fails, the review session remains available. The preview does not
search other folders or rerun OCR.

## Prepare newly captured KR records

1. Complete the usual three-tab capture in the KR app. Wait for the saved
   record to appear as an eligible entry in **전당 기록 보정**. The app admits
   live KR captures automatically and can process them while it stays open.
   Capture Data Team can verify the source and identify the corresponding
   saved records for the operator.
2. For an authorized CLI run, close the app normally after admission. Close
   both desktop variants and any other prepare process in the same Windows
   session. The packaged CLI uses the same exclusive startup lock as the apps.
3. Windows Build Team follows the [Windows preparation runbook](windows-kr-prepare.md)
   to verify the package and KR root, then runs read-only `preflight`. Check
   that the target records are listed and that the plan's actionable work is
   authorized. The plan covers the KR store and lists work by record and
   reader. Apply the plan to prepare missing, stale or invalid results.
   Compatible complete and partial results are reused, including work that
   finished while the app was open. Preserve eligibility and cancellation blocks.
4. After the CLI exits, reopen the matching KR app on the same root. Check
   the prepared records in **전당 기록 보정** and verify the available values
   in the Hall of Fame. The app checks and reuses compatible saved results.

For copied or historical records, verify KR origin separately and admit the
eligible records through the app's [existing-record workflow](#hall-of-fame-campaign-correction)
before closing it. Copying the files alone does not admit a record. The guide
covers Hall of Fame correction. Factor review and Evaluator workflows are
separate, and a run against the owner's working store needs its own approval.

## OCR, review and export

1. Select **한국어 OCR 실행** for each capture attempt. Each click uses a new
   UUID directory under the KR data root's `kr-runs/`. The adapter reserves
   it exclusively. If the directory already exists, press the same button again.
   Exit 2 means review is pending. Give the reviewing agent the capture
   identifier and the work path shown under **작업 상태**. The agent uses the
   matching inputs, pinned tools and CLI `load`, `save-review` and
   `validate-review` against that work path without running OCR again.
2. When the agent sends an explicit question, enter or choose the supplied
   work path under **전달받은 오너 질문** and press **저장된 오너 질문 열기**.
   This reads the agent’s saved handoff. Keep the configured capture and
   other inputs matched to the draft. If tool hashes have changed, preserve
   the original folder and ask the agent to identify its matching tools.
   **오너 확인 요청** lists unanswered questions explicitly saved by the reviewing
   agent. Open a question to see its reason and its bound name and star crops.
   **답변 저장** saves the answer against the loaded draft hash. The agent can
   read it on reopen; the reviewed factor decision stays separate. An empty list
   shows whether the agent marked the pass complete. A legacy draft without a
   handoff remains incomplete. See the [handoff format](../tool/kr_factor_ocr/APP_PROTOCOL.md).
3. In the session opened by a fresh run, for a full audit or individual row review, enable **전체 검토 기록 보기**.
   Open the complete `factor.png` and check capture beginning/end, group boundaries
   and missing/duplicate rows. Record the reviewer, three coverage confirmations
   and the coverage evidence; none is pre-accepted.
4. Open every factor row. Name/star crops use nearest-neighbor enlargement and
   support pan/zoom. Inspect actual pixels, raw OCR and the JP baseline. Select a
   candidate or search the pinned master (empty query allows paged browsing).
   Search accepts an observed star 1–3; ambiguous/missing module mappings cannot
   be selected. Module SID **0** is valid and distinct from Scout group and
   star-specific factor IDs. Enter the observed name, any displayed/master name
   difference reason, and row evidence. Explicitly confirm that individual row.
   Selecting a candidate or changing its observation does not confirm it.
5. **검토 초안 저장** saves an incomplete draft using its last review hash;
   a concurrent change is rejected without replacing that draft. **저장 후 전체
   검증** checks every saved row and coverage binding against the producer.
   Immutable source/crop/tool/master/module bindings are preserved. Editing paths
   clears the in-memory session; editing a review disables export until rechecked.
6. **검토된 record-kr.json 내보내기** is enabled only after agent completion, answers to all requests, and validation of all rows and coverage.
   Each attempt uses a new result subdirectory. The adapter validates and publishes
   the full-shape derived file and paired JP/KR comparison/evidence. The app checks
   the final path and SHA256 against the actual bytes before showing completion.
   It displays the output, hash and evidence paths. It never replaces the original
   `record.json`, auto-loads the KR result into statistics, or serializes it through
   Dart `upgradeFormat`. Copied non-factor values remain unverified for Korean
   accuracy. No downstream import is implied.

Cancel waits for the local OCR process to settle. Failed/cancelled run artifacts
and writer locks are not automatically removed; use **한국어 OCR 실행** for a
fresh attempt or the CLI to load a compatible saved session. A previous valid result is retained.
Do not reuse one run across captures, bypass stale locks or edit immutable review
bindings. No external AI, upload, global install or public release is added.

## App validation

Use `.fvmrc`'s SDK. The App contract suites are:

```powershell
.fvm/flutter_sdk/bin/flutter.bat test test/kr_bootstrap_test.dart test/kr_factor_workflow_test.dart test/kr_factor_workflow_widget_test.dart
.fvm/flutter_sdk/bin/flutter.bat test --dart-define=UMACAPTURE_VARIANT=kr test/kr_variant_startup_test.dart
```

These use synthetic files and process/response fixtures, plus a local SDK Dart
process for cancellation. They cover path isolation/failure, exit-state handling,
immutable review fields, SID 0, final-byte hash verification, explicit row review,
manual lookup and the capture/recovery UI entries. They do not establish real
Korean inference, game capture, Windows native identity/packaging, downstream import
or OCR accuracy. General/Recognition integration must record those checks with
fresh artifacts and the authorized inputs actually used. The earlier unusable KR
artifact remains unidentified unless separate evidence identifies its stage.

For explicit CLI reuse of saved App settings, read-only preflight and opt-in local
receipts, see the [adapter protocol](../tool/kr_factor_ocr/APP_PROTOCOL.md#explicit-cli-settings-reuse-and-read-only-preflight).
These are CLI options; the Flutter settings and UI are unchanged.

## Green-skill white factors

Under **전당 입성 관리 → 새 열 추가 → 인자**, add **녹색 백인자**.
It starts with a zero star minimum so every otherwise eligible row remains
visible. Use the subject control to include parents or count only the trainee.
Raise the minimum to one to require a known match. Switching to the combined
star and count condition caps the per-holder minimum at three stars immediately,
even if the previous star sum was higher. Existing filters still apply
even when hidden. **초록 스킬** filters learned skills and can exclude
inheritance-only rows. Remove that filter or use a separate preset to view both types.

[Register the reviewed factor result](#reviewed-factors-in-hall-of-fame-management)
and configure the campaign reader with the installed module directory and pinned
raw KR master. The column reads the KR skill icon through the linked skill ID
for normal skill factors only. Unique factors are excluded. **미확인** means the
review or mapping is unavailable. A named list can show known matches alongside
that warning. An incomplete total remains unknown. Use **검수 인자 새로고침**
after registration or to retry the lookup. This lookup runs locally and does
not rerun OCR.

## Record-management display names

In **전당 입성 관리 → 새 열 추가**, **청색 인자** and **적색 인자** start
with a minimum star sum of zero. Adding either or both keeps records with
no matching factor visible, including 계승 records. Other filters still apply.
Existing presets retain their saved thresholds. To show all otherwise matching
records, open each affected column and set **판정 기준** to **별 합계** and
**별 개수** to **0**. Resetting a shortcut's filter also restores its new default.

The KR record table shows Korean names in factor cells, factor selection and column tooltips.
The shared statistics widget labels its four strategy slots 도주, 선행, 선입 and 추입.
From the KR OCR home, choose **작전 채택률** to open this chart for stored records. Close it to return to the current OCR work.

Open **통계** after **전당 입성 관리** for the dedicated statistics page. It
shows active records, with the existing category controls for record counts,
score and G1 rankings, and strategy coverage. The score ranking, player score
trend and unrestricted G1 ranking use the same effective values as the active
Hall of Fame grid. Unresolved values are excluded from the affected metric and
included in its coverage count. Verified zero is counted. The page updates
when saved results become available.

**적성 S 보유 수** counts S grades among active records in the selected
category, in short, mile, middle and long distance order. [KR image-first
verification](https://github.com/The-team-seomin3/umacapture/issues/109#issuecomment-7645597637)
matched 396 distance values across 99 records. Short-distance images covered
G through B. Short-distance S and A remain unverified against real KR
captures. The tile uses the shared S/A encoding for those two grades, and its
automated tests exercise that boundary with synthetic records.
The factor cell's sort and CSV values still use the upstream labels. JSON, ZIP, stored records,
stars and user-entered titles retain their existing meanings.

The table uses the KR Scout snapshot normalized on 2026-11-28 (source SHA-256
`cc9a373f969e17f8750ed4099e74a9dd8125b9199e54276e96c272e9918d4d4f`).
Each app SID joins through its module `gid` to a one-star Scout factor with a single
name across its group. Names must contain Hangul and have no Japanese kana letters.
SID 0 maps to 코너 달인○. Recognition accuracy requires separate evidence.

| Verified JPN module revision | Korean SIDs | Upstream fallback | Reason for fallback |
| --- | ---: | ---: | --- |
| 2026-10-26 | 673 / 881 | 208 | 76 without a representative match, 132 outside the Korean-name criterion |
| 2026-11-30 | 673 / 891 | 218 | 86 without a representative match, 132 outside the Korean-name criterion |

The KR app checks the installed recognizer revision and the exact factor metadata and
label file digests. Other revisions retain the module labels. A missing display label
uses the numeric ID. The original module files remain the source of factor export labels.

To reproduce the checked-in table, run
`python tool/kr_factor_ocr/display_names.py MODULE_DIR NORMALIZED_SCOUT_DB`
and compare stdout with `lib/src/chara_detail/spec/kr_display_names.dart`.

### Skills, characters and outfits

The KR record table uses verified skill names in skill and difference columns, selectors
and tooltips. Search accepts the Korean display name and upstream aliases. Skill CSV
values and sorting use the original module data. The character column uses the same
outfit and wearer name for the portrait tooltip and its CSV field. Choose UTF-8 with
BOM when exporting Korean text for a spreadsheet.

| Recognizer revision | Verified skills | Verified characters | Verified outfit + wearer names |
| --- | ---: | ---: | ---: |
| 2026-10-26 | No verified skill metadata | 125 / 135 | 230 / 272 |
| 2026-11-16 | 1,581 / 1,946 | 125 / 136 | 230 / 274 |
| 2026-11-30 | 1,581 / 1,963 | 125 / 136 | 230 / 276 |

Skill and card GIDs must match unique rows in the same KR snapshot as the factor table.
Character SIDs are linked through the wearer on a matched card; the relationship must
be unique in both directions. Korean text and identical international titles are accepted.
An unresolved outfit keeps the complete upstream label even when its wearer is known.
A missing KR card in this snapshot does not establish the Korean server release date.

The app checks the revision and label digest plus the metadata digests for each group
before using the generated names. Unrecognized modules use upstream names. To reproduce
the tables, run `python tool/kr_factor_ocr/game_display_names.py MODULE_DIR NORMALIZED_SCOUT_DB`
with either November module and compare stdout with `lib/src/chara_detail/spec/kr_game_names.dart`.
