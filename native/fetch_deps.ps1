param(
    [string]$MirrorPrefix = ""
)

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$thirdParty = Join-Path $root 'third_party'
New-Item -ItemType Directory -Path $thirdParty -Force | Out-Null

function Format-GitUrl([string]$url) {
    if ([string]::IsNullOrWhiteSpace($MirrorPrefix)) {
        return $url
    }
    $prefix = $MirrorPrefix.TrimEnd('/')
    return "$prefix/$url"
}

$mlDir = Join-Path $thirdParty 'moonlight-common-c'
$mlRevision = (Get-Content -LiteralPath (Join-Path $PSScriptRoot 'moonlight-common-c.rev') -Raw).Trim()
if (-not (Test-Path (Join-Path $mlDir '.git'))) {
    $mlUrl = Format-GitUrl 'https://github.com/moonlight-stream/moonlight-common-c.git'
    git init $mlDir
    if ($LASTEXITCODE -ne 0) { throw "Failed to initialize moonlight-common-c" }
    git -C $mlDir remote add origin $mlUrl
    if ($LASTEXITCODE -ne 0) { throw "Failed to configure moonlight-common-c origin" }
}
git -C $mlDir rev-parse --verify --quiet HEAD | Out-Null
if ($LASTEXITCODE -ne 0) {
    git -C $mlDir fetch --depth 1 origin $mlRevision
    if ($LASTEXITCODE -ne 0) { throw "Failed to fetch moonlight-common-c" }
    git -C $mlDir checkout --detach $mlRevision
    if ($LASTEXITCODE -ne 0) { throw "Failed to check out moonlight-common-c" }
}
if ((git -C $mlDir rev-parse HEAD) -ne $mlRevision) {
    throw "Expected moonlight-common-c at $mlRevision. Check local changes in $mlDir before switching revisions."
}
git -C $mlDir submodule update --init --recursive
if ($LASTEXITCODE -ne 0) { throw "Failed to initialize moonlight-common-c submodules" }

$opusDir = Join-Path $thirdParty 'opus'
if (-not (Test-Path (Join-Path $opusDir 'CMakeLists.txt'))) {
    if (Test-Path $opusDir) { Remove-Item -Recurse -Force $opusDir }
    $opusUrl = Format-GitUrl 'https://github.com/xiph/opus.git'
    git clone --branch v1.5.2 --depth 1 $opusUrl $opusDir
    if ($LASTEXITCODE -ne 0) { throw "Failed to clone opus" }
}

Write-Host "Native dependencies ready under $thirdParty"
