$ErrorActionPreference = "Stop"

cd E:\trae\DsPlayer-master

$pubspecPath = "pubspec.yaml"
$content = Get-Content $pubspecPath -Raw -Encoding UTF8

$versionName = "unknown"
$versionCode = 0

# 匹配：version: 1.3.40+154
if ($content -match '(?m)^version:\s*([0-9A-Za-z.\-]+)\+(\d+)\s*$') {
    $versionName = $matches[1]
    $versionCode = [int]$matches[2]
} else {
    throw "未识别到 pubspec.yaml 中的 version: x.x.x+buildNumber"
}

$newBuild = $versionCode + 1

# 写回新的构建号，例如 1.3.40+155
$newContent = [regex]::Replace(
    $content,
    '(?m)^version:\s*([0-9A-Za-z.\-]+)\+(\d+)\s*$',
    "version: $versionName+$newBuild"
)

Set-Content -Path $pubspecPath -Value $newContent -Encoding UTF8 -NoNewline

Write-Host "当前版本：$versionName+$versionCode" -ForegroundColor Cyan
Write-Host "新构建号：$versionName+$newBuild" -ForegroundColor Green

# 混淆符号文件目录
$symbolsDir = "build\symbols"
New-Item -ItemType Directory -Force -Path $symbolsDir | Out-Null

flutter build apk `
    --release `
    --target-platform android-arm64 `
    --build-name=$versionName `
    --build-number=$newBuild `
    --obfuscate `
    --split-debug-info="$symbolsDir"

if ($LASTEXITCODE -ne 0) {
    exit $LASTEXITCODE
}

$dest = "E:\trae\打包APP"
New-Item -ItemType Directory -Force -Path $dest | Out-Null

$apk = "build\app\outputs\flutter-apk\app-release.apk"
$outName = "dsplayer-$versionName-arm64.apk"

Copy-Item $apk (Join-Path $dest $outName) -Force

Write-Host "打包成功：$dest\$outName" -ForegroundColor Green
Write-Host "版本：$versionName+$newBuild" -ForegroundColor Green

explorer.exe $dest
