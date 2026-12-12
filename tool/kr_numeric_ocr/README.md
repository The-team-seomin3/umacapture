# Korean score and five-stat reader

Use a completed Korean skill capture with its original record and prediction history. The app uses the saved score and status rectangles. The reader checks the six prediction labels against the stored native values, then runs the pinned Korean OCR model on each original rectangle and a vertically padded view. The two views use the same model. A field is resolved when both produce the same nonnegative integer with at least 0.90 recognition confidence on each view. If the first two OCR strings agree but only one view meets the confidence threshold, the reader widens the padded view by one pixel per side and requires a second confident matching value. If that view still gives the same text below the minimum, one horizontal view can corroborate it. A repeated numeric string ending in lowercase l triggers two digit-focused pixel crops. Both retry crops must return the same valid integer at 0.90 or above. Disagreement or insufficient corroboration leaves the field unresolved. Scores may include thousands separators. Confidence and agreement alone do not measure the error rate on unseen captures.

From the repository root, using the [KR factor OCR Python environment](../kr_factor_ocr/README.md):

```sh
python -B tool/kr_numeric_ocr/kr_numeric.py --capture CAPTURE_DIR --model KOREAN_MODEL --output NEW_DIR
```

The output directory must be new and outside the source capture. The file `numeric-review.json` records the SHA-256 of the skill image, prediction history, original record and model. Each field includes the original integer, all attempted OCR strings, its status and the resolved integer or null. The optional `reading_evidence` array pairs every string in `readings` with its exact `text`, view `role` and OCR `score`. Initial `original` and `padded` views precede any `wider` and `horizontal` retries or the `digit` and `digit_shifted` pair. Scores apply only to that view. Historical text alone has no measured score.

Exit code 0 means all six resolved, 2 means some fields are pending, and 1 indicates invalid inputs or execution failure. This command writes a separate report. Management rank uses the verified evaluation score and the installed rank borders. The stored trainee badge remains available in the original record.
