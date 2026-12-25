# Application process protocol v1

`kr_factor_app.py` is the stable process boundary for the Korean-factor Windows
application. It reuses the existing pinned OCR, source-pixel validation, review
bindings and full-record exporter. It does not change the native Japanese
recognizer, run optional candidate improvements, download assets, or call an
external AI service.

Use an explicitly configured Python 3.12+ interpreter with the dependencies from
`kr_factor_app.py`'s inline block. Supply an argument list, not a shell command:

```text
python kr_factor_app.py run --request C:/private/new-request.json
```

A completed original three-tab capture, compatible module, local pinned model and
read-only pinned master are still required. See [README.md](README.md) for those
inputs and the review/export contract. The adapter does not ship a private master
or install its runtime. The host application configures its interpreter/script
paths and displays process errors; no separate manual producer invocation is
required when the application orchestrates this protocol.

The [KR review app](../../docs/kr-factor-app.md) uses this same adapter. Its
[Windows variant build](../../docs/windows-ocr-variants.md) packages the adapter
and its adjacent CLI helper. Linux process and fixture checks cover the protocol.
Validate the packaged application separately on Windows.

## Transport and status

The request is one UTF-8 JSON object. Duplicate keys, non-finite numbers, unsupported
schema versions and invalid field types fail. Paths in request fields must be
explicit absolute local paths. Omitted `schema_version` means version 1.

Each command writes exactly one UTF-8 JSON object to stdout; producer progress and
runtime logging go to stderr. Do not decide success from stderr text. Process
cancellation does not generate an artificial success response. CLI `--help` is
ordinary human-readable help and is not a protocol command.

Every response includes:

| Field | Meaning |
| --- | --- |
| `schema_version` | Integer `1`. |
| `command` | Requested command, or null if argument parsing failed. |
| `status` | `needs_review`, `ok`, `completed` or `error`. |
| `completed` | True **only** after successful reviewed export and published-byte readback. |

| Exit | Meaning |
| --- | --- |
| `0` | Successful command. Only export may report `completed: true`. |
| `2` | Valid operation requiring review; show **Needs review**, not Failed/Completed. |
| `1` | Error, with `error_type` and `message`; no successful result. |

Messages and detailed file paths remain local; logs/responses may contain private
OCR/capture information and must not be uploaded by default.

## Shared request

```json
{
  "schema_version": 1,
  "capture": "C:/private/capture",
  "master": "C:/private/master/game_master.sqlite3",
  "master_sha256": "<64 hex characters>",
  "factor_info": "C:/private/module/factor_info.json",
  "factor_info_sha256": "<64 hex characters>",
  "module_version": "C:/private/module/version_info.json",
  "model": "C:/private/models/korean_PP-OCRv5_rec_mobile.onnx",
  "working_dir": "C:/private/kr-runs/new-run"
}
```

`working_dir` must be separate from capture, master, module and model input
locations. It owns fixed `diagnostics/` and `review.json` paths; callers cannot
redirect those files into source inputs. Writable run/output paths must not use
symlinks or junctions. A fresh run is reserved before inference; an error or forced
cancellation may leave partial evidence. Preserve it and choose a new run instead
of deleting locks or reusing a partial destination.

### `run`

Require a nonexistent `working_dir`. Run actual OCR with the existing fixed model,
then prepare an entirely unreviewed receipt. Return the session DTO and exit 2.
Repeated use of the same run fails. Input/model/module/master failures return 1;
no candidates are silently accepted.

### `load` and `validate-review`

Use the shared request to resume or validate a saved session. Both recheck source,
model/module/master, diagnostic/crop identities, tool bindings and the saved
review. Return the session DTO: exit 2 for an incomplete review, exit 0 for a valid
fully reviewed draft. Neither exports a record. Candidates are read in their
original order from the bound diagnostic. Resuming or editing a draft never
reruns lookup for those original candidates. Version 1 diagnostics retain their
saved list with stage `legacy`. A stale tool binding returns exit 1 and
preserves the draft and diagnostic. Prepare a fresh review for the active tools.

