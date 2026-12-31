# Private KR capture handoff

Use this offline Python 3.12+ module from the repository root with the
[pinned factor environment](../kr_factor_ocr/README.md). No app launch,
game automation, Drive API, scheduler or credentials. Use one trusted
operator and a dedicated, access-controlled local state directory outside
Git, installed modules, source and model trees. Keep every path, JSON
response, draft, ZIP and ledger private. No automatic deletion or reset.

## Build a private observation binding index

Use the offline `binding-index` command to link explicitly selected
Standard or InheritanceOnly originals to reviewed capture keys in retained
handoff ZIPs. The new package writer already supplies the required receipt
fields. This operation needs neither a registration nor a delivery state.

Create a private plan containing absolute paths and the already verified
SHA-256 of each approved handoff ZIP.

```json
{
  "captures": ["R:/private/kr/storage/chara_detail/active/example"],
  "packages": [{"path": "R:/private/handoff/example/handoff.zip", "sha256": "<verified digest>"}]
}
```

From the repository root, run the following with a new private output file.

```sh
python -m tool.kr_capture_handoff binding-index --plan /private/plan.json > /private/bindings.json
```

Use stdout as the index only after exit 0. The command never writes to
the capture store, package, registration or ledger. The index carries
`schema_version: 1`, a `bindings` array of `source_sha256`,
`capture_key` and `package_batch` objects, and a `conflicts` array of
source digests. It contains no paths, names or record values. Keep it private.

The source key is the existing handoff snapshot digest: SHA-256 of the
ordered-key JSON map of the eight required named file digests and optional
`trainee.jpg` digest, serialized by `identity.encode` with normal JSON
spacing and a trailing LF. The capture key is `sha256:` plus the digest of
the reviewed `record-kr.json`. The package batch identifies the producing
handoff and is distinct from the Evaluator inventory batch. Match scores
only through explicit assessment observation keys.

Legacy receipts missing a complete source binding and sources without
an exact match contribute no entry. Identical package entries collapse.
Distinct capture key or package batch matches for one source are listed
in `conflicts` and withheld. A damaged or mismatched pin fails the run.
Rebuild the index after source changes and leave unavailable scores blank.
The command performs no scoring.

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
   memory until packaging. Run combines preparation, packaging and certified finalization.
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
of the numeric review. A bound incomplete report is excluded from numeric
comparison attestation. For historical comparisons,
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
python -B -m tool.kr_capture_handoff run --plan plan.json
python -B -m tool.kr_capture_handoff status --plan plan.json
python -B -m tool.kr_capture_handoff record --plan plan.json --stage upload_pending --sha256 DIGEST --evidence LOCAL_REFERENCE
```

Verify builds and checks the ZIP in memory. Package stages it under the
batch digest and checks readback. Repeated identical publication preserves
the archive. The default `run` additionally requires the field inputs below
and returns `handoff_ready` only after the supplier certificate and local
receiver compatibility check succeed. For a batch already packaged with
the same plan, use `finalize --plan plan.json`. `package` remains the
low-level archive step and is insufficient for certified upload intent.
For an independently authorized limited factor/identity delivery, explicitly
set `"delivery_mode": "factor_identity_only"` and a nonempty
`"factor_identity_only_reason"` describing the omitted display evidence.
Run returns `factor_identity_ready` for this route. Keep locks and partial output after an interruption for diagnosis.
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

1. For a new certified delivery, require `handoff_ready` before recording
   `upload_pending`. The ledger revalidates current source/reviews, package,
   certificate and local finalization receipt, and binds the intent to their
   digests. Include the archive and detached manifest in the delivery and
   communicate the approved manifest digest separately. Recheck on
   pending-intent continuation. Each invocation uses one parsed plan and
   a consistent ledger snapshot. A concurrent milestone change requires
   reloading and retrying with the current intent. Explicit limited delivery records its reason.
   Earlier milestones retain their original semantics. Record `upload_pending` before upload. With authorization verify the
   destination and permissions, upload privately and read back the hash
   before recording `uploaded`.
2. Record `delivery_pending` before sending the private link and digest
   to the verified Evaluator chat. Record `delivered` after confirmation.
   For either pending state reconcile the remote outcome before any retry.
3. Record `evaluator_verified` only after Linux Scout import, factor baseline,
   identity producer and actual CLI readback with row and identity counts.
4. Record `inventory_published` after the verified inventory and receipt
   are registered and current. Record `completed` after successful Parent
   Advisory delivery per the [intake guide](https://github.com/The-team-seomin3/uma-parent-evaluator/blob/master/docs/guides/owned-parent-inventory.md#completing-a-new-owned-capture-intake).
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
   its matching receipt for supplier certification and Scout import.

Scout compatibility is checked separately with a dry-run on the final archive.
For the six rebuilt InheritanceOnly records, [Scout #151](https://github.com/The-team-seomin3/uma-parent-scout/issues/151)
tracks repeat checks against existing inventory and verification of the 79
observed SIDs and 481 rows, including group order, stars, selected IDs and
SID 0. Producer designation and a successful dry-run are separate from
operational admission. Report only aggregates on GitHub.

### Resolve a designated mapping for Scout and Evaluator

Run this optional standard-library command from the umacapture checkout before
import. Use the exact module namespace and lowercase 64-digit adapter SHA-256
from the independently trusted private designation for this batch. Capture
must first check both source pins as above. The resolver cannot establish which
module produced a record. Do not infer the namespace from the game language.
The KR captures here use a JPN recognizer.

```sh
python -B -m tool.kr_capture_handoff.resolve_mapping \
  --namespace "$MAPPING_NAMESPACE" --expected-mapping-sha256 "$MAPPING_SHA256" \
  --cache-dir "$PRIVATE_CACHE"
