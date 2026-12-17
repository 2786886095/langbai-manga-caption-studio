$ErrorActionPreference = 'Stop'

$repository = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$source = Join-Path $repository 'build\web'
$destination = Join-Path $repository 'desktop-shell\web'
if (-not (Test-Path -LiteralPath (Join-Path $source 'index.html'))) {
    throw 'Run flutter build web before preparing the desktop shell.'
}

if (Test-Path -LiteralPath $destination) {
    Remove-Item -LiteralPath $destination -Recurse -Force
}
New-Item -ItemType Directory -Path $destination -Force | Out-Null
Copy-Item -Path (Join-Path $source '*') -Destination $destination -Recurse -Force

# Remove unused WASM/symbols payloads (~31 MB) that Electron's dart2js + CanvasKit
# desktop shell never loads, speeding up Portable startup and shrinking app.asar.
$prunePaths = @(
    (Join-Path $destination 'canvaskit\experimental_webparagraph'),
    (Join-Path $destination 'flutter_service_worker.js')
)
foreach ($p in $prunePaths) {
    if (Test-Path -LiteralPath $p) {
        Remove-Item -LiteralPath $p -Recurse -Force
    }
}
Get-ChildItem -LiteralPath (Join-Path $destination 'canvaskit') -Recurse -File -ErrorAction SilentlyContinue |
    Where-Object {
        $_.Name -like '*.symbols' -or
        $_.Name -like 'skwasm*' -or
        $_.Name -like 'wimp*'
    } |
    Remove-Item -Force -ErrorAction SilentlyContinue

# Bundle the custom bubble import specification so MCP resources/read works in packaged builds.
$specSrc = Join-Path $repository '自定义气泡样式导入规范.md'
$specDst = Join-Path $repository 'desktop-shell\assets\custom-bubble-spec.md'
if (Test-Path -LiteralPath $specSrc) {
    Copy-Item -LiteralPath $specSrc -Destination $specDst -Force
}

$indexPath = Join-Path $destination 'index.html'
$index = Get-Content -LiteralPath $indexPath -Raw -Encoding UTF8
$index = $index.Replace('<base href="/">', '<base href="./">')
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($indexPath, $index, $utf8NoBom)

$bootstrapPath = Join-Path $destination 'flutter_bootstrap.js'
$bootstrap = Get-Content -LiteralPath $bootstrapPath -Raw -Encoding UTF8
if ($index -notmatch '<base href="\.\/">') {
    throw 'Desktop index.html does not use a relative base URL.'
}
if ($bootstrap -notmatch "canvasKitBaseUrl:\s*'canvaskit/'") {
    throw 'Desktop bootstrap does not use the packaged CanvasKit directory.'
}

Write-Output "Prepared Electron web assets: $destination"