### `review-diff`

An offline agent can summarize saved reviews without invoking OCR, saving,
confirming or exporting. Use one shared session request or a nonempty
`{"reviews": [<session request>, ...]}` object. With `--config`, the shared
settings apply to each entry. Use the same pinned master across sessions.
Duplicate source snapshots (the same four original file digests), stale or
invalid bindings, and missing inputs fail the whole command. The output is
a private aggregate on stdout only. `--report` is unavailable.

For an identified historical v1 session, add `legacy_review_sha256` to that
session request. Use the digest recorded independently in the preserved
inventory or receipt. A digest copied from an unverified review cannot
establish provenance. Only the two historical #32 tool pairs (with or
without the v1 retry format) are supported. The command checks the archived
review pin, tool pair, diagnostic pin, source, crop and master/module bindings,
recorded observations and explicit decisions. It uses a temporary validation
copy and never executes archived code. A malformed or unsupported session
fails the batch. Preserve original files and use only one version per capture.

`legacy_sessions` counts accepted historical sessions. They contribute to
the row metrics but never to `ready_sessions`. The historical option applies
only to this command. Existing load, save and export checks are unchanged.

Exit 0 means the aggregate was read successfully, even with pending rows.
`sessions` counts input sessions and `ready_sessions` counts those passing
all export gates. `rows` partitions into `final_rows` (explicitly verified or
confirmed rows without an unanswered owner request) and `pending_rows`.
A partial session can contain final row decisions. Pending rows never enter
comparison metrics.

Each metric has `count`, `denominator` and `rate` (a fraction, null for a zero
denominator). The comparisons use the saved values, including SID zero.

- `ocr_name_changed` compares original raw text with the observed spelling
  exactly, including whitespace. `star_changed` compares the original star
  with the reviewed star. Both use all final rows.
- `normalized_only` counts exact differences removed by NFC, Unicode
  whitespace removal, case folding and folding `・` to `·`.
  `persistent_name_changed` counts the remaining differences. Together
  they partition `ocr_name_changed`.
- Among persistent differences, `circle_missing` counts an expected ○ or ◎
  absent at the end of the raw text, including mixed spelling differences.
  `circle_substituted` counts a different circle or a replacement suffix
  after the same base name. `circle_extra` counts a raw circle without a
  reviewed one. `circle_by_mark` splits these counts by the reviewed mark
  (raw mark for extras). These are text comparisons, not pixel diagnoses.
  All use the final-row denominator.
- `empty_initial` and `unselectable_first` count final rows with no initial
  candidate or a first candidate without a unique SID, respectively.
  `first_identity_changed` uses only selectable first candidates and compares
  SID, factor group, factor ID and star with the final choice.
- `retry_offered` counts stored single suggestions among originally empty
  final rows. `retry_matched` counts exact identity matches among offers.
  An ambiguous, failed, empty or absent retry is not an offer. For a v1
  retry, count an offer only when exactly one candidate has exactly one
  selectable SID and its identity is bound to the original star and master.
- `changed_factors` groups rows with a spelling, star or selectable first
  identity change by final factor group and name. Each row contributes once,
  ordered by descending frequency. Counts describe row occurrences, not
  distinct pixels, independently proven OCR mistakes or review time.

### `lookup`

Only `master`, `master_sha256`, `factor_info` and `factor_info_sha256` from the shared
request are required. Additional fields:

| Field | Meaning |
| --- | --- |
| `query` | Text substring; default empty allows browsing. Uses the diagnostic whole-name/prefix key rules. A nonblank query that normalizes to an empty key yields no matches. |
| `star` | Optional integer 1–3, or null for all stars. |
| `offset` | Nonnegative integer, default 0. |
| `limit` | Integer 1–200, default 50. |

The successful response adds `matches`, `total`, `offset`, `limit`. Each match has
`name_ko`, `factor_id`, `factor_group_id`, `star`, `app_sids`, `selectable`.
`selectable` means exactly one module SID; **SID 0 is valid**. Missing/ambiguous
edges remain visible but unselectable. A lookup does not verify an identity or
change a review. It permits manual correction when OCR produces no useful result.

