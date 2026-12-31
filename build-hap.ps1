# Garmin 仪表盘 · 一键构建 HAP
# 用法：pwsh -File D:\GarminDash\build-hap.ps1
# 用法：pwsh -File D:\GarminDash\build-hap.ps1 [-NoDeploy] [-DeployDir <目录>] [-Keep <份数>]
# 产物：D:\GarminDash\dist\GarminDash-<版本>-unsigned-<日期时间>.hap
# 归档：构建成功后自动复制到自动安装器目录（默认 D:\tools\auto-installer\Release\GarminDash）
param(
    [string]$DeployDir = 'D:\tools\auto-installer\Release\GarminDash',
    [int]$Keep = 5,
    [switch]$NoDeploy
)
$ErrorActionPreference = 'Stop'

$proj = 'D:\GarminDash\app'
$dist = 'D:\GarminDash\dist'
# 2026-12-26 迁移：旧机 E:\ → 本机 D:\（DevEco Studio 带空格）
$env:DEVECO_SDK_HOME = 'C:\Program Files\Huawei\DevEco Studio\sdk'

# 2026-12-26 本机无全局 JAVA_HOME → hvigor PackageHap 阶段会 "spawn java ENOENT"；
# 用 DevEco 自带的 JBR（OpenJDK 25）补齐，只在本次进程内设置，不改系统环境。
if (-not $env:JAVA_HOME) { $env:JAVA_HOME = 'C:\Program Files\Huawei\DevEco Studio\jbr' }
if (Test-Path (Join-Path $env:JAVA_HOME 'bin\java.exe')) {
    $env:PATH = (Join-Path $env:JAVA_HOME 'bin') + ';' + $env:PATH
} else {
    Write-Host "  ⚠ 未找到 DevEco JBR：$env:JAVA_HOME" -ForegroundColor Yellow
}

# 2026-12-27 DevEco 26.0.1 起 hvigorw 要求 NODE_HOME（否则直接报
# "NODE_HOME is not set and no 'node' command is found in your PATH"）；
# 用 DevEco 自带的 node v24.14.1 补齐。
if (-not $env:NODE_HOME) { $env:NODE_HOME = 'C:\Program Files\Huawei\DevEco Studio\tools\node' }
if (Test-Path (Join-Path $env:NODE_HOME 'node.exe')) {
    $env:PATH = $env:NODE_HOME + ';' + $env:PATH
} else {
    Write-Host "  ⚠ 未找到 DevEco node：$env:NODE_HOME" -ForegroundColor Yellow
}

# ── 布局规范前置检查（docs/LAYOUT.md 的可执行部分）──
# 违反规范时直接中止，不浪费一次完整构建
Write-Host "=== 检查布局规范 ===" -ForegroundColor Cyan
& node "$proj\scripts\check-layout.mjs"
if ($LASTEXITCODE -ne 0) {
    Write-Host "布局规范检查未通过，已中止构建。" -ForegroundColor Red
    Write-Host "规范文档：$proj\docs\LAYOUT.md" -ForegroundColor Yellow
    exit 1
}

Write-Host "=== 构建 Garmin 仪表盘 HAP ===" -ForegroundColor Cyan
Write-Host "  工程：$proj"
Write-Host "  SDK ：$env:DEVECO_SDK_HOME"

if (-not (Test-Path $proj)) { throw "工程目录不存在：$proj" }
if (-not (Test-Path $env:DEVECO_SDK_HOME)) { throw "SDK 目录不存在：$env:DEVECO_SDK_HOME" }

Push-Location $proj
try {
    # DevEco 26 安装路径带空格且 hvigorw 不在 PATH：显式解析（优先新路径，回退旧路径/PATH）
    $hvigorw = $null
    foreach ($cand in @('C:\Program Files\Huawei\DevEco Studio\tools\hvigor\bin\hvigorw.bat',
                        'E:\DevEco Studio\tools\hvigor\bin\hvigorw.bat',
                        'E:\DevEcoStudio\tools\hvigor\bin\hvigorw.bat',
                        'E:\DevEco Studio\tools\hvigor\bin\hvigorw')) {
        if (Test-Path $cand) { $hvigorw = $cand; break }
    }
    if (-not $hvigorw) { $hvigorw = 'hvigorw' }
    Write-Host "  hvigorw ：$hvigorw"
    # PS 5.1 兼容：原生命令写 stderr 的 WARN 在 ErrorActionPreference=Stop 下会变成
    # NativeCommandError 终止脚本（旧机用的是 PowerShell 7 不会）。调用期间临时放宽，
    # 失败与否仍以 hvigor 的 BUILD FAILED 文本和产物存在性判断。
    $prevEAP = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    # 2026-12-27 DevEco 26.0.1：hvigorw.bat 的 node 检测在本机误报 NODE_HOME 未设置
    # （即使 PATH 与 NODE_HOME 都正确）→ 直接绕开 bat，用 DevEco 自带 node 跑 hvigorw.js
    # （bat 最后执行的就是 "%NODE_EXE%" "%NODE_OPTS%" "%WRAPPER_MODULE_PATH%" %*）。
    $hvigorJs = Join-Path (Split-Path $hvigorw -Parent) 'hvigorw.js'
    $nodeExe = Join-Path $env:NODE_HOME 'node.exe'
    if ((Test-Path $hvigorJs) -and (Test-Path $nodeExe)) {
        Write-Host "  node    ：$nodeExe"
        $out = & $nodeExe $hvigorJs assembleHap --no-daemon 2>&1
    } else {
        $out = & $hvigorw assembleHap --no-daemon 2>&1
    }
    $hvigorCode = $LASTEXITCODE
    $ErrorActionPreference = $prevEAP
    # 不只匹配 BUILD FAILED 文本：hvigorw 自身的启动错误（如 NODE_HOME 未设置）也按失败处理
    $failed = ($hvigorCode -ne 0) -or ($out | Select-String -Pattern 'BUILD FAILED|ArkTS Compiler Error|^ERROR: ')
    if ($failed) {
        Write-Host "构建失败：" -ForegroundColor Red
        $out | Select-Object -Last 40
        exit 1
    }
    $out | Select-Object -Last 6
} finally {
    Pop-Location
}

