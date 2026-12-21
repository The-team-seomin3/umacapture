# Windows KR Hall of Fame preparation

This runbook covers the isolated Windows acceptance in [#102](https://github.com/The-team-seomin3/umacapture/issues/102).
Use a local disposable directory and copies of authorized KR fixtures. The
existing Windows account may be used when the work issue approves it. Keep its
operational bootstrap, settings, data, and delivery links in place. Run the
commands in one newly opened PowerShell 7.2 or later process. Set the fixture
override only in that process and close the shell at the end of the test.

For capture verification and queue admission before preparation, see
[Prepare newly captured KR records](kr-factor-app.md#prepare-newly-captured-kr-records).

After an approved same-path model replacement, run preflight on the target
package and root even when file length and timestamps match. Review affected
pairs before any authorized apply. The [saved display and inspection controls](kr-factor-app.md#restore-and-inspect-saved-corrections)
distinguish ordinary reopening from a full check.

For a KR-confirmed owned `InheritanceOnly` record, expect one Campaign pair
and no Numeric or Green Skills pairs. Check that an unconfirmed or cancelled
record stays blocked. After an authorized isolated apply, verify the scenario
and **등록일** in the app, including one control whose registration differs from
capture. Expect a partial report when only one field resolves. Even a complete
inheritance report has no derived JSON. Repeat preflight should reuse both
complete and partial results. Use a full record for the three-reader and
derived-refresh exercises below.

Preflight is read-only. A reusable pair without an action is skipped by apply.
A reusable pair with `proof_upgrade` saves a proof for an exact-match older
receipt. `derived_refresh` selects the current complete Campaign derivative
after a proven inheritance-only change. Neither action launches OCR or creates
an attempt. Apply reports them as `upgraded_proof` or `refreshed_derived`.
The original attempt and its hashes remain unchanged. A refreshed Campaign
pointer links the current record digest to its separate `derived-<sha256>.json`.
For a derived-refresh check, compare `current_derived.record_sha256` to the
current `record.json` hash and `current_derived.sha256` to the new derivative
hash. Keep the original attempt hashes for comparison. Count OCR work
separately from these maintenance actions.

## Build and isolate the targets

Use the exact candidate package named in the work issue. Reuse an already
verified build of that revision, or build it with the pinned SDK per the
[Windows packaging instructions](windows-ocr-variants.md). Record the actual
package SHA and the runbook revision separately if they differ.

Choose a fresh local test directory outside all operational KR and JP roots.
Verify that its existing ancestors are ordinary directories. Use authorized
copies of the inputs, including the KR module, model, master and recognizer
configuration. Check the copied correction settings for absolute paths back
into the operational store before opening the GUI. If one is present, correct
only the isolated copy before running it. Retain confirmed full captures with
a valid complete and partial result, and preserve origin and cancellation
decisions when staging the copy.

```powershell
$testRoot = 'D:\kr-prepare-test'
$candidate = '<full candidate package source SHA>'
$originalPackage = Join-Path $testRoot 'build\kr'
$originalFixture = Join-Path $testRoot 'original-store'
$diagnosticPackage = Join-Path $testRoot 'diagnostic-kr'
$diagnosticFixture = Join-Path $testRoot 'diagnostic-store'
$otherFixture = Join-Path $testRoot 'wrong-root-control'
$evidence = Join-Path $testRoot 'evidence'
```

Before staging or running anything, close the operational KR and JP apps and
identify their effective data roots and any separately stored app settings
from existing operational records or configuration. Use the actual absolute
paths, including an operational environment override if one is in use, and
resolve aliases before checking that neither root contains the other. Include
only existing operational directories. If any effective root cannot be
identified, stop without launching either executable. List every applicable
directory in `$operationalDirs` and remove the second placeholder if it does
not apply.

```powershell
$operationalDirs = @('<resolved operational KR root>', '<other operational data or settings root, if present>')
$testPath = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($testRoot))
$pathComparison = [StringComparison]::OrdinalIgnoreCase
foreach ($operationalDir in $operationalDirs) {
    if (!(Test-Path -LiteralPath $operationalDir -PathType Container)) { throw 'Resolve the operational roots first' }
    $protectedRoot = [IO.Path]::TrimEndingDirectorySeparator([IO.Path]::GetFullPath($operationalDir))
    if ($testPath.Equals($protectedRoot, $pathComparison) -or
        $testPath.StartsWith($protectedRoot.TrimEnd('\') + '\', $pathComparison) -or
        $protectedRoot.StartsWith($testPath.TrimEnd('\') + '\', $pathComparison)) {
        throw 'The test directory overlaps an operational directory'
    }
}
New-Item -ItemType Directory -Path $testRoot -ErrorAction Stop | Out-Null
New-Item -ItemType Directory -Path $otherFixture,$evidence -ErrorAction Stop | Out-Null
```

If a verified candidate is available, set `$originalPackage` to its actual
local build directory. For a new build, use
`pwsh -File tool/build_ocr_apps.ps1 -OutputDirectory 'D:\kr-prepare-test\build'`
and retain the build logs. Place the configured store copy at `$originalFixture`.
Use ordinary files and directories for both package and fixture copies.

The existing bootstrap is a read-only baseline. Skip the data-root migration
and recovery controls in the GUI. If the fixture root is refused, close the app
and fix the disposable directory or the process override before trying again.

```powershell
function Get-Hash([string]$Path) {
    (Get-FileHash -Algorithm SHA256 -LiteralPath $Path -ErrorAction Stop).Hash
}
function Get-TreeHashes([string]$Directory) {
    Get-ChildItem -LiteralPath $Directory -File -Recurse -Force -ErrorAction Stop | Sort-Object FullName |
        ForEach-Object { "$([IO.Path]::GetRelativePath($Directory, $_.FullName)) $(Get-Hash $_.FullName)" }
}
function Assert-Same($Before, $After, [string]$What) {
    if (($Before -join "`n") -cne ($After -join "`n")) { throw "$What changed" }
}
function Get-OptionalHash([string]$Path) {
    if (Test-Path -LiteralPath $Path) { Get-Hash $Path } else { '<absent>' }
}
$roaming = [Environment]::GetFolderPath('ApplicationData')
$krBootstrap = Join-Path $roaming 'umasagashi\umacapture Korean Factor OCR\data_root_kr.json'
$jpBootstrap = Join-Path $roaming 'umasagashi\umacapture\data_root.json'
$krBootstrapHash = Get-OptionalHash $krBootstrap
$jpBootstrapHash = Get-OptionalHash $jpBootstrap
$operationalBefore = @{}
foreach ($operationalDir in $operationalDirs) {
    $operationalBefore[$operationalDir] = @(Get-TreeHashes $operationalDir)
}
function Assert-BootstrapsUntouched {
    Assert-Same $krBootstrapHash (Get-OptionalHash $krBootstrap) 'Operational KR bootstrap'
    Assert-Same $jpBootstrapHash (Get-OptionalHash $jpBootstrap) 'Operational JP bootstrap'
}
function Assert-OperationalUntouched {
    Assert-BootstrapsUntouched
    foreach ($operationalDir in $operationalDirs) {
        Assert-Same $operationalBefore[$operationalDir] @(Get-TreeHashes $operationalDir) 'Operational settings and data'
    }
    if (@(Get-ChildItem -LiteralPath $otherFixture -Force).Count) { throw 'Wrong-root control is no longer empty' }
}
function Get-PackageIdentity([string]$Path) {
    $Path = (Get-Item -LiteralPath $Path -ErrorAction Stop).FullName
    $manifestPath = Join-Path $Path 'build-manifest.json'
    $m = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
    if ($m.variant -cne 'kr' -or $m.source_head -cne $candidate -or
        $m.executable -cne 'umacapture_kr.exe' -or $m.prepare_executable -cne 'umacapture_kr_prepare.exe') {
        throw 'Unexpected KR package identity'
    }
    foreach ($name in $m.executable,$m.prepare_executable) {
        $entry = @($m.files | Where-Object path -CEQ $name)
        if ($entry.Count -ne 1 -or $entry[0].sha256 -ne (Get-Hash (Join-Path $Path $name))) {
            throw "Manifest does not match $name"
        }
    }
    @{
        Package = $Path; Head = $m.source_head; Version = $m.version; ManifestHash = Get-Hash $manifestPath
        App = Join-Path $Path $m.executable; AppHash = Get-Hash (Join-Path $Path $m.executable)
        Prepare = Join-Path $Path $m.prepare_executable; PrepareHash = Get-Hash (Join-Path $Path $m.prepare_executable)
    }
}
$original = Get-PackageIdentity $originalPackage
function Assert-Package($Identity) {
    $current = Get-PackageIdentity $Identity.Package
    foreach ($field in 'Head','Version','ManifestHash','AppHash','PrepareHash') {
        Assert-Same $Identity[$field] $current[$field] "Package $field"
    }
}
function Select-KrFixture([string]$Fixture) {
    if ($Fixture -notin $originalFixture,$diagnosticFixture) { throw 'Unexpected fixture' }
    $item = Get-Item -LiteralPath $Fixture -ErrorAction Stop
    if (!$item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw 'Fixture root must be an ordinary directory'
    }
    Assert-BootstrapsUntouched
    $env:UMACAPTURE_KR_DATA_ROOT = $item.FullName
    if ($env:UMACAPTURE_KR_DATA_ROOT -cne $item.FullName) { throw 'KR override did not take effect' }
}
function Assert-KrProcessesClosed([int]$AllowedPreparePid = 0) {
    $session = (Get-Process -Id $PID).SessionId
    $running = Get-Process -Name umacapture,umacapture_kr,umacapture_kr_prepare -ErrorAction SilentlyContinue |
        Where-Object { $_.SessionId -eq $session }
    if ($running | Where-Object { $_.Id -ne $AllowedPreparePid -or $_.ProcessName -ne 'umacapture_kr_prepare' }) {
        throw 'Close the KR/JP GUI and other prepare processes in this session before continuing'
    }
}
function Start-KrFixtureApp($Identity, [string]$Fixture) {
    Assert-KrProcessesClosed
    Select-KrFixture $Fixture
    Assert-Package $Identity
    Start-Process -FilePath $Identity.App -PassThru
}
```

For any GUI fixture setup or journal recovery, use
`$setup = Start-KrFixtureApp $original $originalFixture`. Confirm the data
root shown in Storage Settings is exactly `$originalFixture` before using the
app. If the root differs, close the app and fail the case. Use **전당 기록 보정**
to configure the fixture's local `modules` folder, Python, model, raw KR master
and its SHA-256, and recognizer config. Allow any record-store transactions to
settle, exit normally and use `Assert-KrProcessesClosed` before proceeding.
Use the same launch and displayed-root checks whenever setup is needed again.

## Preflight and apply helpers

```powershell
function Read-Plan($Identity, [string]$Fixture) {
    Assert-KrProcessesClosed
    Select-KrFixture $Fixture
    Assert-Package $Identity
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $json = & $Identity.Prepare preflight --package $Identity.Package --data-root $Fixture --json
    $code = $LASTEXITCODE
    Write-Host "Preflight exit $code in $($timer.Elapsed.TotalSeconds) s"
    if ($code -notin 0,3) { throw "Preflight refused or failed ($code)" }
    $plan = $json | ConvertFrom-Json
    $t = $plan.target
    if ($t.package -ne $Identity.Package -or $t.data_root -ne $env:UMACAPTURE_KR_DATA_ROOT -or
        $t.manifest_sha256 -ne $Identity.ManifestHash -or $t.executable_sha256 -ne $Identity.AppHash -or
        $t.source_head -cne $Identity.Head -or $t.version -cne $Identity.Version) {
        throw 'Preflight target did not match selected package and fixture'
    }
    $plan
}
function Get-OcrPairs($Plan) { $Plan.pairs | Where-Object status -in missing,stale,invalid }
function Get-WorkPairs($Plan) {
    $Plan.pairs | Where-Object { $_.status -in 'missing','stale','invalid' -or $_.action -in 'proof_upgrade','derived_refresh' }
}
function Invoke-Plan($Identity, [string]$Fixture, $Plan) {
    Assert-KrProcessesClosed
    Select-KrFixture $Fixture
    Assert-Package $Identity
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $json = & $Identity.Prepare apply --package $Identity.Package --data-root $Fixture --expect-plan $Plan.plan_digest --json
    $code = $LASTEXITCODE
    Write-Host "Apply exit $code in $($timer.Elapsed.TotalSeconds) s"
    if ($code -notin 0,3) { throw "Apply refused, failed or was interrupted ($code)" }
    $receipt = $json | ConvertFrom-Json
    $published = @($receipt.results | Where-Object status -in new_complete,new_partial,upgraded_proof,refreshed_derived)
    $expectedPairs = @(Get-WorkPairs $Plan | ForEach-Object { "$($_.shelf)/$($_.record_id)/$($_.reader)" })
    $actualPairs = @($published | ForEach-Object { "$($_.shelf)/$($_.record_id)/$($_.reader)" })
    Assert-Same $expectedPairs $actualPairs 'Published pairs versus plan'
    $receipt
}
function Get-CorrectionRoot([string]$Fixture) { Join-Path $Fixture 'storage\kr_campaign' }
function Get-PointerPath([string]$Fixture, [string]$Area, [string]$RecordId) {
    $key = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData([Text.Encoding]::UTF8.GetBytes($RecordId)))
    Join-Path (Get-CorrectionRoot $Fixture) "$Area\$($key.ToLowerInvariant()).json"
}
function Get-PointerHashes([string]$Fixture) {
    foreach ($area in 'results','numeric-results','green-skill-results') {
        $dir = Join-Path (Get-CorrectionRoot $Fixture) $area
        if (Test-Path -LiteralPath $dir) {
            Get-ChildItem -LiteralPath $dir -File -Filter '*.json' | Where-Object Name -Match '^[a-f0-9]{64}\.json$' | Sort-Object Name |
                ForEach-Object { "$area/$($_.Name) $(Get-Hash $_.FullName)" }
        }
    }
}
function Get-Attempts([string]$Fixture) {
    Get-ChildItem -LiteralPath (Get-CorrectionRoot $Fixture) -Directory -Recurse -Filter 'attempt-*' |
        ForEach-Object FullName | Sort-Object
}
```

Preflight only reads. Review `$plan.counts`, `$plan.pairs` (including changed
keys and blocked reasons), and `$plan.queue_config` privately before apply.
The CLI binds the plan digest to the package identity, root, queue bytes and
inspected pairs. Apply recomputes it. Keep the target and config stationary
between commands. The same session mutex excludes the KR and JP variants.

| Exit | Meaning |
| --- | --- |
| 0 | Preflight or apply succeeded without blocked pairs. |
| 1 | Apply failed for at least one pair or was interrupted. Previously published progress is reusable. |
| 2 | Precondition refused, for example a running app, wrong root or stale plan. Nothing is published on refusal. |
| 3 | Blocked pairs need attention. Inspect reasons and preserve consent and cancellations. |

Compatible partial results are reusable. Use the app's explicit partial retry
to reprocess one intentionally. A failed or interrupted pair keeps its previous
pointer. After resolving the cause, use a fresh preflight. Leave private
attempts to the normal storage process.

## Original package and its first prepared app open

Use process-start tracing for Python launches, including short-lived children.
Start the trace before any measured command below. Match events to the
configured Python executable and CLI or app PID. For each synchronous CLI
command, record its time window and use its start event under the PowerShell
PID to identify the CLI PID. Keep the positive launch
control from the meaningful apply with the zero-launch comparisons. Use approved
ETW if WMI tracing is unavailable, or report launch counts as unverified.

```powershell
Register-CimIndicationEvent -Query 'SELECT * FROM Win32_ProcessStartTrace' -SourceIdentifier KrPrepareTrace | Out-Null
function Get-LaunchTrace {
    Get-Event -SourceIdentifier KrPrepareTrace | ForEach-Object {
        $_.SourceEventArgs.NewEvent | Select-Object ProcessName, ProcessID, ParentProcessID, TIME_CREATED
    }
}
```

1. Close the GUI and snapshot original capture hashes and the current
   pointers and attempt list. Run the original CLI preflight.

   ```powershell
   Assert-KrProcessesClosed
   $originalTree = Join-Path $originalFixture 'storage\chara_detail'
   $originalSources = @(Get-TreeHashes $originalTree)
   $beforePreflight = @(Get-TreeHashes $originalFixture)
   $originalPlan = Read-Plan $original $originalFixture
   Assert-Same $beforePreflight @(Get-TreeHashes $originalFixture) 'Read-only preflight file inventory and hashes'
   # Deliberately name the other disposable root while the fixture override is set.
   & $original.Prepare preflight --package $original.Package --data-root $otherFixture --json
   if ($LASTEXITCODE -ne 2) { throw 'The CLI accepted a different effective root' }
   Assert-BootstrapsUntouched
   $originalPlan.counts
   Get-WorkPairs $originalPlan
   ```

   Confirm the deliberate refusal identifies a different effective root.
   If no pair needs OCR, move a single complete Campaign
   pointer outside the original fixture copy to create real work. Retain
   its attempt. The final plan must still contain at least one reusable pair
   of each completeness. Save the planned work, pointer hashes and attempt
   list for comparison.

   ```powershell
   if (!@(Get-OcrPairs $originalPlan).Count) {
       $chosen = $originalPlan.pairs | Where-Object {
           $_.reader -eq 'campaign' -and $_.status -eq 'reusable' -and $_.complete
       } | Select-Object -First 1
       if (!$chosen) { throw 'Choose a fixture with a reusable complete Campaign pair' }
       Move-Item -LiteralPath (Get-PointerPath $originalFixture 'results' $chosen.record_id) -Destination (Join-Path $evidence 'original-campaign.json')
       $originalPlan = Read-Plan $original $originalFixture
   }
   $reusable = @($originalPlan.pairs | Where-Object status -eq reusable)
   if (!($reusable | Where-Object complete -eq $true) -or !($reusable | Where-Object complete -eq $false)) {
       throw 'The original plan must retain reusable complete and partial pairs'
   }
   $beforeApplyPointers = @(Get-PointerHashes $originalFixture)
   $beforeApplyAttempts = @(Get-Attempts $originalFixture)
   # Keep these baselines in the private evidence alongside the final inventories.
   ```

2. Apply using the original executable and root. Require at least one
   `new_complete` or `new_partial` for the planned work. Compare the captures
   and verify that blocked pairs and reusable pairs without an action were untouched.
   For a reusable pair with maintenance, verify that its original attempt is unchanged.

   ```powershell
   if (!@(Get-OcrPairs $originalPlan).Count) { throw 'Meaningful original apply needs OCR work' }
   $originalApply = Invoke-Plan $original $originalFixture $originalPlan
   Assert-Same $originalSources @(Get-TreeHashes $originalTree) 'Original capture bytes'
   $originalPointers = @(Get-PointerHashes $originalFixture)
   $originalAttempts = @(Get-Attempts $originalFixture)
   $reusePlan = Read-Plan $original $originalFixture
   if (@(Get-WorkPairs $reusePlan).Count) { throw 'Work remained after the original apply' }
   $reuseApply = Invoke-Plan $original $originalFixture $reusePlan
   Assert-Same $originalPointers @(Get-PointerHashes $originalFixture) 'Reusable pointers'
   Assert-Same $originalAttempts @(Get-Attempts $originalFixture) 'Reusable attempt list'
   ```

   Confirm the repeat launched zero readers. Keep both preflight/apply times.

3. Open the original GUI for the **first time since preparation**, before
   starting any diagnostic case.

   ```powershell
   $appTimer = [Diagnostics.Stopwatch]::StartNew()
   $originalApp = Start-KrFixtureApp $original $originalFixture
   ```

   Confirm the displayed data root is `$originalFixture`. Measure first
   verified display and full restore separately. Verify expected complete
   and partial values, sorting and filters in the Hall of Fame. Confirm
   zero reader launches for the prepared and compatible pairs through full
   restore. Record unrelated blocked or invalid pairs separately. While the
   original GUI is open and idle, run
   `& $original.Prepare preflight --package $original.Package --data-root $originalFixture --json`.
   Expect exit 2 and verify the refusal reports a running instance. Close
   the GUI normally, check `Assert-KrProcessesClosed`, and compare sources,
   published pointers and attempts to the prepared baseline. Run
   `Assert-OperationalUntouched` to verify the operational snapshots and the
   empty wrong-root control.

## Diagnostic reader and interruption

Copy the original package and the prepared fixture only after the original app
check and shutdown. Require both destinations to be absent. Use diagnostic
paths for all steps below.

```powershell
foreach ($dest in $diagnosticPackage,$diagnosticFixture) {
    if (Test-Path -LiteralPath $dest) { throw "Diagnostic destination already exists: $dest" }
}
Copy-Item -LiteralPath $original.Package -Destination $diagnosticPackage -Recurse
Copy-Item -LiteralPath $originalFixture -Destination $diagnosticFixture -Recurse
$diagnostic = Get-PackageIdentity $diagnosticPackage
Assert-Same $original.ManifestHash $diagnostic.ManifestHash 'Initial diagnostic copy'
```

If the diagnostic settings need a path change or the journal needs recovery,
start only with `$setup = Start-KrFixtureApp $diagnostic $diagnosticFixture`.
Confirm the GUI is showing `$diagnosticFixture` and point the module setting at
its copied `modules` directory. Let pending work settle, close the app, and
check `Assert-KrProcessesClosed`. Take a stable baseline with
`Read-Plan $diagnostic $diagnosticFixture`. Resolve any actionable setup work
on the disposable copy and repeat until no eligible pair needs work. Save the
diagnostic source hashes, pointer hashes and attempt list before mutation.

1. Append a comment to just the copied Numeric reader and update its one
   manifest entry. Re-read the diagnostic identity after each mutation.

   ```powershell
   $numericEntryPath = 'tool/kr_numeric_ocr/kr_numeric.py'
   $reader = Join-Path $diagnostic.Package $numericEntryPath
   $manifestPath = Join-Path $diagnostic.Package 'build-manifest.json'
   function Update-DiagnosticManifest {
       $m = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
       $entry = @($m.files | Where-Object { ($_.path -replace '\\','/') -ceq $numericEntryPath })
       if ($entry.Count -ne 1) { throw 'Expected exactly one Numeric manifest entry' }
       $entry[0].sha256 = Get-Hash $reader
       $entry[0].bytes = (Get-Item -LiteralPath $reader).Length
       $m | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $manifestPath -Encoding utf8
   }
   Add-Content -LiteralPath $reader -Encoding utf8 -Value '# isolated changed-reader control'
   Update-DiagnosticManifest
   $diagnostic = Get-PackageIdentity $diagnosticPackage
   $changed = Read-Plan $diagnostic $diagnosticFixture
   Get-WorkPairs $changed
   ```

   Require nonempty work, all Numeric `stale` with changed key `reader`.
   Apply with `Invoke-Plan $diagnostic $diagnosticFixture $changed`.
   Verify untouched Campaign and Green Skills pointers and attempts.
   Take a fresh plan and verify a no-op repeat. For the subset case, move
   exactly two selected Green Skills pointers (`green-skill-results`) to
   separate evidence paths using `Get-PointerPath`, retaining attempts.
   Verify the new plan shows exactly those pairs as `missing`, then apply
   and confirm only those pairs publish. Keep the diagnostic setup through
   the next case.

2. Delay the copied Numeric reader before argument parsing. Find the first
   delayed pair *before* moving a Campaign pointer. Require its own
   compatible complete Campaign pair. If the fixture cannot supply this
   pair, record the case as unverified and restage a suitable disposable copy.

   ```powershell
   $source = Get-Content -LiteralPath $reader -Raw
   $mainLine = 'if __name__ == "__main__":'
   if ([regex]::Matches($source, [regex]::Escape($mainLine)).Count -ne 1) { throw 'Expected one Numeric entry point' }
   $source.Replace($mainLine, "$mainLine`n    import time`n    time.sleep(90)") |
       Set-Content -LiteralPath $reader -Encoding utf8 -NoNewline
   Update-DiagnosticManifest
   $diagnostic = Get-PackageIdentity $diagnosticPackage
   $delayedPlan = Read-Plan $diagnostic $diagnosticFixture
   $pending = @(Get-WorkPairs $delayedPlan)
   if (!$pending.Count -or @($pending | Where-Object { $_.reader -ne 'numeric' -or $_.status -ne 'stale' }).Count) {
       throw 'Expected only delayed Numeric work before seeding Campaign'
   }
   $firstNumeric = $pending[0]
   $numericPointer = Get-PointerPath $diagnosticFixture 'numeric-results' $firstNumeric.record_id
   $campaignPointer = Get-PointerPath $diagnosticFixture 'results' $firstNumeric.record_id
   $previousNumeric = Get-Hash $numericPointer
   $campaign = @($delayedPlan.pairs | Where-Object {
       $_.shelf -eq $firstNumeric.shelf -and $_.record_id -ceq $firstNumeric.record_id -and $_.reader -eq 'campaign'
   })
   if ($campaign.Count -ne 1 -or $campaign[0].status -ne 'reusable' -or !$campaign[0].complete) {
       throw 'Expected compatible complete Campaign before seeding'
   }
   Move-Item -LiteralPath $campaignPointer -Destination (Join-Path $evidence 'diagnostic-campaign.json')
   $interruptPlan = Read-Plan $diagnostic $diagnosticFixture
   $work = @(Get-WorkPairs $interruptPlan)
   if ($work.Count -lt 2 -or $work[0].reader -ne 'campaign' -or $work[0].status -ne 'missing' -or
       $work[1].reader -ne 'numeric' -or $work[1].status -ne 'stale' -or
       @($work[0],$work[1] | Where-Object { $_.shelf -ne $firstNumeric.shelf -or $_.record_id -cne $firstNumeric.record_id }).Count) {
       throw 'Plan must publish the selected Campaign pair before the first delayed Numeric pair'
   }
   ```

3. Start the exact diagnostic CLI and wait for its delayed Python child.
   Verify the earlier Campaign pointer already exists before interrupting.

   ```powershell
   Assert-KrProcessesClosed
   Select-KrFixture $diagnosticFixture
   Assert-Package $diagnostic
   $argsForPrepare = 'apply --package "{0}" --data-root "{1}" --expect-plan {2}' -f $diagnostic.Package,$diagnosticFixture,$interruptPlan.plan_digest
   $run = Start-Process -FilePath $diagnostic.Prepare -ArgumentList $argsForPrepare -PassThru
   $deadline = (Get-Date).AddMinutes(5)
   do {
       Start-Sleep -Milliseconds 100
       $child = Get-CimInstance Win32_Process -Filter "ParentProcessId = $($run.Id)" |
           Where-Object CommandLine -like '*kr_numeric.py*' | Select-Object -First 1
   } until ($child -or $run.HasExited -or (Get-Date) -gt $deadline)
   if (!$child -or $run.HasExited) { throw 'The delayed Numeric reader was not observed' }
   $publishedCampaign = Get-Hash $campaignPointer
   Assert-Same $previousNumeric (Get-Hash $numericPointer) 'Numeric pointer before interruption'
   ```

   Check reverse exclusion while the delay is active. Confirm the CLI is still
   running and use `Assert-KrProcessesClosed $run.Id`, which permits only that
   exact diagnostic CLI. Run `Select-KrFixture $diagnosticFixture` and
   `Assert-Package $diagnostic` **again before** launching
   `$contender = Start-Process -FilePath $diagnostic.App -PassThru` in the
   same shell. Expect an already-running refusal and close the refusal dialog.
   If a workspace opens, verify its displayed root before interacting, close
   it and fail the case. Verify the JP refusal too if an independently staged
   JP package and disposable JP root are available. Bind and verify that JP
   root and exact executable before the same contested launch conditions.
   If a lock check uses up the delay, restage the interruption plan and
   repeat without the lock check before collecting force-termination evidence.

   ```powershell
   $childPid = $child.ProcessId
   $current = Get-CimInstance Win32_Process -Filter "ProcessId = $childPid"
   if ($run.HasExited -or !$current -or $current.CreationDate -ne $child.CreationDate) {
       throw 'Repeat with the delayed child still active'
   }
   Stop-Process -Id $run.Id -Force
   $run.WaitForExit()
   $deadline = (Get-Date).AddSeconds(10)
   do {
       $remaining = Get-CimInstance Win32_Process -Filter "ProcessId = $childPid" |
           Where-Object CreationDate -EQ $child.CreationDate
       if ($remaining) { Start-Sleep -Milliseconds 100 }
   } until (!$remaining -or (Get-Date) -gt $deadline)
   if ($remaining) { throw 'The observed child survived parent termination' }
   Assert-Same $publishedCampaign (Get-Hash $campaignPointer) 'Published Campaign pointer'
   Assert-Same $previousNumeric (Get-Hash $numericPointer) 'Interrupted Numeric pointer'
   ```

   Terminate only the diagnostic parent. Record the CLI and child PIDs,
   child disappearance and any job-assignment failure. An orphaned private
   attempt is allowed. A fresh preflight must acquire the mutex, show the
   first Campaign pair as `reusable` and select the interrupted Numeric and
   any remaining work only. Apply that plan with the same diagnostic identity
   and verify a subsequent no-op. Compare diagnostic and original capture
   hashes to their respective baselines and run `Assert-OperationalUntouched`.

Finish by saving the process-start evidence (`Get-LaunchTrace`) and removing
the trace subscription with `Unregister-Event -SourceIdentifier KrPrepareTrace`
and `Get-Event -SourceIdentifier KrPrepareTrace | Remove-Event`.
Post the exact candidate SHA, runbook revision, original and diagnostic
manifest identities, fixture aggregates, verdicts and launch counts,
pointer/source comparisons, operating-store comparisons, force-kill and lock
evidence, CLI/app timings and any unverified criteria on #102. Keep private
paths, capture IDs, file lists and model or master bytes in Windows test evidence.