### `save-review`

Add `review` (the complete review object returned by run/load) and
`expected_review_sha256` (the last returned review hash) to the shared request.
Preserve every immutable binding, row/group/order, crop hash, original OCR and
baseline value. Only these fields are editable:

- Top-level `reviewer` and the owner handoff described below.
- `coverage.complete_capture`, `coverage.group_boundaries`,
  `coverage.no_missing_or_duplicate_rows`, and `coverage.evidence`.
- Per-row `decision`, `observed_name`, `master_name`, `star`, `app_sid`, `factor_id`,
  `factor_group_id`, `name_difference_reason`, and `evidence`.

Fresh drafts include `owner_handoff` with `version: 1`, boolean
`agent_review_complete: false` and `requests: []`. Each explicit request
identifies one unique source row by its exact `group`, integer `index`,
`name_crop_sha256` and `star_crop_sha256`. The request carries a nonblank
`question` and `reason`, and an `answer` initially set to JSON null.
Display only unanswered requests in the owner queue and use the matching
diagnostic row's name and star crops. Keep all rows and validation details
available for agent review. Save the owner's nonblank answer with the full
draft. It clears the request from the queue while preserving the request,
answer and independent row decision. The adapter preserves previously saved
request bindings, question, reason and any existing answer under the draft lock.

An empty queue can still have outstanding agent work. Export requires explicit
agent completion, every request answered and all existing row, reviewer and
coverage checks. A missing handoff with valid current bindings leaves the draft
incomplete. Malformed handoffs fail validation. Older tool hashes continue to
require fresh review; loading preserves existing evidence.

A `decision` is `unreviewed`, `verified` (independent pixel observation) or
`confirmed` (explicit confirmation). Do not prefill a verified/confirmed decision
from candidate agreement or confidence. A selected row must have a complete valid
name/star/namespace/SID chain and nonempty evidence. Different displayed/master
spelling requires its specific `name_difference_reason`; this never creates a
global alias policy.

Applying an unchanged row in the desktop editor preserves its saved decision,
including `verified`, across save and reopen. Editing the observation, identity
or evidence clears confirmation. Explicitly checking the row again records
`confirmed`.

Atomic draft saving uses an owned lock and exact previous hash. A stale hash,
invalid selected identity or changed immutable value fails before replacement.
Partial drafts return exit 2; fully reviewed valid drafts return exit 0. The result
includes the new `review_sha256`. Keep that hash for the next save. A draft hash is
not an export receipt.

### `export`

Add absolute `output` (filename must be `record-kr.json`) and fresh absolute
`evidence_output`; optional `replace_sha256` is the exact hash of an existing valid
output explicitly selected for replacement. Prefer a separate per-run output
folder, for example `working_dir/result/record-kr.json` and
`working_dir/export-evidence`.

An incomplete review returns the session DTO and exit 2 without writing an output.
A complete review is passed to the existing authoritative exporter. Existing
output replacement without its exact pin fails. Source `record.json` and all other
inputs are preserved; the full JSON tree retains its types, keys and non-factor
values. Only verified factor IDs/stars and `metadata.region = "KR"` change.

Success is exit 0 with `status: "completed"`, `completed: true`, `output`,
`evidence_output`, `output_sha256`, `verified_rows`, `comparison_counts`. The adapter
reopens the published output and paired receipt and checks their hashes and the
allowed-path contract. Output bytes are authoritative: do not round-trip them
through a serializer that upgrades or discards source fields. Non-factor values
remain unverified for Korean accuracy. Each receipt row adds
`recommendation_comparison` alongside the existing JP/KR comparison.
It retains the initial candidate, stage and master ID count, and records
`identity_outcome` and `ocr_spelling_changed` separately.

The existing lock/replacement/staging behavior is retained. An interrupted writer
can leave a stale lock; cancellation never authorizes removing another writer's
lock or guessing a replacement pin.

