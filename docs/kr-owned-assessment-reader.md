# Read saved KR owned assessments

This offline library is the App slice of [#147](https://github.com/The-team-seomin3/umacapture/issues/147).
It has no production callers. The Hall of Fame score columns and report picker
remain a separate UI integration.

## Inputs

- Select the existing private **full** Evaluator owned single-parent report.
  Use the JSON containing `entries`, `unavailable` and `shortlist`. A shortlist
  export, pair report or rental snapshot cannot supply scores.
- Read the private version 1 binding index produced by the [explicit Recognition
  handoff command](../tool/kr_capture_handoff/README.md#build-a-private-observation-binding-index).
  Its bindings carry `source_sha256`, `capture_key` and
  `package_batch`. The separate conflict set blocks ambiguous source snapshots.
  A package batch identifies the producing handoff. Evaluator observation
  `batch_id` identifies an inventory input and is checked against report sources.
- Supply the exact current owned capture snapshot. The reader hashes the eight
  required handoff files and also hashes `trainee.jpg` if supplied. The enclosing
  digest uses sorted file names, Python default JSON separators and a terminal
  LF, matching `tool/kr_capture_handoff/identity.py`. The reviewed capture key
  comes from the verified index and can have different bytes from the original.
  A changed or incomplete snapshot cannot inherit a previous match. An archive
  lacking the required original files cannot furnish this snapshot.
- For an inventory-backed report, supply the existing inventory verification
  receipt bytes. Its file digest, confirmed verification, output/manifest pins
  and aggregate coverage must agree with the report. For a direct report,
  provide the trusted exact dataset SHA-256 as `expectedInputSha256`. If an
  existing trusted run receipt identifies the exact report file, pass its
  `expectedReportSha256` as well.

The known contexts are Kyoto CLASSIC 10807 Engine 1, Loves Only You late v6
(direct or inventory-backed), and Gentildonna pace v2 (direct). The reader
checks the full context, verifies `report_id` against the producer's sorted JSON
token sequence, and returns the report and input digests. Keep the original CLI
JSON key order and numeric spellings when handling the file. Evaluation time
and engine source revision remain unknown unless separately supplied by
verified evidence. File timestamps do not establish freshness.

## Local library use

```dart
final index = KrOwnedBindingIndex.read(bindingIndexBytes);
final assessment = KrOwnedAssessmentReader.read(
  reportBytes: savedAssessmentBytes,
  inventoryReceiptBytes: savedInventoryReceiptBytes,
  bindings: index,
  context: KrOwnedAssessmentContext.lovesOnlyYouV6,
);
final current = KrHandoffSourceSnapshot.fromFiles(exactCurrentCaptureBytes);
final result = assessment.lookup(current);
```

The caller supplies a stable snapshot read from the intended current capture
and handles `FormatException` as unavailable input. The library does no file
discovery or writes. Keep report/receipt bytes and the index local. Read them
again explicitly to change contexts or refresh saved data.

For an explicitly covered observation, the two bounds retain the stored
numbers and accept zero. Shared results apply only to listed observations.
Qualification, rank and source guards remain independent of the interval.
Missing, unavailable, inverted, malformed, conflicting or uncovered results
return no bounds. An unbound current snapshot can be new or changed. The
reader has no basis to distinguish the two by name, UUID, card or a similar
record and provides no training-score fallback.

## Synthetic verification

Run `flutter test test/kr_owned_assessment_reader_test.dart` with the pinned
Flutter SDK. The fixture follows the existing Evaluator `kyoto_cli.py` report,
`kyoto_inventory.py` observation and `owned_standalone.py` receipt shapes at
[`e9be54b`](https://github.com/The-team-seomin3/uma-parent-evaluator/tree/e9be54b10983d32b3e1fbabec2a28cab996b6d12).
Python JSON serialization supplied the saved report identity, receipt pins and
capture snapshot hashes. The fixture uses synthetic values and includes an
exponent-form interval as a cross-language serialization check. No real
score coverage or installed display behavior is established by these checks.
