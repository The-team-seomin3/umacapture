# Korean Windows factor workflow guidance

The approved workflow keeps ordinary three-tab capture, Japanese recognition and
the original record writer unchanged, then uses an independent offline Korean
factor postprocessor for [MVP #5](https://github.com/The-team-seomin3/umacapture/issues/5).
Capture [#2](https://github.com/The-team-seomin3/umacapture/issues/2), factor feasibility
[#3](https://github.com/The-team-seomin3/umacapture/issues/3) and record compatibility
[#4](https://github.com/The-team-seomin3/umacapture/issues/4) are completed bounded
investigations, not requirements to repeat them or implement factor-tab-only capture.
See [implementation status](docs/implementation-status.md) for merged versus local
delivery and remaining acceptance.

Read the relevant issue and latest owner corrections first; an old issue synopsis
may precede its implementation/result comments. Task publication and research
assignments do not themselves authorize product implementation. Continue work
already authorized by the owner; stop only affected unapproved scope or decisions.
Agent-direct game capture/control and anti-cheat probing are outside the current
owner operating boundary; reuse the accepted owner-operated capture evidence.

## Team responsibilities

The owner adopted **General Team**, **Recognition Team**, **App Team** and the
existing **Collabo Team** in [#27](https://github.com/The-team-seomin3/umacapture/issues/27).
General coordinates repository integration, shared contracts, guidance and hosted CI policy.
Recognition owns capture, recognition and record production. App owns Flutter UI, local
storage and consumer/export behavior. Collabo coordinates authorized cross-repository
requests and evidence delivery. Under [#74](https://github.com/The-team-seomin3/umacapture/issues/74),
the existing **Windows Build Team** owns authorized Windows desktop builds, packaging,
package readiness, delivery and scoped Windows-only verification. Record build requests
and results on the [relevant work issue](docs/agents/teams.md#windows-desktop-build-handoff).
See the [team responsibility map](docs/agents/teams.md) for boundaries and handoffs.
Select one primary team per approved change, reuse active work and retain its
existing owner until an explicit handoff. Team names grant no new implementation,
publication, merge, deployment or private-data access authority.

## Working rules

- Converse with the user in the user's language; repository artifacts are English, except localized
  runtime strings. Use the prepared task branch and PR to `master`; no direct
  `master` commits/pushes. Commit/push only when requested, including a requested PR.
- Inspect symbols, callers and matching tests progressively. Read the C++ builders
  before generated layout JSON; inspect disputed generated fields when needed.
  A PR review starts with the exact diff and affected contracts, not a merge decision.
- Build any binary used for execution/measurement in this session from the current
  tree; rebuild after source/tree changes and confirm actual compile/link provenance.
  Never diagnose from an old executable or its output. Check tools/inputs first;
  no unprompted host installation, service access, evidence upload or game automation.
- Preserve existing Japanese DMM/Steam capture and existing stored/exported data.
  Shared recognition changes belong in `native/src/`; verify applicable existing
  Windows/web/CLI paths without expanding Korean MVP support to other platforms.
- `.notes/` is scratch, never the sole durable evidence or test dependency.
  Keep raw game/account material private.
- Use the FVM SDK pinned by `.fvmrc`. After annotated Dart/codegen-package changes,
  run `.fvm/flutter_sdk/bin/dart run build_runner build --force-jit` (`.bat` on Windows).
  Format explicit source paths at the configured 120-column width, never `dart format .`.
  If Dart changes, follow existing `lib/src/`, Riverpod/ref, central `logger`, theme
  roles and `expect` conventions. Comments describe current behavior and point only
  to checked-in repository material; do not introduce unrelated UI or refactors.
- Separate source facts, real execution, inference and unknowns. Missing inputs or
  skipped tests are not passes. Show inspected real pixels when claiming capture
  or recognition evidence; use nearest-neighbor magnification for pixel checks.

## Reading boundaries

Use the issue/file map below as the **initial content scope for the active task**.
Read its needed reference sections, symbols, callers and matching tests, not every
linked document or every file in a linked directory. For #5 start with the current
postprocessor stage and its issue handoff; native entries below describe the existing
capture/record contracts, not a requirement to reopen the PoCs or change native OCR.

- Search filenames/symbols in named task files/roots first with
  `rg --files <root> -g '<pattern>'` or `rg -n '<symbol>' <file>`, then read relevant
  spans. Do not default to whole-repository recursive searches/listings,
  full-file concatenation or dumps
  of entire directories. Stop expanding once necessary evidence/counterchecks suffice
  or a concrete blocker is identified.
- **Do not read by default:** `.claude/`; vendored/native dependencies such as
  `native/vendor/` and `windows/{clip,opencv,onnxruntime,ffmpeg}/`; SDK/cache/build
  trees (`.fvm/`, `.dart_tool/`, `build/`, `dist/`, `native/cmake-build-*/`);
  unrelated platform trees (`android/`, `ios/`, and web code for a Windows-only
  task); bulk generated Dart/scene JSON; unrelated logs, scratch or private evidence.
  Metadata needed for a build or a named run result is not a reason to dump its tree.
- Expand only for a concrete caller/dependency, failed check, disputed generated
  field, affected shared/platform contract or counter-evidence. State the reason
  briefly, select the specific file/section/input, and reassess before expanding
  again. For layouts start at builders; for private material use only authorized
  task inputs. A routine justified read needs no new approval; it grants no new
  access, implementation or publication authority.
- These defaults never excuse skipping applicable instructions, required validation
  or meaningful regression investigation. They are agent reading rules, not a
  filesystem permission barrier. PR review likewise follows the exact diff plus
  affected contracts/callers/tests, without a whole-repository preload.

## Find the needed document

| Need | Read next |
| --- | --- |
| Current delivery, acceptance remainder and separate UI/package/isolation work | [Implementation status](docs/implementation-status.md) |
| Scope, factor/JSON boundaries, preserving shared paths | [Contracts](docs/agents/contracts.md#scope-and-contracts) |
| Consume/publish PoC research or prepare worktree cleanup | [Research handoffs](docs/agents/contracts.md#research-handoffs); derive the [local issue index and cleanup handoff](docs/agents/contracts.md#local-storage-and-worktree-handoff) before searching raw evidence |
| Deliver a Windows KR build for the owner | [Stable local app path and package verification](docs/windows-ocr-variants.md#deliver-the-windows-kr-app-to-the-owner) |
| Verify a KR representative outfit at handoff | [Capture checks and factor-only fallback](tool/kr_representative_identity/README.md#capture-verification-before-handoff) |
| Build and run screenshot/video/recognition tooling | [Setup and CLI](docs/agents/operations.md#setup-and-build) |
| Validate the changed behavior and report actual coverage | [Targeted verification](docs/agents/testing.md#native-verification) |
| Understand pipeline, coordinates and generated layout | [Existing native overview](docs/native-recognition-backend.md) |

## Find the code for the issue

| Task | First files and symbols |
| --- | --- |
| #2: identify window and save full pixels | [window_capturer.h](windows/runner/window_capturer.h) (`findWindow`), [window_recorder.h](windows/runner/window_recorder.h) (`takeScreenshot`), [cli.cpp](native/src/core/cli.cpp) (`screenshotFromScreen`), [platform.json](assets/config/platform.json) |
| #3: scroll coverage, completion and factor recognition | [native_api.cpp](native/src/core/native_api.cpp); [scene scraper](native/src/chara_detail/chara_detail_scene_scraper.cpp) (`SceneScrapingBox::ready`); [stitcher](native/src/chara_detail/chara_detail_scene_stitcher.cpp); [recognizer](native/src/chara_detail/chara_detail_recognizer.cpp) (`FactorRowReader`, `visibleSelfPrefix`, `FactorTabRecognizer`); [builders](native/tool/builder) |
| #3: actual ONNX model wiring | [model.h](native/src/cv/model.h), [recognizer model factory](native/src/chara_detail/chara_detail_recognizer_models.cpp), recognizer builder/config; model inputs `factor` and `factor_rank` |
| #4: existing producer and consumer JSON | [native record](native/src/chara_detail/chara_detail_record.h), [Dart record](lib/src/chara_detail/chara_detail_record.dart), [exporter](lib/src/chara_detail/exporter.dart) (`JsonExportData`, `JsonExporter`) |
| #5: independent offline postprocessing | Start with the [offline tool and review/export manual](tool/kr_factor_ocr/README.md), [issue #5's reviewed-output handoff](https://github.com/The-team-seomin3/umacapture/issues/5#issuecomment-6540427803) and [record contracts](docs/agents/contracts.md#scope-and-contracts). Reuse #2–#4 results |
| Relevant tests and runtime limits | [native factor tests](native/test/chara_detail), [integration manifest](native/test/integration/cases.json), [native test manual](native/test/README.md), matching [Dart tests](test) |

Team routing applies across this repository; the workflow-specific rules above retain their PoC/MVP scope.
Existing technical manuals supply their own detail; current source/config owns
pins and generated outputs. No Claude loader or skill installation is required.

## Issue context and decision continuity

Use these repository-local rules for implementation, triage and independent PR
review. They adopt the owner's 2026-11-07 direction to replace repeated full-history
issue reading with verified context refresh, including when a referenced workflow
requires reading the entire issue. Read applicable repository instructions first.

- In a fresh session, after a handoff, or without a reliable previously inspected
  baseline, fetch the current issue body, the complete comment collection and
  material linked decisions, prerequisites and PR revisions. Read all currently
  governing goals, requirements, constraints, acceptance criteria and approval or
  deferral evidence. Follow earlier history needed to establish their authority.
- During a reliable continuation, refresh those actual contents and compare them
  with the inspected baseline, including edited comments and linked sources.
  Reuse unchanged verified context and read changes plus their consequences.
  Timestamps, comment counts, a synopsis or another agent's summary alone cannot
  establish unchanged meaning or authority. No persistent cache is required.
- If pagination or access is incomplete, a baseline is lost during compaction,
  evidence conflicts, a decision is ambiguous, or a linked PR revision is stale,
  expand into the necessary historical sources before affected action. Treat
  unavailable evidence as unknown and resolve concrete authority gaps. Recheck
  current scope, approvals and exact PR HEAD/base before governed actions.
- Keep a dated current synopsis with links to completed work, live requirements,
  accepted limits, deferrals and actual remainder. Record material owner changes
  in a concise dated decision comment identifying the source, old and new rule,
  affected work and approval boundary, then link it from the synopsis and affected
  active PR. Distinguish faithful owner summaries from proposals. Preserve earlier
  decisions and merged history; routine wording fixes need no decision record.
- Keep owner decisions on their owning issue and delivery/review evidence on the
  scoped PR. Preserve independent review, existing publication and unchanged-HEAD
  rules, team channels, authorization and installed-settings protections. Split
  work only for an independently actionable nonduplicate outcome.
- Store supplemental artifacts in an already authorized private Drive destination
  only after checking the full repository identity, repository-folder mapping and
  access/write rights. Keep private paths, folder IDs and raw account data out of
  public text. Preserve original evidence and distinguish receipt from acceptance.
  This procedure requires no Drive mirror, automatic upload or status registry.

## Issue and PR templates

Use the following common forms for new agent-authored GitHub posts.
Start each body with Agent, Role and Activity on consecutive lines, then a
blank line. Identify the actual writing team and follow local rules.

Use the implementation issue and PR forms by default.
Design and investigation forms are recommended for decisions and factual
questions respectively.

- Implementation issues cover the owner goal and scope, implementation and
  validation plan, acceptance criteria, review focus and remaining work.
- Design issues compare options and tradeoffs and record the decision.
  Investigations capture the question, method, evidence and limits.
- PRs use **Owner goal and approved delivery**, **Changes and requirement
  traceability**, **Revision and validation**, and **Review focus and limits**.
  Link the issue or identify the direct request. Include the full HEAD and
  base SHAs, checks and results, unverified behavior and review authority.

For work spanning PRs, prefer the owning issue for overall progress and
each PR for its own revision-specific evidence. A short list is enough for
a simple change. Keep private evidence out of public posts and distinguish
source checks from actual capture and runtime results.

For a single PR, put the criterion, status, final evidence and remaining
work on one line. Link an existing result when available. Keep unverified
criteria open. Tables and checkboxes are optional.

Example issue entry after verification (replace the link with the result).

```markdown
- Record export preserves IDs — verified — [final export check](CHECK_URL) — none.
```

Example PR entries (choose the applicable case and link the actual evidence).

```markdown
- Import and export preserve IDs — partial — [import check](CHECK_URL) —
  export verification remains open on the issue.
- Reject an empty record — verified after revision —
  [final check at the updated HEAD](UPDATE_URL) supersedes the initial run — none.
- Compare capture output with the reference — pending after merge —
  [source checks](CHECK_URL) cover fixtures — run the comparison on the
  target host and record the result on the issue.
```

For a revised PR, link the update with the exact HEAD and its results.
Use `Refs #123` while any issue criterion still needs post-merge verification.