A failed exclusive `run` reservation returns `reason: working_dir_exists`.
A saved draft whose OCR/export tool hashes have changed returns
`reason: stale_review_tools` on `load`. Both use exit 1 and preserve the existing work.

## Session DTO

`run`, `load`, `save-review`, `validate-review`, and incomplete `export` add:

| Field | Meaning |
| --- | --- |
| `working_dir`, `diagnostics`, `review_path` | Absolute effective run paths. |
| `review_sha256` | Hash bound to the returned saved review snapshot. |
| `source_image` | Original full factor PNG for capture/group/coverage review. |
| `rows` | Ordered diagnostic rows (see below). |
| `review` | Existing full exporter review object, including immutable `bindings`. |
| `review_issues` | List of strings describing missing confirmations/coverage. |
| `ready_to_export` | Fully reviewed draft passed existing review validation. |
| `limitations` | Factor-only and explicit-review boundaries for display. |

Each diagnostic row contains `group`, one-based `index`, `baseline_sid`, `star`,
`name_rect`, `star_rect`, absolute `name_crop`/`star_crop`, `raw_text`, `score`,
`lookup_stage`, `master_id_count`,
`candidates`, `status` and `verified: false`. Diagnostic status is `candidate_only`
or `unresolved` and is distinct from the response status. Selected decisions are
in `review.rows`; diagnostic `verified` never promotes an OCR suggestion.

For a fresh agent CLI run, add `--retry-empty-candidates` to `kr_factor_app.py run`.
This opt-in flag uses the pinned model once on a 2× bicubic copy of each
original name crop whose initial candidate list is empty. The original
observation, crops and source star remain the review evidence. A separate
`rows[].retry` object records `method: "bicubic_2x"`, `verified: false` and
`status` of `suggestion`, `empty`, `ambiguous` or `error`. A successful read
also records `raw_text`, `score` and `candidate`; the candidate is null unless
one selected-star factor maps to exactly one module SID (including zero).
A retry error has no OCR observation. Load returns the stored result without
rerunning inference. The retry does not populate the review or change any
decision or export gate. A source-star match does not verify the visible star.

Candidates retain `name_ko`, `factor_id`, `factor_group_id`, `star`, `app_sids`, and
`match`. Module SID, Scout group ID and selected-star factor ID are separate
namespaces. Correcting a star requires selecting the corresponding pinned-master
factor ID, rather than reusing the previous star's identity.

## Validation and integration boundary

```text
python -B -m unittest discover -s tool/kr_factor_ocr -q
```

The adapter tests exercise real saved draft/output bytes with synthetic pixels and
mocked inference: no synthetic result is an OCR accuracy claim. They cover JSON
transport, needs-review status, all three groups, SID 0, empty-candidate manual
selection, immutable/stale review rejection, coverage gates, lookup pins and
paging, full-record preservation, and exact-hash replacement.

Recognition owns this process contract; App owns the review UI/configuration and
General owns Windows executable/package integration. The adapter alone does not
establish a usable second application, live game capture, downstream import,
release readiness or simultaneous execution. #29 candidate changes remain outside
this Phase-1 adapter.

## Explicit CLI settings reuse and read-only preflight

The existing direct `COMMAND --request request.json` interface remains supported.
Additive flags are `--config settings.json`, `--request overrides.json`, and
`--report /absolute/private/reports/run.json`. No flags discover stored settings,
expand environment variables, launch a configured interpreter, install anything,
or change settings. Invoke the intended Python and adapter yourself.

`--config` reads an explicitly selected copy of the existing flat
`kr-workflow-settings.json`. Allowed keys are the eight shared request fields
above, optional integer `schema_version: 1`, and the existing `interpreter`,
`adapter`, `output_root` settings. The latter three are configuration metadata,
not forwarded request fields. No output/evidence path is guessed from output_root.
Keep export paths and review/save/lookup-specific fields in an explicit request.

