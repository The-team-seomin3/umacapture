# Korean campaign OCR

Run this producer on a completed Korean three-tab capture. It reads the saved campaign image at its original resolution, identifies the Korean field labels, and resolves race names against the KR master and the installed race-title table. It uses the same Python runtime and pinned Korean PP-OCRv5 model as the [factor reader](../kr_factor_ocr/README.md).

From the repository root:

```powershell
python tool/kr_campaign_ocr/kr_campaign.py --capture <capture-dir> --module <module-dir> --config <recognizer.json> --master <KR-master.mdb> --master-sha256 <KR-master-digest> --model <Korean-PP-OCRv5-model.onnx> --output <new-private-folder>
```

Supply the raw Korean game master with race, course and localized name tables, the capture's module directory (version info, labels and race title info), and its recognizer configuration. The capture directory must contain the native record, prediction history, campaign geometry and campaign image. Use the stitched full-width layout. Select Korean captures explicitly: legacy KR installations can write JPN metadata. The ordinary Japanese capture path and the factor review tool have separate entry points.

* Exit 0 writes a diagnostic `campaign-review.json` and a separate native-shaped `record-kr-campaign.json`. Changes are limited to fans, scenario ID, training date and race title SIDs. Race order and native placings are retained. The original capture stays in its original location. The standalone CLI writes to the requested output directory. For automatic capture and historical correction in the KR Hall of Fame grid, use the [in-app campaign queue](../../docs/kr-factor-app.md#hall-of-fame-campaign-correction).
* Exit 2 writes the diagnostic for an incomplete result. Read each field's status and evidence and each race's OCR title, grade, candidate IDs and placing. A missing value differs from a confirmed zero.
* Exit 1 indicates an input, binding or execution error. Always choose a fresh output directory. The diagnostic is written last and binds a completed record to its SHA-256.

The scenario reader uses versioned Korean titles or unique canonical title lines. It resolves the matched canonical title against the supplied ordered module. Race names use full and abbreviated Korean master names. Where a name and grade indicate multiple races, the visible venue can resolve a unique race. Unsupported badges, missing fields and ambiguous identities leave the derived record pending. The known G1 count counts visible G1 badges on winning rows. The complete count additionally requires the visible race/win summary to agree and all winning badges to be classified. Completed output also checks this count against canonical G1 tags. Title-filtered counts require the resolved title SIDs.

For a failed badge reading, the reader accepts the observed extra stroke on a green G3 badge, orange Pre-OP, or a leading bracket on orange OP only when one exact title entry corroborates the grade category. For a recognized G3 badge with no initial title match, it retries the title once without vertical padding. The diagnostic retains both OCR readings. The retry requires one exact G3 catalog entry. For an observed G1 with no initial match, the two known near-readings of 벚꽃상 can resolve only when the original crop has three separated syllables at the supported capture scale, the first shows the distinguishing cap and split feet of final ㅈ, and the catalog contains one exact G1 identity. The diagnostic retains the original reading and records the pixel evidence.

Run `python -B -m unittest discover -s tool/kr_campaign_ocr` in the KR Python environment for focused regression tests.
