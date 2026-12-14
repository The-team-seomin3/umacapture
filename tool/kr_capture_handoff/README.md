# Private KR capture handoff

Use this offline Python 3.12+ module from the repository root with the
[pinned factor environment](../kr_factor_ocr/README.md). No app launch,
game automation, Drive API, scheduler or credentials. Use one trusted
operator and a dedicated, access-controlled local state directory outside
Git, installed modules, source and model trees. Keep every path, JSON
response, draft, ZIP and ledger private. No automatic deletion or reset.

## Select once, resume by source

Use absolute paths in a private UTF-8 plan. Start with these fields,
substituting the actual authorized paths.

```json
{
  "active": "R:/private/kr/storage/chara_detail/active",
  "state": "R:/private/handoff",
  "config": "R:/private/factor-settings.json",
  "sources": []
}
```

Create the empty state directory once and reuse it across batches.
Use the adapter's [flat settings](../kr_factor_ocr/APP_PROTOCOL.md)
with pinned model, master, factor module and version. If configured,
interpreter and adapter must point at the running Python and this
checkout's factor adapter. Use a private settings copy. Never change the
installed configuration just to pass preflight.

```sh
python -B -m tool.kr_capture_handoff discover --plan plan.json
python -B -m tool.kr_capture_handoff prepare --plan plan.json
python -B -m tool.kr_capture_handoff review-status --plan plan.json
python -B -m tool.kr_capture_handoff run --plan plan.json
```

1. Inspect discovery output and skipped folders. Confirm KR origin and ownership
   independently. The native region can be Japanese. Copy only authorized
   source keys to `sources` (1 to 128). Each key covers eight required original
   files across the three tabs and the optional trainee thumbnail when present. A change produces a new key. Discovery
   covers every date and reports the packaging batch when known. Before
   first use supply previous reviewed record file paths in `prior_exports`.
   Discovery cannot know unregistered history. Never select all by default.
2. Prepare preflights fresh OCR and loads existing work instead of rerunning
   it. To adopt an existing session supply `existing_reviews` mapping the
   source key to its absolute working directory. An incomplete session fails
   closed. Preserve it and investigate before explicitly selecting other work.