Precedence is schema version 1, then config shared fields, then explicit request
values. Both supplied layers must independently have valid schema/types/absolute
paths/pin spelling; overrides cannot mask a malformed saved value. Unknown keys
fail in this new config interface and in preflight. Direct v1 request commands
retain their previous permissive extra-field behavior. Missing prerequisites can
be aggregated by preflight rather than guessed. JSON duplicate keys and non-finite
numbers are rejected. Merging sorts keys and never modifies either input object/file.

Example, after preparing a Linux-local config with the actual absolute paths and
exact pins (no Windows settings are read automatically):

```sh
python -B tool/kr_factor_ocr/kr_factor_app.py preflight --for run --config /private/kr-settings.json
python -B tool/kr_factor_ocr/kr_factor_app.py run --config /private/kr-settings.json --request /private/new-run.json
python -B tool/kr_factor_ocr/kr_factor_app.py preflight --for load --config /private/kr-settings.json
python -B tool/kr_factor_ocr/kr_factor_app.py load --config /private/kr-settings.json
```

A new-run override can be just
`{"working_dir":"/private/kr-runs/new-run-02"}`. An export override needs explicit
`output` and `evidence_output`, with the unchanged replacement rules. Run
preflight for the selected operation; preflight does not run automatically before
mutating commands, and a later operation still performs authoritative checks.

### Preflight response and limits

`preflight --for COMMAND` supports the six original commands; the default target
is run. It returns one stdout JSON envelope with command preflight,
target_command, stage preflight, completed false, failed_checks, request_sha256,
and checks. Each check has field/stage/status; failures add code/message/action.
Exit 0 means the stated prerequisite checks passed; exit 1 means at least one
failed. It never returns exit 2 or completed true. Invalid config/argument JSON
instead returns the ordinary structured error envelope.

Checks aggregate applicable paths, SHA256 pins, SQLite header/pending WAL,
module/record metadata, capture JSON/PNG header dimensions/geometry, fresh versus
existing session state, locks, export destinations and installed runtime package
pins/module discovery. Run requires a nonexistent working path. Resume commands
require an existing directory with parseable diagnostics/review files and no
review writer lock. Existing partial work and locks are preserved with actionable
messages, never deleted. Lookup checks only its required inputs. Explicit saved
interpreter/adapter paths are inspected for availability and identity, not invoked.

Preflight creates no files, directories, master copies, reviews, locks or outputs.
It does not open the original SQLite with SQLite, import the OCR/native runtime,
run inference, decode full image pixels, validate full saved tool/crop/review
bindings or establish export readiness. Those items are explicitly listed under
not_tested; success is scoped to the checks performed. An installed/discoverable
package is not proof its native library loads. The selected operation retains the
existing full validation, stable master-copy and review/export authority.
`--report` is rejected for preflight so that even optional reports cannot make
the preflight operation write. Redirect stdout yourself only when explicitly desired.

### Reviewed factor registration

Use `register_reviewed_factors.py` after a completed adapter export, or to
register an existing validated export or handoff package. It accepts absolute
`--root`, `--capture` (the active or archived record folder in that root),
`--review` (the exact saved review), and either `--output` plus `--receipt`
or `--package` plus `--package-sha256`. The current module is read from
`ROOT/modules`. This is a separate local supplier operation; the review/export
JSON protocol is unchanged.

The registration file is
`ROOT/kr-results/reviewed-factors/<sha256 of UTF-8 record_id.self>.json`.
It contains these fields:

| Key | Value |
| --- | --- |
| `version` | Integer 1 |
| `record_id` | Original record ID, matching the capture directory |
| `record_type` | `Standard` (including legacy omitted type) or `InheritanceOnly` |
| `recognizer_version` | Original version string |
| `source_sha256` | Digests of exact `record.json`, `prediction.json`, `factor.json`, `factor.png` bytes |
| `module_sha256` | Digests of exact `factor_info.json` and `version_info.json` bytes |
| `review_sha256`, `output_sha256` | Exact completed-review and exported record byte digests |
| `supplier_kind` | `validated_export_receipt` or `handoff_package` |
| `supplier_sha256` | Comparison receipt or outer ZIP byte digest |
| `factors` | Exactly `self`, `parent1`, `parent2`, ordered arrays of `{"id": <nonnegative SID>, "star": <1..3>}` |

