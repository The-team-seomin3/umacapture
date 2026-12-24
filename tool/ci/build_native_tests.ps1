# The restore is optional. The actual Debug build is always required.
$ErrorActionPreference = 'Stop'
$opts = @()
if ($env:TEST_LAUNCHER) {
    $opts = @('-DCMAKE_POLICY_DEFAULT_CMP0141=NEW', "-DUMACAPTURE_TEST_LAUNCHER=$env:TEST_LAUNCHER")
} else {
    Write-Host 'Native object cache unavailable. Using standard Debug build.'
}
cmake -G Ninja -S native -B native/cmake-build-tests -DCMAKE_BUILD_TYPE=Debug @opts
if ($LASTEXITCODE) { throw 'Native test configuration failed' }
cmake --build native/cmake-build-tests --target umacapture_tests
if ($LASTEXITCODE) { throw 'Native test build failed' }
if ($env:TEST_LAUNCHER) {
    & $env:TEST_LAUNCHER --show-stats
    if ($LASTEXITCODE) { Write-Warning 'No native cache statistics available' }
    & $env:TEST_LAUNCHER --stop-server
    if ($LASTEXITCODE) { Write-Warning 'Cannot stop native cache server' }
}
exit 0
