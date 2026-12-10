# Windows KR Hall of Fame preparation

This runbook covers the isolated Windows acceptance in [#102](https://github.com/The-team-seomin3/umacapture/issues/102).
Use a Windows test account or engineering session, an authorized disposable copy
of a KR store, and the package built from the revision under review. Keep the
original fixture and package available for comparison. Applying to the owner's
working store requires separate authorization.

## Build and select the fixture

1. From the approved checkout, build with the pinned SDK using the existing
   [Windows packaging instructions](windows-ocr-variants.md):

   ```powershell
   pwsh -File tool/build_ocr_apps.ps1 -OutputDirectory 'D:\kr-prepare-test\build'
   ```

   Keep `build-kr.log`, `build-kr-prepare.log` and `kr/build-manifest.json`.
   Verify the manifest source revision, KR variant and both executable hashes.
   The preparation executable must run alongside the application and its readers.

2. Stage or obtain a configured KR fixture on a local volume. Use a fixture with
   multiple confirmed full captures, an existing valid partial receipt and a valid
   complete receipt, plus any available cancelled or unconfirmed records.
   The app's correction settings specify the fixture's `modules` folder, Python,
   pinned OCR model, raw KR master and its SHA-256, and recognizer configuration.
   To adjust those paths, use **전당 기록 보정** in the isolated app. Allow any pending
   record-store transactions to settle and close the app. Preserve the queue's
   KR-origin and cancellation decisions when copying the fixture.

3. Use a PowerShell 7 session and set the KR root for commands launched from it:

   ```powershell
   $package = (Resolve-Path -LiteralPath 'D:\kr-prepare-test\build\kr').Path
   $fixture = (Resolve-Path -LiteralPath 'D:\kr-prepare-test\copied-store').Path
   $env:UMACAPTURE_KR_DATA_ROOT = $fixture
   $prepare = Join-Path $package 'umacapture_kr_prepare.exe'
   $app = Join-Path $package 'umacapture_kr.exe'
   $manifest = Get-Content -LiteralPath (Join-Path $package 'build-manifest.json') -Raw | ConvertFrom-Json
   $manifest | Select-Object variant, version, source_head, executable, prepare_executable
   Get-FileHash -Algorithm SHA256 -LiteralPath $prepare,$app,(Join-Path $package 'build-manifest.json')
   ```

   Close KR, JP, and other prepare processes in the same Windows session.
   The CLI uses the same startup mutex as both variants. It resolves the KR root
   using the same environment override, bootstrap file or default selection as
   the app. It rejects JP overlap, a package inventory or digest mismatch, a
   different launched executable, and pending record transactions. Keep the
   package, configuration and fixture stationary between preflight and apply.

## Preflight, apply and resume

```powershell
$scanTime = [Diagnostics.Stopwatch]::StartNew()
$planJson = & $prepare preflight --package $package --data-root $fixture --json
$scanExit = $LASTEXITCODE
$scanTime.Stop()
if ($scanExit -notin 0,3) { throw "Preflight failed with exit $scanExit" }
$plan = $planJson | ConvertFrom-Json
$plan.target
$plan.counts | ConvertTo-Json -Depth 4
$plan.pairs | Where-Object status -in missing,stale,invalid,blocked
$scanTime.Elapsed.TotalSeconds

$applyTime = [Diagnostics.Stopwatch]::StartNew()
$applyJson = & $prepare apply --package $package --data-root $fixture --expect-plan $plan.plan_digest --json
$applyExit = $LASTEXITCODE
$applyTime.Stop()
if ($applyExit -in 0,1,3) { $applyJson | ConvertFrom-Json | Select-Object interrupted, results }
$applyExit
$applyTime.Elapsed.TotalSeconds
```

Preflight only reads. It prints package identity, effective root, queue settings
and per-reader counts. JSON additionally lists each record/reader, its verdict and
changed binding keys. Review these fields before apply. The plan digest binds
the readback to the package, root, queue bytes and inspected pairs. Apply
recomputes it and refuses a different plan.

| Exit | Meaning |
| --- | --- |
| 0 | All in-scope pairs are ready, or preflight completed with no blocked pairs. |
| 1 | Apply failed for at least one pair or was interrupted. Progress already published is reusable. A mid-run change is reported per failed pair. |
| 2 | Precondition refused, for example a running app, wrong root or stale plan digest. Apply has published nothing when it refuses. |
| 3 | Blocked pairs need attention. Inspect their reasons and preserve existing consent and cancellation. |

Apply runs only missing, stale or invalid pairs. It reuses valid partial
results. To retry one of those, use the app's explicit partial retry. A failed
or interrupted pair keeps its existing pointer. After fixing its cause, take
a new preflight and apply the new digest. Retain attempt directories for the
existing storage process.

## Windows acceptance

Keep these comparison records outside the package and fixture. Use SHA-256 for
the fixture's original capture files and pointer files. List attempt directories
before and after each case.

```powershell
function Get-TreeHashes([string]$Directory) {
    Get-ChildItem -LiteralPath $Directory -File -Recurse | Sort-Object FullName |
        ForEach-Object {
            $relative = [IO.Path]::GetRelativePath($Directory, $_.FullName)
            "$relative $((Get-FileHash -Algorithm SHA256 -LiteralPath $_.FullName).Hash)"
        }
}
$recordTree = Join-Path $fixture 'storage\chara_detail'
$corrections = Join-Path $fixture 'storage\kr_campaign'
$originals = @(Get-TreeHashes $recordTree)
function Get-PointerHashes {
    foreach ($area in 'results','numeric-results','green-skill-results') {
        $dir = Join-Path $corrections $area
        if (Test-Path -LiteralPath $dir) {
            Get-ChildItem -LiteralPath $dir -File -Filter '*.json' | Sort-Object Name |
                ForEach-Object { "$area/$($_.Name) $((Get-FileHash -Algorithm SHA256 -LiteralPath $_.FullName).Hash)" }
        }
    }
}
function Get-Attempts {
    Get-ChildItem -LiteralPath $corrections -Directory -Recurse -Filter 'attempt-*' |
        ForEach-Object FullName | Sort-Object
}
```

Use Windows process-start events for launch counts, including Python processes
that exit before a process-list snapshot. For example, in a test account with
access to WMI process trace events:

```powershell
Register-CimIndicationEvent -Query 'SELECT * FROM Win32_ProcessStartTrace' -SourceIdentifier KrPrepareTrace | Out-Null
# After a measured run, select the retained events for its prepare or app PID.
Get-Event -SourceIdentifier KrPrepareTrace | ForEach-Object {
    $_.SourceEventArgs.NewEvent | Select-Object ProcessName, ProcessID, ParentProcessID
}
# At the end of the entire test:
Unregister-Event -SourceIdentifier KrPrepareTrace
Get-Event -SourceIdentifier KrPrepareTrace | Remove-Event
```

Match direct children to the CLI or app PID and configured Python executable.
First prove the trace sees a launch in a changed-work case. Use an approved ETW
process trace if WMI process tracing is unavailable. Report uncovered launch
counts separately.

1. **Expected reuse and exclusion.** On a fixture with compatible complete and
   partial results, run preflight and apply with the same digest. Expect zero
   Python launches and identical pointer hashes and attempt lists. Compare
   `$originals` with `@(Get-TreeHashes $recordTree)` using `Compare-Object`.
   Verify blocked records remain untouched. With the same KR app open, preflight
   should exit 2. During the interrupted-run test below, try launching the
   same KR app. It should refuse the second process. Check the JP variant as
   well if an independently staged JP package is available in the test session.

2. **One changed reader and a subset.** For the changed-reader control, copy the
   KR package into a fresh diagnostic package. Append a comment to only
   `tool/kr_numeric_ocr/kr_numeric.py`, and update that one manifest entry in the
   copy:

   ```powershell
   $diagnostic = 'D:\kr-prepare-test\diagnostic-kr'
   Copy-Item -LiteralPath $package -Destination $diagnostic -Recurse
   $reader = Join-Path $diagnostic 'tool/kr_numeric_ocr/kr_numeric.py'
   Add-Content -LiteralPath $reader -Encoding utf8 -Value '# isolated changed-reader control'
   $manifestPath = Join-Path $diagnostic 'build-manifest.json'
   $diagnosticManifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
   $entry = $diagnosticManifest.files | Where-Object { ($_.path -replace '\\','/') -ceq 'tool/kr_numeric_ocr/kr_numeric.py' }
   if (@($entry).Count -ne 1) { throw 'Expected exactly one Numeric manifest entry' }
   $entry.sha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $reader).Hash
   $entry.bytes = (Get-Item -LiteralPath $reader).Length
   $diagnosticManifest | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $manifestPath -Encoding utf8
   ```

   Set `$package` to the diagnostic copy and update `$prepare` and `$app`.
   With otherwise compatible receipts, only Numeric should be `stale` with
   changed key `reader`. Apply and compare untouched readers' pointers and
   attempts, then run a no-op preflight and apply. For the subset case, take a
   separate disposable copy of the compatible fixture. Set its effective root
   and correction module path for that copy. Move two selected Green Skills
   pointer files outside the copy, keeping their attempt directories. Only the
   two corresponding pairs should be `missing` and create new attempts.

3. **Force termination and resume.** Use a fresh disposable fixture and the
   diagnostic package. Delay the Numeric program before argument parsing:

   ```powershell
   $source = Get-Content -LiteralPath $reader -Raw
   $mainLine = 'if __name__ == "__main__":'
   if ([regex]::Matches($source, [regex]::Escape($mainLine)).Count -ne 1) { throw 'Expected one Numeric entry point' }
   $source.Replace($mainLine, "$mainLine`n    import time`n    time.sleep(30)") |
       Set-Content -LiteralPath $reader -Encoding utf8 -NoNewline
   $entry.sha256 = (Get-FileHash -Algorithm SHA256 -LiteralPath $reader).Hash
   $entry.bytes = (Get-Item -LiteralPath $reader).Length
   $diagnosticManifest | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $manifestPath -Encoding utf8
   ```
 Leave at least one Campaign pair missing so the
   CLI publishes an earlier pair before reaching the delayed Python process.
   Obtain a new plan. Capture the current Numeric pointer hash, if present.
   Then start apply and directly observe the child before killing the CLI:

   ```powershell
   $plan = (& $prepare preflight --package $package --data-root $fixture --json) | ConvertFrom-Json
   if ($LASTEXITCODE -notin 0,3) { throw 'Preflight did not produce a valid plan' }
   $argsForPrepare = 'apply --package "{0}" --data-root "{1}" --expect-plan {2}' -f $package,$fixture,$plan.plan_digest
   $run = Start-Process -FilePath $prepare -ArgumentList $argsForPrepare -PassThru
   $deadline = (Get-Date).AddMinutes(2)
   do {
       Start-Sleep -Milliseconds 100
       $child = Get-CimInstance Win32_Process -Filter "ParentProcessId = $($run.Id)" |
           Where-Object CommandLine -like '*kr_numeric.py*' | Select-Object -First 1
   } until ($child -or $run.HasExited -or (Get-Date) -gt $deadline)
   if (!$child) { throw 'The delayed Numeric reader was not observed' }
   $childPid = $child.ProcessId
   $beforeKill = @(Get-PointerHashes)
   Stop-Process -Id $run.Id -Force
   $run.WaitForExit()
   $deadline = (Get-Date).AddSeconds(10)
   do {
       $remaining = Get-CimInstance Win32_Process -Filter "ProcessId = $childPid"
       if ($remaining) { Start-Sleep -Milliseconds 100 }
   } until (!$remaining -or (Get-Date) -gt $deadline)
   if ($remaining) { throw 'The observed child PID still exists after the CLI was killed' }
   Compare-Object $beforeKill @(Get-PointerHashes)
   ```

   Kill only the parent. The child PID and the process-start trace provide the
   containment evidence. Record the job-assignment failure if the Windows host
   refuses nested job membership. Compare the interrupted pair's pointer and
   original hashes. An orphaned private attempt is allowed. Preflight should
   now acquire the startup mutex, reuse the earlier completed pair and still
   select the interrupted pair. Apply a fresh plan and verify reuse on the next
   run. Keep the delayed diagnostic package through this replay so changing its
   reader bytes does not invalidate the recovery check.

4. **Exact app reopen.** Launch the matching app from the prepared package
   using the same PowerShell environment, for example
   `Start-Process -FilePath $app -PassThru`. Capture process-start events and
   measure first verified display and full restore separately from CLI timings.
   Verify complete and partial values, sorting and filters against the fixture's
   expected values. Confirm the app launches no Python for those prepared pairs.
   Report any unrelated blocked or newly invalid pairs separately.

Post the exact package revision, manifest hash, fixture aggregates, verdict and
launch counts, pointer and source comparisons, force-kill child and lock results,
CLI and app timings, and any unverified criteria on #102. Keep private paths,
capture IDs, file lists and model or master bytes in the Windows test evidence.