SID 0 is valid. Preserve order, repeats and reviewed stars. The registration
producer checks the exact source and module compatibility, supplier completion
and review/output identity, and projects only the verified factor rows. It
does not rerun the supplier's OCR/master review. For package input, the supplier
receipt also binds the complete capture snapshot to the inner record and original
review. Standalone receipt import supports older completed exports that predate
the owner handoff field; an unexported draft is never valid evidence.

The consumer reads the registered projection for a capture only when its version,
record ID/type, original and current module byte pins, and factor shape match.
It does not need access to the original review or output path at display time.
The registration contains no absolute path. Treat absent, stale, malformed or
incompatible results as unavailable, and label the native fallback. Do not mix
factor sources across groups. Other native record data and raw preview remain
on their existing paths.

For ordinary archive disposal the app preserves a proof under
`ROOT/kr-results/reviewed-factors/archive-<same hashed record ID>.json`.
The proof is written by the archive executor, and contains exactly these fields:

| Key | Value |
| --- | --- |
| `version` | Integer 1 |
| `record_id` | Original record ID |
| `source_sha256` | Four full original digests as above, before disposal |
| `retained_sha256` | All five keys `record.json`, `prediction.json`, `factor.json`, `factor.png`, `factor.jpg`; each exact retained digest or null if absent |
| `package_source_sha256` | The original full package source key calculated before disposal, or null if unavailable |

The retained record digest must equal the original record digest, and
`prediction.json` must be null after disposal. A null pin requires the
corresponding file to be absent. On archived input the registration CLI checks
the proof's ID, exact original/review pins and all retained file states, then
checks the proof and current module again under the registration lock. It uses
the original source pins for the registration. Package import after disposal
also requires the original package source key to match its receipt. A full
unchanged archive still supports the original full-source route; absent or
incompatible proof cannot authorize a disposed archive. Active inputs always
require the four actual original files.

Publish the registration after checking the original/module pins under the
registration file's exclusive lock. Identical bytes are idempotent; a different
registration requires explicit `--replace-sha256` with the previous
registration digest. Do not select a competing result based on file timestamps.
On successful registration the command emits
`{"status":"registered","registration_sha256":"<digest>"}` and exits 0.
Failure exits 1 with `status: error` and an explanation; the earlier registration
is preserved. No model inference or review reopening is required.

### Errors and optional private receipts

Errors retain error_type/message and add stage, error_code, action.
Configuration errors also expose an issues list. Existing status/completed and
exit 0/1/2 meanings remain unchanged; one stdout JSON response is preserved.

For an operation command, opt in to a report explicitly:

```sh
python -B tool/kr_factor_ocr/kr_factor_app.py load --config /private/kr-settings.json --report /private/reports/load-01.json
```

Select an existing private report directory outside source/input/work/output
locations. The report path must be absolute, contain no links/junctions, and not
exist; reservation is exclusive and Linux permissions are 0600. A bad/existing
destination fails before dispatch. Config/argument errors occur before report
reservation and are reported on stdout only. The CLI never creates report parents.

A report contains report_version, command, exit/status/stage, a canonical effective
request SHA256, Python version, allowlisted source/input/output file hashes where
available, and safe error_type/error_code/action. It excludes raw requests, arbitrary
unknown values, raw exception messages/stack traces, OCR rows and reviews. The
request hash includes all effective request fields but retains none of their raw
values. File identities are observed at report time, not a transactional snapshot
or a substitute for exporter receipts. Report serialization/write failure adds
report_error to the actual command response and preserves its original exit and
completed outcome: do not repeat a completed export because its optional report
failed. Preserve any partial report; no cleanup/retry is automatic. Reports stay
private and local with no upload/telemetry.

Ship the new `kr_factor_cli.py` helper beside the adapter/producer/exporter when
later packaging this source. Existing Windows packages contain the earlier adapter;
this local Linux change has not rebuilt or updated them.