3. Use the returned working directory and discovered capture path with
   the existing adapter's load and save-review operations. Inspect the entire
   factor image, boundaries, every name and star crop and resolve owner
   questions per the [review guide](../../docs/kr-factor-app.md#ocr-review-and-export).
   Keep SID 0. No suggested row is auto-confirmed. Review-status loads
   drafts without OCR. Run resumes through validation and returns the
   batch digest and each reviewed record digest before identity input.
4. Verify headers and supply observations as below. Verify and package
   require existing work and use the same review validator, derived-record
   projection and byte encoding as factor export. The export stays in
   memory until packaging. Run combines preparation and packaging.
   A verified record hash is a digest of the exact exported bytes,
   distinct from the source key and batch digest.

Exit 0 means the requested step succeeded, 2 means a pending stage
(including a recorded send intent), 1 means an operational error.
Invalid command syntax uses argparse's exit 2 with no JSON result.

## Identity and duplicate evidence

Add these fields to the plan, replacing all examples. Use the exact shared
KR schema-2 snapshot and its independently obtained digest. Eligible active
records use format 2.0.0 and owned `Standard` or `InheritanceOnly` metadata. Discovery treats an omitted
`record_type` as legacy Standard and preserves the omission. Check `skipped`
for rejected friend, null or unsupported types. Keep the original layout.
Confirm the visible name and outfit from the original header, including punctuation.

```json
{
  "lookup": "R:/private/shared.sqlite3",
  "lookup_sha256": "<lookup SHA-256>",
  "card_list": "R:/private/character_card_info.json",
  "card_list_sha256": "<reviewed ordered list SHA-256>",
  "provenance": {
    "batch": "<batch digest>",
    "mode": "session",
    "recognizer_version": "<exact version>",
    "basis": "<reviewer and capture continuity evidence>",
    "before": "<pre-session list digest>",
    "after": "<post-session list digest>"
  },
  "observations": {
    "<source key>": {
      "record_sha256": "<reviewed record digest>",
      "position": 1,
      "character_name_ko": "<reviewed character>",
      "outfit_name_ko": "<reviewed outfit>",
      "basis": "<reviewer and header check>"
    }
  }
}
```

For position zero include the [representative prediction](../kr_representative_identity/README.md)
in the observation. The operator attests historical measurements and approval.
The program checks bindings, not whether the operator actually observed them.
Under [#63](https://github.com/The-team-seomin3/umacapture/issues/63),
an installation route replaces before/after with mode `installation`,
`baseline_list`, `baseline_model`, `continuous_fresh_process: true` and
a top-level `character_model` path. Check version continuity at installation
and handoff. Only with explicit approval for this batch may mode `owner`
and a nonempty `approval` reference replace the historical digests. Keep
the batch, recognizer version and basis in all modes. Without sufficient
evidence keep the batch pending or use the separate authorized factor-only flow.

For Standard records supply optional `numeric_reports` keyed by source with `path` and `sha256`
of the verified complete numeric review. For historical comparisons,
`verified_numbers` maps exported record digests to six reviewed integers
(score, speed, stamina, power, guts, intelligence). Otherwise native values
are comparison hints only. Numeric evidence never edits exported stats.

Inheritance-only captures carry placeholder numbers. They never participate
in score/stat matching on either side, including earlier packages and prior
exports. Omit their numeric reports and verified numbers. Supplied values
are ignored and never certified. Their ordered-factor flags carry
`numbers: null`. Two Standard records still compare even when all six values
are zero.

Exact record and capture-identity matches block duplicate export across both
layouts. Ordered factor matches across any layouts or equal Standard
six-number tuples require `repeat_review` mapping
each flagged source to an object with a nonempty `basis` and `comparison`.
Copy the complete corresponding `possible_repeats` value into `comparison`
only after checking the listed peer digests, reasons and incoming export.
Changed matches require fresh review. Previously packaged Standard verified numbers
are reused by export digest. Preserve distinct observations.
Only Linux inventory review can link repeats. Absence of a flag is not proof
of uniqueness.

## Package and delivery

```sh
python -B -m tool.kr_capture_handoff verify --plan plan.json
python -B -m tool.kr_capture_handoff package --plan plan.json
python -B -m tool.kr_capture_handoff status --plan plan.json
python -B -m tool.kr_capture_handoff record --plan plan.json --stage upload_pending --sha256 DIGEST --evidence LOCAL_REFERENCE
```

Verify builds and checks the ZIP in memory. Package stages it under the
batch digest and checks readback. Repeated identical publication preserves
the archive. Keep locks and partial output after an interruption for diagnosis.
Use status for a previously packaged batch. Keep its original source selection.
Never modify a published package. The private ZIP contains `records.zip`,
`character_card_info.json`, `bridge.json`, `observations.json` and
`owner-identity-receipt.json`. The inner digest binds observations and
the exact record bytes provide Scout capture keys.

Record each milestone once with the outer digest and a private evidence
reference. Use a local filesystem (hard links required on POSIX). An interrupted
write can leave a private temporary file. Only published events count.
The ledger records operator attestations, not independent checks
of external services. Do not include credentials. In order:

1. Record `upload_pending` before upload. With authorization verify the
   destination and permissions, upload privately and read back the hash
   before recording `uploaded`.
2. Record `delivery_pending` before sending the private link and digest
   to the verified Evaluator chat. Record `delivered` after confirmation.
   For either pending state reconcile the remote outcome before any retry.
3. Record `evaluator_verified` only after Linux Scout import, factor baseline,
   identity producer and actual CLI readback with row and identity counts.
4. Record `inventory_published` after the verified inventory and receipt
   are registered and current. Record `completed` after successful Parent
   Advisory delivery per the [intake guide](https://github.com/The-team-seomin3/uma-parent-evaluator/blob/master/docs/owned-parent-factors.md#completing-a-new-owned-capture-intake).
   Keep acceptance separate from subsequent scoring.

Run synthetic tests from the repository root with
`python -B -m unittest discover -s tool/kr_factor_ocr -p test_kr_capture_handoff.py`.

## Designate and reuse a KR factor SID mapping

Recognition designates one complete adapter for the module that produced the
captures. Follow [#139](https://github.com/The-team-seomin3/umacapture/issues/139)
and the [Scout v1 adapter format](https://github.com/The-team-seomin3/uma-parent-scout/blob/ebee1aaa442ddb35de20f0eed1255653fd2bf6be/docs/owned-factors.md#explicit-module-mapping-adapter).

1. Check the module version against the records and verify the exact
   `version_info.json` and `factor_info.json` bytes against the evidence for
   those captures. A version label alone cannot identify a same-version
   replacement. Stop if the producing module cannot be established.
2. Generate schema version 1 with a versioned `mapping_namespace`. For every
   source `factor_info.json` row copy `sid` and use the producer's `gid` as
   `representative_factor_id`. Include SID 0. Read the adapter back and
   compare the entire SID-to-ID relation with the source. Reject missing,
   extra or duplicate SIDs and invalid or conflicting IDs. A batch subset or
   diagnostic map cannot establish module-wide coverage.
3. Record the module version, namespace, source digests, derivation and
   exact adapter SHA-256 in the private designation evidence. Preserve
   previous artifacts. Revalidate changed module bytes, including when a
   release reuses a version label.
4. Check lookup compatibility separately from adapter completeness. Keep
   entries with no row after a successful query against the designated KR
   master. These are unreleased for that snapshot. A failed query or an
   ambiguous result supplies no release evidence. A missing or ambiguous
   lookup for an observed SID leaves its affected conversion unresolved.
   Check the actual selected row at the observed star level.
5. For the [direct Capture to Evaluator handoff](https://github.com/The-team-seomin3/umacapture/issues/63),
   record the matching module version, mapping namespace and adapter digest
   privately for the batch. Reuse the same verified bytes. Supply a missing
   or changed adapter only through an authorized private handoff. Keep these
   bindings alongside the package and use the exact prepared KR lookup and
   its matching receipt for receiver checks.

Scout compatibility is checked separately with a dry-run on the final archive.
For the six rebuilt InheritanceOnly records, [Scout #151](https://github.com/The-team-seomin3/uma-parent-scout/issues/151)
tracks repeat checks against existing inventory and verification of the 79
observed SIDs and 481 rows, including group order, stars, selected IDs and
SID 0. Producer designation and a successful dry-run are separate from
operational admission. Report only aggregates on GitHub.

## Representative load receipts

For new live KR Windows captures only, the representative factor-tab character
session takes an in-memory ONNX buffer. Each successful load gets a generation
ID. Its version comes from the load snapshot. The ordered card file is a
separate mapping snapshot parsed at that time. The receipt does not describe
the Flutter label cache, the campaign family-tree session or other models.
Replacing files on disk cannot update a running session's receipt. Register
a changed pair and restart before relying on a new generation.

Keep `storage/kr_recognition/<record ID>/recognition-provenance.json`
private. Preserve the directory including any interruption or regeneration
markers. Keep it separate from the ordinary record and ZIP. Record the SHA-256
of the complete receipt and its generation at intake against the matching
discovered source. In the existing installation plan, add this top-level
object with exactly one pin per selected original.

```json
{
  "runtime_receipts": {
    "root": "R:/private/kr/storage/kr_recognition",
    "pins": {
      "<discovered source digest>": {
        "generation": "<load UUID>",
        "sha256": "<lowercase receipt SHA-256>"
      }
    }
  }
}
```

If the live KR desktop app found a unique parent on **initial admission**,
keep both additional private files in that directory. The app saves the
exact original as `native-record.json` before persistence. After reading back
the intended bytes it creates `admission.json` once, binding the native
receipt digest to the exact persisted record digest. Add
`"admission_sha256": "<lowercase SHA-256 of admission.json>"` alongside
`generation` and `sha256` in that source pin. The source key still comes
from discovery on the persisted record. Without an admission write, leave
the pin unchanged and retain just the native receipt.

The verifier checks both ends of the transition. Only the first assignment of
`metadata.record_id.parent1` or `parent2` and its optional
`metadata.relation_bonus` can differ in the JSON content. Never refresh
the admission proof for a later parent match, a manual resolution or a
regeneration. A partial pair blocks verification. Neither private file
belongs in an ordinary export or the handoff package.

Use the same plan for `verify` and `package` or `run`. Check
`runtime_receipts_verified` in the successful local result against the
selected count. Discovery, review and ledger status do not verify receipts.
Missing, extra, interrupted, stale or regenerated evidence blocks this check.
The recognizer reserves the directory once. Regeneration marks it before
writing and retains the first receipt. Any later edit, including inheritance
changes, invalidates the bound persisted bytes. An ordinary capture can still
succeed without a receipt. Never synthesize one or remove a failed check to
claim verification. For eligible legacy inputs keep using the independently
authorized procedure without this option.

This checks consistency under private local custody. It cannot detect a
coordinated rewrite of evidence and trusted pins. Require the independently
registered version, ordered list and model together, including for same-version
replacements. Keep [#63](https://github.com/The-team-seomin3/umacapture/issues/63#issuecomment-7674990213)
effective-time, fresh process and continuity checks, visible header review,
KR lookup, bridge and actual Evaluator checks. Neither the private receipt
nor its pins are added to the handoff ZIP. Source keys, reviewed record bytes
and prior packages retain their existing semantics.


For the synthetic cross-runtime regression on Linux with the pinned Flutter
SDK already prepared, run from the repository root in the Python environment
used for the handoff tests. The test runs the actual completion listener and
feeds its output into the synthetic handoff CLI fixture.

```sh
PYTHONPATH=tool/kr_factor_ocr KR_ADMISSION_FLUTTER=1 python -B -m unittest test_kr_capture_handoff.Handoff.test_initial_admission
```
