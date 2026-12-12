# Korean Green Skills reader

The KR Hall of Fame uses the saved skill tab to check each skill icon and identify visible green skills against the configured Korean game master. The native capture remains the source of the original record and predictions.

Run the reader in the same Python environment as the [offline Korean OCR tool](../kr_factor_ocr/README.md).

```sh
python -B tool/kr_green_skill_ocr/read_green_skills.py --capture-dir CAPTURE_DIR --kr-master KR_MASTER_MDB --master-sha256 KR_MASTER_SHA256 --model KOREAN_OCR_MODEL --output-dir NEW_PRIVATE_DIR
```

The capture directory must contain the matching `skill.png`, `prediction.json` and `record.json`. Choose a new output directory outside the capture. The reader writes `green-skill-review.json` with the input hashes and the outcome for each native skill position in order. Verified names and skill IDs use the Korean game master namespace. Exact name lookup accepts either middle-dot spelling (· or ・) and retains the spelling of the unique master entry. The catalog includes green heart icon 20181. Circle tiers require a reading from the suffix pixels. When the initial mask cannot identify a tier, a double-ring retry requires the two lighter masks to agree on both the double ring and its starting column.

The optional `name_evidence` at each position contains ordered `readings`
(original and padded text with individual scores when attempted), the separate
visual `suffix` and the lookup or skip `reason`. Never infer the raw text from
a resolved name. Reports without this metadata remain readable under the
existing source and reader binding checks.

A confirmed green icon establishes presence even when its name is unresolved. Absence requires complete coverage, with all positions confirmed non-green. Exit code 0 means all positions and green names were resolved, 2 means the report contains a partial result, and 1 means the reader could not produce a usable result.

Run the focused tests with `python -B -m unittest discover -s tool/kr_green_skill_ocr -v`.