$signedHap = Join-Path $proj 'entry\build\default\outputs\default\entry-default-signed.hap'
$srcHap = Join-Path $proj 'entry\build\default\outputs\default\entry-default-unsigned.hap'
# 2026-12-27 自动签名接入后 hvigor 会额外产出 entry-default-signed.hap → 优先发布签名包
$isSigned = Test-Path $signedHap
if ($isSigned) { $srcHap = $signedHap }
if (-not (Test-Path $srcHap)) { throw "未找到构建产物：$srcHap" }

New-Item -ItemType Directory -Force -Path $dist | Out-Null

# 从 AppScope/app.json5 读版本号
$appJson = Get-Content (Join-Path $proj 'AppScope\app.json5') -Raw
$ver = [regex]::Match($appJson, '"versionName"\s*:\s*"([^"]+)"').Groups[1].Value
if (-not $ver) { $ver = '1.0.0' }

$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$kind = if ($isSigned) { 'signed' } else { 'unsigned' }
$name = "GarminDash-$ver-$kind-$stamp.hap"
$dstHap = Join-Path $dist $name
Copy-Item $srcHap $dstHap -Force

$hash = (Get-FileHash $dstHap -Algorithm SHA256).Hash
$sizeKB = [math]::Round((Get-Item $dstHap).Length / 1KB, 1)

Write-Host ""
Write-Host "  ✅ 构建成功" -ForegroundColor Green
Write-Host "     产物：$dstHap"
Write-Host "     大小：$sizeKB KB"
Write-Host "     SHA256：$hash"
Write-Host "     包名：com.atlas.garmindash"
Write-Host ""
if ($isSigned) {
    Write-Host "  类型：已签名 HAP（DevEco 自动签名，可直接安装）" -ForegroundColor Green
} else {
    Write-Host "  注意：这是未签名 HAP，需用你的签名工具签名后再安装。"
}

# ── 自动部署到自动安装器目录（失败不影响构建产物）──
if (-not $NoDeploy) {
    try {
        New-Item -ItemType Directory -Force -Path $DeployDir | Out-Null
        Copy-Item $dstHap (Join-Path $DeployDir $name) -Force

        # 只保留最近 $Keep 份，避免目录无限增长
        $old = Get-ChildItem $DeployDir -Filter 'GarminDash-*.hap' -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending | Select-Object -Skip $Keep
        foreach ($o in $old) { Remove-Item $o.FullName -Force -ErrorAction SilentlyContinue }

        # 维护一份索引，方便在安装器里挑最新包
        $recent = Get-ChildItem $DeployDir -Filter 'GarminDash-*.hap' -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending
        $lines = @("Garmin 仪表盘 · 未签名 HAP 归档（自动生成，最新在上）", "目录：$DeployDir", '')
        foreach ($r in $recent) {
            $h = (Get-FileHash $r.FullName -Algorithm SHA256).Hash
            $lines += ('{0}  {1,8:N1} KB  {2}  sha256={3}' -f $r.Name, ($r.Length / 1KB), $r.LastWriteTime.ToString('yyyy-MM-dd HH:mm'), $h)
        }
        [System.IO.File]::WriteAllLines((Join-Path $DeployDir '_索引.txt'), $lines, (New-Object System.Text.UTF8Encoding($false)))

        Write-Host "     ✅ 已归档到自动安装器：$DeployDir" -ForegroundColor Green
        Write-Host "        当前保留 $($recent.Count) 份（最新 5 份，索引见 _索引.txt）"
    } catch {
        Write-Host "     ⚠ 自动归档失败（不影响构建产物）：$($_.Exception.Message)" -ForegroundColor Yellow
    }
}