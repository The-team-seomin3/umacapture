# Download separately on each runner. Only compiler outputs belong in the archive.
$ErrorActionPreference = 'Stop'
$release = 'sccache-v0.19.0-x86_64-pc-windows-msvc'
$zip = Join-Path $env:RUNNER_TEMP 'sccache.zip'
$dir = Join-Path $env:RUNNER_TEMP 'sccache-tool'
curl.exe -fsSL --retry 1 --max-time 20 -o $zip "https://github.com/mozilla/sccache/releases/download/v0.19.0/$release.zip"
if ($LASTEXITCODE -or (Get-FileHash $zip).Hash -ne '28be8c61f6b2c89b9eb2869f6af7f78e6f992e78a8abae0ce855fcc129cbeac1') {
    throw 'Cannot verify sccache download'
}
Expand-Archive $zip $dir
$exe = (Get-Item "$dir/*/sccache.exe").FullName
if ((Get-FileHash $exe).Hash -ne 'ba5542107b245431e37011110c1929d635e3a8e52cc98d35c4b01d0aa328b5a5') {
    throw 'Cannot verify sccache executable'
}
$exe.Replace('\', '/')
