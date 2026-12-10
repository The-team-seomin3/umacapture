<#
.SYNOPSIS
Measures umacapture_tests.exe coverage with OpenCppCoverage as concurrent shards and merges them into one
Cobertura + HTML report. Run from the repository root; the native-coverage job in .github/workflows/ci.yml
calls it.

.DESCRIPTION
OpenCppCoverage debugs one process, so a single instrumented run of the whole binary keeps one core busy
while the runner's others sit idle. Each shard here runs a disjoint range of the test cases under its own
OpenCppCoverage process and exports binary coverage; a final OpenCppCoverage call merges the shards
(--input_coverage, no program) and writes the report. The merged report is the union of the lines the
shards executed, which is what one run of every test case executes.

The ranges are taken over doctest's --order-by=rand with a fixed seed, not over file order: in file order
the slow chara_detail cases are contiguous and would land in one shard. The same binary and seed give every
shard the same permutation, so the ranges partition the test cases exactly.

A shard passes only when OpenCppCoverage exits 0, its log carries doctest's "Status: SUCCESS!" line and its
coverage file exists. doctest's "test cases:" summary line in a shard log counts every case that passed the
filters, including the ones outside the shard's range, so it is not the shard's own count; the partition is
checked from the ranges instead.
#>
param(
    [Parameter(Mandatory)] [string] $TestExe,
    [Parameter(Mandatory)] [string] $ReportDir,
    [Parameter(Mandatory)] [string] $WorkDir,
    [int] $Shards = 4,
    [int] $Seed = 1
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$occ = 'C:\Program Files\OpenCppCoverage\OpenCppCoverage.exe'
# Thread jobs do not share the caller's location, so everything they touch is absolute, and each shard's
# test process is started in the repository root, where the single-process run started it.
$root = (Get-Location).Path
$TestExe = [IO.Path]::GetFullPath($TestExe, $root)
$ReportDir = [IO.Path]::GetFullPath($ReportDir, $root)
$WorkDir = [IO.Path]::GetFullPath($WorkDir, $root)
New-Item -ItemType Directory -Force -Path $WorkDir, $ReportDir | Out-Null

# --modules: native\src is compiled into the test exe only, so no other module can hold a line the report
# keeps. --sources is a substring match that excludes vendored headers and the test TUs.
$collect = @(
    '--modules', 'umacapture_tests.exe',
    '--sources', 'native\src',
    '--excluded_sources', 'native\vendor',
    '--working_dir', $root
)

$countLine = & $TestExe --count | Select-String 'passing the current filters: (\d+)'
if (-not $countLine) { throw "could not read the test case count from '$TestExe --count'" }
$total = [int] $countLine.Matches[0].Groups[1].Value
$per = [int] [Math]::Ceiling($total / $Shards)

$ranges = for ($i = 0; $i -lt $Shards; $i++) {
    $first = $i * $per + 1
    if ($first -gt $total) { break }
    [pscustomobject] @{ Shard = $i; First = $first; Last = [Math]::Min(($i + 1) * $per, $total) }
}
# The ranges must cover 1..total with no gap or overlap; a dropped range would silently shrink the report.
$expected = 1
foreach ($r in $ranges) {
    if ($r.First -ne $expected) { throw "shard ranges do not partition 1..$total" }
    $expected = $r.Last + 1
}
if ($expected -ne $total + 1) { throw "shard ranges do not partition 1..$total" }

$jobs = foreach ($r in $ranges) {
    Start-ThreadJob -ThrottleLimit $ranges.Count -ArgumentList $r -ScriptBlock {
        param($r)
        $collect = $using:collect
        $log = Join-Path $using:WorkDir "shard$($r.Shard).log"
        $cov = Join-Path $using:WorkDir "shard$($r.Shard).cov"
        & $using:occ @collect --export_type "binary:$cov" -- $using:TestExe `
            '--order-by=rand' "--rand-seed=$using:Seed" "--first=$($r.First)" "--last=$($r.Last)" *> $log
        [pscustomobject] @{
            Shard = $r.Shard; First = $r.First; Last = $r.Last; ExitCode = $LASTEXITCODE; Log = $log; Cov = $cov
        }
    }
}
$results = @($jobs | Wait-Job | Receive-Job | Sort-Object Shard)
$jobs | Remove-Job

$failed = @()
foreach ($r in $results) {
    Write-Host "::group::Shard $($r.Shard): test cases $($r.First)..$($r.Last) of $total (rand seed $Seed), exit $($r.ExitCode)"
    Get-Content -LiteralPath $r.Log
    Write-Host '::endgroup::'
    $passed = $r.ExitCode -eq 0 -and (Test-Path -LiteralPath $r.Cov) -and
        (Select-String -LiteralPath $r.Log -Pattern '[doctest] Status: SUCCESS!' -SimpleMatch -Quiet)
    if (-not $passed) { $failed += $r.Shard }
}
if ($results.Count -ne $ranges.Count) { throw "expected $($ranges.Count) shard results, got $($results.Count)" }
if ($failed) { throw "coverage shard(s) $($failed -join ', ') failed; their logs are in the groups above" }

$inputs = foreach ($r in $results) { '--input_coverage'; $r.Cov }
& $occ @inputs `
    --export_type "cobertura:$(Join-Path $ReportDir 'coverage.xml')" `
    --export_type "html:$(Join-Path $ReportDir 'html')"
if ($LASTEXITCODE -ne 0) { throw "merging the shard coverage failed with exit code $LASTEXITCODE" }
