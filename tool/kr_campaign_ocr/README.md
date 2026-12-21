# Korean campaign OCR

Run this producer on a completed Korean three-tab capture or an owned InheritanceOnly capture. It reads the saved campaign image at its original resolution and identifies the Korean field labels. Standard captures also resolve race names against the KR master and the installed race-title table. It uses the same Python runtime and pinned Korean PP-OCRv5 model as the [factor reader](../kr_factor_ocr/README.md).

From the repository root:

```powershell
python tool/kr_campaign_ocr/kr_campaign.py --capture <capture-dir> --module <module-dir> --config <recognizer.json> --master <KR-master.mdb> --master-sha256 <KR-master-digest> --model <Korean-PP-OCRv5-model.onnx> --output <new-private-folder>
```

Supply the raw Korean game master with race, course and localized name tables, the capture's module directory (version info, labels and race title info), and its recognizer configuration. The capture directory must contain the native record, prediction history, campaign geometry and campaign image. Use the stitched full-width layout. Select Korean captures explicitly: legacy KR installations can write JPN metadata. The ordinary Japanese capture path and the factor review tool have separate entry points.

* Standard exit 0 writes a diagnostic `campaign-review.json` and a separate native-shaped `record-kr-campaign.json`. Changes are limited to fans, scenario ID, training date and race title SIDs. Race order and native placings are retained. Standard exit 2 writes only the incomplete diagnostic. The original capture stays in its original location.
* Owned InheritanceOnly writes a field-only `campaign-review.json` with `schema_version: 1`, `record_type: "InheritanceOnly"`, `complete`, `fields`, and `inputs_sha256`. Its only fields are `scenario` and `registration_date`; exit 0 means both resolved and exit 2 means either remains unresolved. It never creates a derivative, race counts, fans or other unavailable values. The label boxes are read from the original pixels even when native field classes are unknown.
* Exit 1 indicates an input, binding or execution error. Always choose a fresh output directory. The diagnostic is written last and binds a Standard derivative to its SHA-256 if present. For automatic capture and historical correction in the KR Hall of Fame grid, use the [in-app campaign queue](../../docs/kr-factor-app.md#hall-of-fame-campaign-correction).

Both record types expose `fields.registration_date` only when a unique visible
`등록일` label is read and its corresponding calendar date parses to
`YYYY/MM/DD`. A missing, duplicated or unreadable label/value stays unresolved.
The producer does not use the capture date or stored training date for that
field. Standard preserves the previous `trained_date` report and derivative
behavior (the historical campaign reader used the same visible registration
label); the explicit registration field is separate for management display.
The InheritanceOnly layout accepts the exact visible `선택 시나리오` label
as well as `육성 시나리오`; duplicate scenario labels, including one of
each, remain unresolved. The Standard label interpretation is unchanged.
A confirmed scenario ID of 0 is valid, including for InheritanceOnly. An
unresolved scenario carries null, including when the native record's ID is 0.

The scenario reader uses versioned Korean titles or unique canonical title lines. It resolves the matched canonical title against the supplied ordered module. Race names use full and abbreviated Korean master names. Where a name and grade indicate multiple races, the visible venue can resolve a unique race. Unsupported badges, missing fields and ambiguous identities leave the derived record pending. The known G1 count counts visible G1 badges on winning rows. The complete count additionally requires the visible race/win summary to agree and all winning badges to be classified. Completed output also checks this count against canonical G1 tags. Title-filtered counts require the resolved title SIDs.

New race rows include `ocr_scores` keyed like the raw text fields
(`ocr_title`, `ocr_badge`, and, when attempted, `ocr_title_retry` or `ocr_course`).
An absent or null score is unavailable. A measured zero remains zero. The scores
describe individual OCR readings, independent of grade inference or title lookup.

For a failed badge reading, the reader accepts the observed extra stroke on a green G3 badge, orange Pre-OP, or a leading bracket on orange OP only when one exact title entry corroborates the grade category. For a recognized G3 badge with no initial title match, it retries the title once without vertical padding. The diagnostic retains both OCR readings. The retry requires one exact G3 catalog entry. For an observed G1 with no initial match, the readings 벗꽃상 and 벌꽃상 for 벚꽃상 can resolve only when the original crop has three separated syllables at the supported capture scale, the first shows the distinguishing cap and split feet of final ㅈ, and the catalog contains one exact G1 identity. For 빛꽃상 the same requirements apply, and the reader additionally requires a 656-pixel-wide image, clear crop margins, the left arm of ㅓ (including an isolated one-row bridge to ㅂ with clear intervening pixels immediately above and below) and a clear central gap above the ㅈ cap. The diagnostic retains the original reading and records the pixel evidence.

Run `python -B -m unittest discover -s tool/kr_campaign_ocr` in the KR Python environment for focused regression tests.

### Race strategies

Each race in `campaign-review.json` includes `strategy` (0 도주, 1 선행, 2 선입, 3 추입, or null).
The reader uses the four fixed style names next to the aptitude grades on the same campaign image.
It checks the saved race rectangle against its turn, race order and native prediction, fits the two
syllables to a common size and compares both the full word and its halves within one pixel of alignment.
A missing reference, ambiguous match or unsupported layout leaves the strategy unknown. The original
strategy label is used only to verify row binding. An unverified first race cannot be replaced by a
later race or a majority vote. The KR management and statistics views require verified race coverage
and the first row. Strategy availability is independent of the exit code and title/grade completion.
The native-shaped derivative retains the native strategy fields. Use the review report for corrected
strategies. The retained evidence covers three actual race labels at 656 px. Real 추입 race validation
is pending. The four header words provide the comparison references even on a single-strategy capture.


### KR green skill catalog for reviewed white factors

Run the standalone helper against the pinned raw Korean master, for example:

```sh
python -B tool/kr_campaign_ocr/green_factor_catalog.py --master /private/master.mdb --master-sha256 <pin>
```

Exit 0 prints one JSON object with `version: 1`, `master_sha256`, `known`
(sorted unique skill GIDs with a uniquely readable icon and localized name),
and `green` (the subset with icon IDs 10000–19999 inclusive or 20181, matching
the KR green skill reader). A GID outside `known` is unresolved; do not treat
an absent, conflicting or invalid link as confirmed non-green. This helper
only classifies KR skill IDs; the caller applies the module factor-to-skill
link to reviewed ordinary white factors. It uses the raw master read-only,
checks its supplied digest before and after reading, and emits no catalog on
exit 1. It neither reads nor modifies capture or review files.
