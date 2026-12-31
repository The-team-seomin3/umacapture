# Offline representative identity

The Recognition Team prepares a companion evidence file for the existing Sapporo
Engine 1 owned-parent reader, target `106803`. This tool uses reviewed capture
evidence and an approved card-position bridge. It does not generate a bridge or
prove which module the capture loaded. Keep the inputs and detailed receipt private.

## Capture verification before handoff

Capture Data Team verifies the visible character and outfit against the shared
KR lookup and records the evidence for each capture. For the installation route
under [#63](https://github.com/The-team-seomin3/umacapture/issues/63):

1. At installation or replacement, follow the [module change procedure](../../docs/windows-ocr-variants.md#coordinate-a-kr-recognizer-module-change).
   Record the installed recognizer version from `version_info.json` and both
   SHA-256 digests privately before the next capture. A replacement requires
   a new baseline even when the version is unchanged.
2. The owner starts a fresh KR process after the baseline takes effect, captures
   normally and closes the app. Keep the module unchanged through handoff.
   The [existing installation baseline](https://github.com/The-team-seomin3/umacapture/issues/63#issuecomment-7674990213)
   covers only eligible new sessions. The owner needs no per-session agent call.
3. At handoff, check that the fresh start and continuity are documented. Hash
   `character_card_info.json` and `character/prediction.onnx` once for the batch,
   compare both with the baseline and match every `metadata.recognizer_version`
   to the installed and baseline versions. Check the ordered list against the
   bridge's `card_list_sha256` and the shared lookup against `kr_lookup_sha256`.
   Use the [installation evidence fields](../kr_capture_handoff/README.md#identity-and-duplicate-evidence)
   for the private handoff. For position zero, retain the positive prediction
   evidence described below.

If a check fails or evidence is missing, withhold representative identity.
Use the separately authorized factor-only route where applicable. The
[November 22 exception](https://github.com/The-team-seomin3/umacapture/issues/63#issuecomment-7166283685)
applies only to those two records. Check the ordered list against the
[pilot digest](https://github.com/The-team-seomin3/umacapture/issues/63)
and verify the bridge and lookup bindings before using identity. Evaluator
checks the Scout receipt's lookup ID against the evaluation lookup and records
the producer commit, lookup ID, identity counts and loaded identities privately.

## Prepare and check the identity evidence

1. Run the pinned Evaluator `rank-sapporo-parents` with the final Scout
   `--owned-input`, its `--factor-lookup`, and the bound master and mapping arguments.
   Save the successful JSON output without `--role-evidence`.
2. Prepare the reviewed inputs. The record ZIP must contain the exact JSON
   records corresponding to Scout's `sha256:…` capture keys. Use the actual
   ordered `character_card_info.json` bytes from the reviewed list. The bridge
   is a JSON object with `schema_version: 1`, `card_list_sha256`,
   `kr_lookup_sha256` and `entries` containing unique `position`, `card_id`,
   `chara_id` and review `basis`. Use SHA-256 of the exact file bytes in hex.
   A reviewed bridge can cover only part of the list.
3. Supply reviewed observations as a JSON object with `schema_version: 1`,
   `records_sha256` for the record ZIP, `card_list_sha256` and `entries`.
   Each row has a `capture_key`, stored `position` and review `basis` describing
   how the representative was bound to the record and list. A reviewer can
   report `state: "unknown"` or `"conflict"` with a reason in `basis`.
   For position 0, a confirmed observation also requires a normalized
   `factor_tab_prediction` from the reviewed representative `character` entry.
   Copy its `icon`, `character` (native `chara`) and `card`, and provide
   `rect_xyxy: [left, top, right, bottom]` and `image_wh: [width, height]`
   in original image pixels. An anchor miss leaves no such prediction and a
   default zero is withheld. A prediction mismatch or invalid rectangle is a
   conflict. The reviewer must associate the prediction with the record and
   source image before supplying it.
4. Prepare the sidecar in a new private directory.

   ```sh
   python3 -B tool/kr_representative_identity/prepare_role_evidence.py \
     --scout-input owned-parent-factors.json --baseline evaluator-baseline.json \
     --records captures.zip --card-list character_card_info.json \
     --kr-lookup master.sqlite3 --bridge bridge.json --observations observations.json \
     --output new-evidence
   ```

5. Rerun the **same Evaluator invocation** with
   `--role-evidence new-evidence/role-evidence.json`. Confirm the expected
   character restriction and unchanged factor terms and scores. Use
   `identity-receipt.json` to account for every candidate, including unknown and
   conflict rows. A successful preparation can produce partial identity coverage.
   A batch is fully identity-ready only after all intended identities are
   confirmed and the reader succeeds.

The tool reads existing artifacts offline and does not alter capture records,
factor rows, or the reviewed KR export. Recognition-time evidence retention and
archive verification are separate work under [#48](https://github.com/The-team-seomin3/umacapture/issues/48).

Run the focused tests with
`python3 -B -m unittest discover -s tool/kr_representative_identity -v`.
