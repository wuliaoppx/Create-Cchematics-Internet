# 1.20.1 映射前置物：一次从公开源把 4 阶段的输入全部拉齐
#
# 这个脚本做的事对应 README 第 8 节的 4 阶段管线里「前三步」：
#   1. 下 Mojang client.jar（混淆）与 client_mappings（proguard，official 名）
#   2. 下 Forge mcp_config（含 obf -> SRG 的 joined.tsrg）
#   3. MakeMappings.py 合成 mojmap.tsrg（obf→official）与 toSrg.tsrg（official→SRG）
#   4. TsrgRemap 把混淆 client.jar 重映射成可读名 → build/1201/mc-1.20.1-mojmap.jar
#   5. forge-*-client.jar 直接取自实例 libraries（installer 生成的，本地才有）
#
# 生成物全部落在 build/1201/（gitignore），因此**每次换机器都要跑一次**；
# build1201.ps1 会自动调用（`-Bootstrap`），也可以单独跑。
#
# 用法：
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\tools1201\bootstrap.ps1
#   powershell -NoProfile -ExecutionPolicy Bypass -File .\tools1201\bootstrap.ps1 -Force
param(
    [string]$McDir = "",
    [string]$ForgeVer = "1.20.1-47.4.28",
    [string]$McVer = "1.20.1",
    [string]$McMeta = "1.20.1-20230612.114412",
    [string]$McpVer = "1.20.1-20230612.114412",
    [switch]$Force
)

$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
$m1201 = Join-Path $root "build\1201"
$dl = Join-Path $m1201 "downloads"
New-Item -ItemType Directory -Force -Path $m1201, $dl | Out-Null

function Log($m) { Write-Host "[bootstrap] $m" }
function Fail($m) { Write-Host "[bootstrap] 失败：$m" -ForegroundColor Red; exit 1 }

if (-not $McDir) {
    foreach ($guess in @((Join-Path $env:APPDATA ".minecraft"), (Join-Path $env:USERPROFILE ".minecraft"),
            "D:\mc\.minecraft", "C:\mc\.minecraft")) {
        if ($guess -and (Test-Path (Join-Path $guess "libraries"))) { $McDir = $guess; break }
    }
}
if (-not $McDir) { Fail "找不到 .minecraft，请用 -McDir 指定" }

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
function Fetch($url, $dest) {
    if ((Test-Path $dest) -and -not $Force) { Log "已存在，跳过 $(Split-Path $dest -Leaf)"; return }
    Log "下载 $url"
    try {
        $wc = New-Object System.Net.WebClient
        $wc.Headers.Add("User-Agent", "schematicsinternet-bootstrap")
        $wc.DownloadFile($url, $dest)
    } catch { Fail "下载失败 $url : $($_.Exception.Message)" }
}

# ---------- 1. Mojang：混淆 client.jar + client_mappings
$verJson = Join-Path $dl "$McVer.json"
if (-not (Test-Path $verJson) -or $Force) {
    Fetch "https://piston-meta.mojang.com/mc/game/version_manifest_v2.json" (Join-Path $dl "version_manifest.json")
    $mf = Get-Content (Join-Path $dl "version_manifest.json") -Raw -Encoding UTF8 | ConvertFrom-Json
    $entry = $mf.versions | Where-Object { $_.id -eq $McVer } | Select-Object -First 1
    if (-not $entry) { Fail "Mojang 版本清单里没有 $McVer" }
    Fetch $entry.url $verJson
}
if (-not (Test-Path $verJson)) { Fail "拿不到 $McVer 的版本 json" }
$vj = Get-Content $verJson -Raw -Encoding UTF8 | ConvertFrom-Json
$clientUrl = $vj.downloads.client.url
$mapUrl = $vj.downloads.client_mappings.url
Fetch $clientUrl (Join-Path $dl "client-$McVer.jar")
Fetch $mapUrl (Join-Path $dl "client_mappings-$McVer.txt")