```

The default is offline. On a cache miss it reads the checked-out
[public index](../../data/factor-mappings/index.json). To fetch the index
and adapter from GitHub on a miss, append `--revision "$COMMIT"` with the
full lowercase 40-character umacapture commit containing the designated
catalog. Select a trusted commit, never a moving branch. Only the public
revision and catalog paths are requested. Use a private local cache with
hard-link support. A verified cache hit needs neither the catalog nor network.

Require exit zero. Use the JSON output as follows:

- Pass `mapping` and `mapping_sha256` to the handoff plans and to Scout
  [import-batch](https://github.com/The-team-seomin3/uma-parent-scout/blob/c246f0387d1a30d83142ed93377f084c58bdf831/docs/owned-factors.md#linux-commands)
  as `--mapping` and `--expected-mapping-sha256`. Start with `--dry-run`.
- Bind Evaluator's `mapping_id` (including the `sha256:` prefix) and
  `mapping_namespace` to the same verified result. Keep each batch's own ZIP,
  prepared lookup, receipt and identity checks. Separate designation evidence
  from the archive it originally accompanied.
- On a bad cache entry, preserve it for diagnosis and retry in a fresh directory.
  Return unknown or ambiguous versions and mismatched pins to Recognition.
  Do not fall back to another version, a diagnostic file or a reformatted copy.

For a new designation add the exact LF adapter in its own directory under
`data/factor-mappings/` and one index entry per namespace. Preserve old versions.
For a same-version replacement, use a new directory, update that entry only
after revalidation, and keep the earlier commit for replay. Never commit the
private designation, hashes, module sources or capture evidence.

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
selected count. Discovery and review do not verify receipts. Certified pending-intent status rechecks them.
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

## Supplier field verification and receiver check

Normal certified delivery adds a detached, versioned JSON file and a local
finalization receipt to a private batch directory. It never changes the five ZIP members, the ledger, source records,
scores or published inventory. Existing packages remain usable by their
existing procedures. Only certify a package reproducible from the
original selected sources and matching reviews. If any required check fails,
return the reason to Capture. Never disable a pin or recreate a published
package to make an old review fit.

### Capture operator

Keep the same private plan, including history, header
observations, provenance and applicable runtime checks. Add the following
fields (synthetic example). Use the designated Scout namespace mapping
(schema 1, SID to representative factor ID) and the preparation receipt for
the same KR schema-2 lookup already pinned in the plan. Use lowercase file
SHA-256 hex from an independent authorized source. A temporary diagnostic
mapping is insufficient for acceptance.

```json
{
  "mapping": "R:/private/scout/mapping.json",
  "mapping_sha256": "<mapping digest>",
  "lookup_receipt": "R:/private/scout/receipt.json",
  "lookup_receipt_sha256": "<receipt digest>",
  "training_reviews": {
    "sha256:<reviewed exported record digest>": {
      "source_sha256": "<discovered source digest>",
      "field": "evaluation_value",
      "native": 31000,
      "checked": 31800,
      "basis": "pixels",
      "use": "display"
    }
  }
}
```

Use the exact record key and source for each observation. Inspect the original
score pixels independently before declaring display use. Keep the original
evidence privately. Do not reuse a decision for a recapture, even for the same
name and date. A software check cannot establish that a human or agent saw
the pixels. No automatic promotion follows agreement between OCR views.

| Declaration | Result |
| --- | --- |
| Omitted Standard key | Unverified, blocks certified finalization |
| `display`, `pixels`, equal integers | Same-batch verified reading |
| `display`, `pixels`, different integers | Separate display-only correction with original retained |
| `comparison`, `ocr` or `pixels`, integer | Comparison only |
| `unresolved`, `unreadable` or `conflict`, null | Keep unknown and return to Capture |
| InheritanceOnly | Omit the key, training inapplicable, date retained |

```sh
python -B -m tool.kr_capture_handoff run --plan plan.json
# Already packaged with the same plan:
python -B -m tool.kr_capture_handoff finalize --plan plan.json
```

Require `handoff_ready`. The result lists the archive, detached manifest,
their digests, the inner record digest, local finalization receipt, runtime
coverage, row counts and field claims. The receipt is local evidence of a
successful compatibility precheck and is not a new receiver format.
Review `training_complete` and per-state counts; explicit unresolved and
comparison-only declarations provide no verified display claim.
The standalone `certify` and `check-fields` commands remain available
for diagnostics and recovery. Require `supplier_checked` for standalone
certification. An interrupted write can leave a private
`.partial` file. Preserve it for diagnosis and retry the identical plan.
Only complete, byte-identical manifests are reused. Review counts and each field. A pending stage
requires the earlier review/identity/repeat procedure. All required checks
still apply. The tool checks every selected ID against the mapped group and
star, including SID 0, and pins the package, ordered IDs, mapping, receipt,
lookup, source keys and reviewed bytes in one version-1 manifest. The original
package binds the repeat decisions, numeric comparison inputs, bridge and
observations. The other five stats have no display or scoring authority.

For the initial Standard audit, prioritize the nine disagreements and check
the remaining 75 separately. Report later batches separately. The local
`ocr_diagnostic` compares source-bound complete numeric reports with
display-authorized pixel checks. Divide exact matches by pixel-checked
applicable readings. Count missing reports separately and as nonmatches.
Without references the threshold result is null. Aggregate counts across
batches before computing rates. The provisional 90% indicator never ends
agent verification. Revisit it with the owner after further capture results.

### Receiving operator

Use the authorized current manifest digest delivered through a trusted
channel. A hash found beside the file cannot establish authority or freshness.
Never select an earlier valid manifest just because it passes. Keep the
original archive and manifest together. A minimal receiver plan is:

```json
{
  "manifest": "R:/private/handoff-manifest.json",
  "archive": "R:/private/handoff.zip",
  "records_sha256": "<expected SHA-256 of the receiving batch's inner records.zip>"
}
```

Use the actual manifest filename returned by Capture. Obtain the expected
inner archive digest from the intended receiving batch independently. Add
`"require_runtime": true` where installation policy requires full runtime
coverage. Missing coverage blocks that use.

The receiver needs no supplier DB, preparation receipt, mapping file, review
session or screenshots. Existing plans may still contain those paths. They
are never opened by `check-fields`. Any supplied `mapping_sha256`,
`lookup_sha256` or `lookup_receipt_sha256` must match the approved manifest.

```sh
python -B -m tool.kr_capture_handoff check-fields --plan receiver.json --sha256 APPROVED_MANIFEST_DIGEST
```

Require `fields_checked` and use only the matching batch. Invalid, duplicate,
foreign, changed or inconsistent assertions must stop this check. Return the
specific error to Capture. A correct digest protects integrity, not the
truth of a supplier declaration. Capture certifies ordered factor IDs. The receiver checks their record coverage,
type and row counts without deriving them again. It checks field and review
bindings against the exact packaged records and enforces display permissions.
It cannot establish the correctness of an independently approved but erroneous
supplier reading or selection. Return such conflicts to Capture.
The check does not perform Scout import,
inventory repeat resolution or Evaluator acceptance.

- For an Evaluator reader that supports [archive-level field checks](https://github.com/The-team-seomin3/uma-parent-evaluator/blob/f936e2e59a261aecc7e76c3076d275f7f62b17c9/docs/guides/owned-parent-inventory.md#import-a-checked-capture-field-result),
  put the complete JSON object printed by successful `check-fields` in
  `record_archives[i].field_check` alongside `path` and `sha256` for that inner
  `records.zip` in the private inventory manifest. Use a separate checked
  result for each archive. Require the same `records_sha256`, exact capture
  coverage and matching layouts. Pin the updated manifest and prepare a new
  edition. Stop on conflicts with existing reviews and return them to Capture.
- Keep `display_corrections` inside the full result. Only a bound Standard
  pixel review of `evaluation_value` with `use=display` can show a corrected
  value. Preserve the original number, factors, scores and ranks. For a
  legacy reader, copy only the matching `training_evaluation_reviews` map
  to the same batch. Never put corrections into that map or overwrite a
  conflicting review.
- `training_complete` covers only applicable training fields. If false,
  keep unverified or unresolved fields distinct and limit use to independently
  validated purposes. Never present an unresolved number as verified.
  No training reading is expected for InheritanceOnly.
- Scout import still has its own input requirements, including a prepared
  lookup and its receipt. Before operational acceptance run Scout's inventory dry-run with the
  designated complete mapping, verify the representative bridge and
  observations through the identity producer and run the same-policy
  Evaluator baseline and readback. Report aggregate counts only. No step
  here transfers files, authorizes scoring changes or publishes a dataset.