# ---------- 2. Forge mcp_config：obf -> SRG
$mcpZip = Join-Path $dl "mcp_config-$McpVer.zip"
Fetch "https://maven.minecraftforge.net/de/oceanlabs/mcp/mcp_config/$McpVer/mcp_config-$McpVer.zip" $mcpZip
Add-Type -AssemblyName System.IO.Compression.FileSystem
$joined = Join-Path $dl "joined.tsrg"
if ($Force -or -not (Test-Path $joined)) {
    $z = [System.IO.Compression.ZipFile]::OpenRead($mcpZip)
    $e = $z.Entries | Where-Object { $_.FullName -match 'joined\.tsrg$' } | Select-Object -First 1
    if (-not $e) { $z.Dispose(); Fail "mcp_config 里没有 joined.tsrg" }
    [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e, $joined, $true)
    $z.Dispose()
    Log "解出 joined.tsrg"
}

# ---------- 3. 合成两份 tsrg
$py = Get-Command python -ErrorAction SilentlyContinue
if (-not $py) { Fail "需要 python 3 来跑 tools1201\MakeMappings.py" }
$mojmap = Join-Path $m1201 "mojmap.tsrg"
$toSrg = Join-Path $m1201 "toSrg.tsrg"
if ($Force -or -not (Test-Path $toSrg)) {
    & $py.Source (Join-Path $PSScriptRoot "MakeMappings.py") (Join-Path $dl "client_mappings-$McVer.txt") $joined $m1201
    if ($LASTEXITCODE -ne 0) { Fail "MakeMappings.py 返回 $LASTEXITCODE" }
}
if (-not (Test-Path $mojmap)) { Fail "没生成 $mojmap" }

# ---------- 4. 混淆 client.jar -> 可读名（javac 用）
$asm = @('asm', 'asm-commons', 'asm-tree', 'asm-util', 'asm-analysis') | ForEach-Object {
    $hit = Get-ChildItem (Join-Path $McDir "libraries\org\ow2\asm\$_") -Recurse -Filter "*.jar" -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -notmatch 'sources|javadoc' } | Sort-Object Name -Descending | Select-Object -First 1
    if ($hit) { $hit.FullName }
}
$asmCp = ($asm | Where-Object { $_ }) -join ";"
$toolOut = Join-Path $m1201 "tools-classes"
New-Item -ItemType Directory -Force -Path $toolOut | Out-Null
& javac -encoding UTF-8 --release 17 -nowarn -proc:none -cp $asmCp -d $toolOut `
    (Join-Path $PSScriptRoot "TsrgRemap.java")
if ($LASTEXITCODE -ne 0) { Fail "TsrgRemap 编译失败" }

$mcMojmap = Join-Path $m1201 "mc-$McVer-mojmap.jar"
if ($Force -or -not (Test-Path $mcMojmap)) {
    & java -cp "$asmCp;$toolOut" TsrgRemap $mojmap (Join-Path $dl "client-$McVer.jar") $mcMojmap
    if ($LASTEXITCODE -ne 0) { Fail "TsrgRemap 返回 $LASTEXITCODE" }
}

# ---------- 5. forge-client.jar（installer 产物，只有实例里有）
$forgeNamed = Join-Path $m1201 "forge-client-named.jar"
$src = Get-ChildItem (Join-Path $McDir "libraries\net\minecraftforge\forge\$ForgeVer") -Filter "forge-$ForgeVer-client.jar" -ErrorAction SilentlyContinue |
    Select-Object -First 1
if (-not $src) { Fail "实例里没有 forge-$ForgeVer-client.jar（先用 Forge 安装器装一次 $ForgeVer）" }
Copy-Item $src.FullName $forgeNamed -Force

Log "完成：$m1201"
Log "  mojmap.tsrg / toSrg.tsrg / mc-$McVer-mojmap.jar / forge-client-named.jar"