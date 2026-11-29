# 1.20.1 Forge 构建脚本（与 build.ps1 分开，避免两套 classpath 互相干扰）
# 用法： powershell -NoProfile -ExecutionPolicy Bypass -File .\build1201.ps1
#        powershell -NoProfile -ExecutionPolicy Bypass -File .\build1201.ps1 -NoInstall
#
# 路径全部可以通过参数覆盖，默认值按「本机装了 Prism/HMCL 的常见布局」猜测：
#   1) 显式给 -McDir / -Instance（推荐，换机器只改这一处）
#   2) 不给就让脚本自己在 .minecraft/versions 下找 1.20.1 + Forge 的那个实例
param(
    [switch]$NoInstall,
    [switch]$CompileOnly,
    [string]$McDir = "",
    [string]$Instance = ""
)

$ErrorActionPreference = "Stop"
$root = $PSScriptRoot
$m1201 = Join-Path $root "build\1201"
$srcDir = Join-Path $root "src1201\java"
$resDir = Join-Path $root "src1201\resources"
$classesDir = Join-Path $m1201 "classes"
$toolClasses = Join-Path $m1201 "tools-classes"
$jarName = "schematicsinternet-1.20.1-0.1.1.jar"
$jarPath = Join-Path $m1201 $jarName

# ---------- 0. 定位实例（不再硬编码 D:\mc） ----------
if (-not $McDir) {
    foreach ($guess in @(
            (Join-Path $env:APPDATA ".minecraft"),
            (Join-Path $env:USERPROFILE ".minecraft"),
            (Join-Path $env:USERPROFILE "AppData\Roaming\.minecraft"),
            "D:\mc\.minecraft", "C:\mc\.minecraft", "/mc/.minecraft"
        )) {
        if (Test-Path (Join-Path $guess "libraries")) { $McDir = $guess; break }
    }
}
if (-not $McDir -or -not (Test-Path (Join-Path $McDir "libraries"))) {
    throw "找不到 Minecraft 目录（libraries 不存在）。请用 -McDir <你的 .minecraft 路径> 指定"
}
$libsRoot = Join-Path $McDir "libraries"

$versionsDir = Join-Path $McDir "versions"
if (-not $Instance) {
    $cand = Get-ChildItem $versionsDir -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match '1\.20\.1' -and (Test-Path (Join-Path $_.FullName "mods")) } |
        Sort-Object Name | Select-Object -First 1
    if (-not $cand) {
        $cand = Get-ChildItem $versionsDir -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match '1\.20\.1' } | Sort-Object Name | Select-Object -First 1
    }
    if (-not $cand) { throw "在 $versionsDir 下找不到 1.20.1 实例，请用 -Instance 指定" }
    $Instance = $cand.Name
}
$versionDir = Join-Path $versionsDir $Instance
$verJson = Get-ChildItem $versionDir -Filter "*.json" -ErrorAction SilentlyContinue |
    Sort-Object Name | Select-Object -First 1
if (-not $verJson) { throw "实例 $Instance 下没有版本 json" }
$verJson = $verJson.FullName
$modsDir = Join-Path $versionDir "mods"

$javac = "javac"    # Zulu 21 / JDK 21 在 PATH 上，用 --release 17 产出 1.20.1 需要的字节码
$java = "java"

function Log($m) { Write-Host "[1201] $m" }

# ---------- 1. 组 classpath ----------
$forgeVer = "1.20.1-47.4.28"

$cp = New-Object System.Collections.Generic.List[string]

# 1.1 版本 JSON 里的依赖库（跳过原版 client jar —— 用我们重映射过的可读名版本替代）
$json = Get-Content $verJson -Raw -Encoding UTF8 | ConvertFrom-Json
foreach ($lib in $json.libraries) {
    if ($null -eq $lib.downloads -or $null -eq $lib.downloads.artifact) { continue }
    $rel = $lib.downloads.artifact.path
    if ($rel -match 'com/mojang/minecraft-client') { continue }
    $full = Join-Path $libsRoot $rel
    if (Test-Path $full) { $cp.Add($full) }
}

# 1.2 重映射后的 MC 与 Forge（可读名）
$mcMojmap = Join-Path $m1201 "mc-1.20.1-mojmap.jar"
$forgeNamed = Join-Path $m1201 "forge-client-named.jar"
foreach ($p in @($mcMojmap, $forgeNamed)) {
    if (-not (Test-Path $p)) {
        Log "缺少 $(Split-Path $p -Leaf)，自动跑 tools1201\bootstrap.ps1 拉齐映射"
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $root "tools1201\bootstrap.ps1") -McDir $McDir -ForgeVer $forgeVer
        if ($LASTEXITCODE -ne 0 -or -not (Test-Path $p)) { throw "自动生成映射失败，见上面的 bootstrap 输出" }
    }
    $cp.Add($p)
}

# 1.2b Forge 框架本体（这个整合包版本的 JSON 里没列，必须手动补，
#      否则 net.minecraftforge.fml.common / client.event 全部找不到）
foreach ($a in @("forge/$forgeVer/forge-$forgeVer-universal.jar",
                 "fmlcore/$forgeVer/fmlcore-$forgeVer.jar",
                 "javafmllanguage/$forgeVer/javafmllanguage-$forgeVer.jar",
                 "mclanguage/$forgeVer/mclanguage-$forgeVer.jar",
                 "lowcodelanguage/$forgeVer/lowcodelanguage-$forgeVer.jar")) {
    $full = Join-Path $libsRoot ("net/minecraftforge/" + ($a -replace '/', '\'))
    if (-not (Test-Path $full)) { throw "缺少 Forge 框架 jar：$full" }
    $cp.Add($full)
}

# 1.3 目标模组
#     Create 是必需的；CyberGoggles 只在「重映射继承链」里当辅助来源，缺了也能编。
$createJar = Join-Path $modsDir "create-1.20.1-6.0.8.jar"
if (-not (Test-Path $createJar)) {
    throw "缺少 $createJar（1.20.1 版需要 Create 6.0.8，丢进实例 mods 即可）"
}
$cp.Add($createJar)

$gogglesJar = Join-Path $modsDir "CreateCyberGoggles-1.20.1-7.2.3-Forge.jar"
if (-not (Test-Path $gogglesJar)) {
    $gogglesJar = Get-ChildItem $modsDir -Filter "*CyberGoggles*.jar" -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending | Select-Object -First 1
    if ($gogglesJar) { $gogglesJar = $gogglesJar.FullName }
}
if ($gogglesJar -and (Test-Path $gogglesJar)) {
    $cp.Add($gogglesJar)
    Log "CyberGoggles：$(Split-Path $gogglesJar -Leaf)"
} else {
    $gogglesJar = $null
    Log "提示：没找到 CreateCyberGoggles（可选，只影响重映射的继承链宽度）"
}

# 1.4 内置 WebP 解码器（编译期需要 ImageIO API 已在 JDK 里，这里只是保持一致）
Get-ChildItem (Join-Path $root "lib\webp") -Filter *.jar | ForEach-Object { $cp.Add($_.FullName) }

# 1.5 catnip：1.20.1 的 Create 把 net.createmod.catnip.** jarjar 进了自己的 jar，
#     编译期需要单独一份解压出来的 jar（SchematicPreviewPanel 用 UIRenderHelper / SchematicLevel）。
$catnipJar = Join-Path $m1201 "ponder-catnip.jar"
if (-not (Test-Path $catnipJar)) {
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $czip = [System.IO.Compression.ZipFile]::OpenRead($createJar)
    try {
        $pe = $czip.Entries | Where-Object { $_.FullName -match '^META-INF/jarjar/ponder-.*\.jar$' } | Select-Object -First 1
        if ($pe) {
            [System.IO.Compression.ZipFileExtensions]::ExtractToFile($pe, $catnipJar, $true)
            Log "catnip：从 $(Split-Path $createJar -Leaf) 解出 $(Split-Path $catnipJar -Leaf)"
        }
    } finally {
        $czip.Dispose()
    }
}
if (Test-Path $catnipJar) {
    $cp.Add($catnipJar)
} else {
    throw "Create jar 里没有 META-INF/jarjar/ponder-*.jar（拿不到 catnip），无法编译"
}

$cpStr = ($cp -join ";")
Log ("classpath entries: " + $cp.Count)

# ---------- 2. 编译 ----------
if (Test-Path $classesDir) { Remove-Item $classesDir -Recurse -Force }
New-Item -ItemType Directory -Force -Path $classesDir | Out-Null
$sources = Get-ChildItem $srcDir -Recurse -Filter *.java | ForEach-Object { $_.FullName }
Log ("编译 " + $sources.Count + " 个源文件（--release 17）")

$argFile = Join-Path $m1201 "javac-args.txt"
$sb = New-Object System.Text.StringBuilder
[void]$sb.AppendLine("-encoding UTF-8")
[void]$sb.AppendLine("--release 17")
[void]$sb.AppendLine("-nowarn")
# javac 的 @argfile 会把反斜杠当转义符吃掉（C:Users...），统一换成正斜杠
[void]$sb.AppendLine("-classpath `"$($cpStr.Replace('\', '/'))`"")
[void]$sb.AppendLine("-d `"$($classesDir.Replace('\', '/'))`"")
foreach ($s in $sources) { [void]$sb.AppendLine('"' + $s.Replace('\', '/') + '"') }
[System.IO.File]::WriteAllText($argFile, $sb.ToString(), (New-Object System.Text.UTF8Encoding($false)))

& $javac "@$argFile"
if ($LASTEXITCODE -ne 0) { throw "javac 失败（exit $LASTEXITCODE）" }
$classCount = (Get-ChildItem $classesDir -Recurse -Filter *.class).Count
Log "编译通过：$classCount 个 class"

if ($CompileOnly) { Log "仅编译模式，结束"; return }

# ---------- 3. 重映射（可读名 → SRG 成员名，类名保持不变） ----------
$toSrg = Join-Path $m1201 "toSrg.tsrg"
if (-not (Test-Path $toSrg)) { throw "缺少 $toSrg" }
$auxList = @($forgeNamed, $mcMojmap, $createJar, $catnipJar)
if ($gogglesJar) { $auxList += $gogglesJar }
$aux = ($auxList | Where-Object { $_ -and (Test-Path $_) }) -join ";"
$remapped = Join-Path $m1201 "remapped.jar"
if (Test-Path $remapped) { Remove-Item $remapped -Force }
Log "重映射（含继承链传播）"
# Reobf 用 ASM 实现，运行它自己也要 ASM 本体在 classpath 上
$asmJars = Get-ChildItem (Join-Path $libsRoot "org\ow2\asm") -Recurse -Filter *.jar |
    Where-Object { $_.FullName -match '9\.9\.1' } |
    ForEach-Object { $_.FullName }
if (-not $asmJars) { throw "找不到 ASM 9.9.1（Reobf 需要）" }

# Reobf 是仓库里的源码（tools1201/Reobf.java），先编出来；换机器靠这一步，不需要预生成产物
if (-not (Test-Path (Join-Path $toolClasses "Reobf.class"))) {
    New-Item -ItemType Directory -Force -Path $toolClasses | Out-Null
    Log "编译 tools1201/Reobf.java"
    & $javac -encoding UTF-8 --release 17 -nowarn -proc:none -cp ($asmJars -join ";") `
        -d $toolClasses (Join-Path $root "tools1201\Reobf.java")
    if ($LASTEXITCODE -ne 0) { throw "Reobf 编译失败" }
}
$reobfCp = (@($toolClasses) + $asmJars) -join ";"
& $java "-Dfile.encoding=UTF-8" "-cp" $reobfCp "Reobf" $toSrg $classesDir $aux $remapped
if ($LASTEXITCODE -ne 0) { throw "Reobf 失败（exit $LASTEXITCODE）" }

# ---------- 4. 打包 ----------
$stage = Join-Path $m1201 "stage"
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
New-Item -ItemType Directory -Force -Path $stage | Out-Null

# 4.1 重映射后的类（Expand-Archive 不认 .jar；ExtractToDirectory 又不允许覆盖同名条目）
Add-Type -AssemblyName System.IO.Compression.FileSystem
function Extract-Jar($jar, $dest) {
    $zip = [System.IO.Compression.ZipFile]::OpenRead($jar)
    try {
        foreach ($e in $zip.Entries) {
            if ([string]::IsNullOrEmpty($e.Name)) { continue }
            $target = Join-Path $dest $e.FullName
            $dir = Split-Path $target -Parent
            if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
            [System.IO.Compression.ZipFileExtensions]::ExtractToFile($e, $target, $true)
        }
    } finally {
        $zip.Dispose()
    }
}
Extract-Jar $remapped $stage

# 4.2 资源（mods.toml 等）
Copy-Item (Join-Path $resDir "*") $stage -Recurse -Force

# 4.3 内置 WebP 解码器：**重定位**后合进 jar（不能直接摊进根目录）
#     1.20.1 Forge 同样把 mod jar 当 JPMS 自动模块并 export 全部包；别的模组（YACL / Fragmentum
#     那条线）也会自带 TwelveMonkeys，不搬包名就会在模块解析期直接崩：
#     ResolutionException: Modules schematicsinternet and com.twelvemonkeys.imageio.core
#       export package com.twelvemonkeys.imageio.color ...
#     注意：这一步必须在 Reobf 之后，否则搬过名的类还得再过一遍重映射。
$shadeFrom = "com.twelvemonkeys"
$shadeTo = "dev.cmsbp.shaded.twelvemonkeys"
$webpJars1201 = Get-ChildItem (Join-Path $root "lib\webp") -Filter *.jar
if ($webpJars1201.Count -gt 0) {
    $toolsOut = Join-Path $m1201 "tools-classes"
    New-Item -ItemType Directory -Force -Path $toolsOut | Out-Null
    & $javac -encoding UTF-8 --release 17 -nowarn -proc:none -cp ($asmJars -join ";") `
        -d $toolsOut (Join-Path $root "tools\JarShade.java")
    if ($LASTEXITCODE -ne 0) { throw "JarShade 编译失败" }
    $shaded = Join-Path $m1201 "shaded.jar"
    & $java -cp (@($toolsOut) + $asmJars -join ";") buildtools.JarShade `
        (Join-Path $root "lib\webp") $stage $shaded $shadeFrom $shadeTo
    if ($LASTEXITCODE -ne 0) { throw "JarShade 合并失败" }
    Remove-Item $stage -Recurse -Force
    New-Item -ItemType Directory -Force -Path $stage | Out-Null
    Extract-Jar $shaded $stage
    Remove-Item $shaded -Force
    # 重定位后的类名是 dev.cmsbp.shaded.*，与 SRG 重映射无关；再补一次 resources
    Copy-Item (Join-Path $resDir "*") $stage -Recurse -Force
} else {
    Write-Warning "lib\webp 里没有解码器 jar，封面图将无法显示"
}

# 4.4 去掉 jar 里不该有的签名/元信息
Get-ChildItem $stage -Recurse -Filter "*.SF" | Remove-Item -Force
Get-ChildItem $stage -Recurse -Filter "*.DSA" | Remove-Item -Force
Get-ChildItem $stage -Recurse -Filter "*.RSA" | Remove-Item -Force
if (Test-Path (Join-Path $stage "META-INF\maven")) { Remove-Item (Join-Path $stage "META-INF\maven") -Recurse -Force }

if (Test-Path $jarPath) { Remove-Item $jarPath -Force }
Add-Type -AssemblyName System.IO.Compression.FileSystem
# 手工写 zip：ZipFile.CreateFromDirectory 在 .NET Framework 上会把分隔符写成反斜杠，
# 生成的 jar 里路径变 dev\cmsbp\...，JVM 直接找不到类。
$zip = [System.IO.Compression.ZipFile]::Open($jarPath, [System.IO.Compression.ZipArchiveMode]::Create)
try {
    $stageTrim = $stage.TrimEnd('\').Length + 1
    # 固定时间戳：条目时间来自 staging 文件的写入时刻，不固定的话同样的源码会产出不同 SHA256
    $fixed = [DateTimeOffset]::new(1980, 1, 1, 0, 0, 0, [TimeSpan]::Zero)
    Get-ChildItem $stage -Recurse -File | Sort-Object FullName | ForEach-Object {
        $rel = $_.FullName.Substring($stageTrim).Replace('\', '/')
        $entry = $zip.CreateEntry($rel, [System.IO.Compression.CompressionLevel]::Optimal)
        $entry.LastWriteTime = $fixed
        $es = $entry.Open()
        $fs = [System.IO.File]::OpenRead($_.FullName)
        try { $fs.CopyTo($es) } finally { $fs.Dispose(); $es.Dispose() }
    }
} finally {
    $zip.Dispose()
}

$size = "{0:N1} KB" -f ((Get-Item $jarPath).Length / 1KB)
$jarClasses = (& jar tf $jarPath | Select-String -Pattern '\.class$').Count
$hash = (Get-FileHash $jarPath -Algorithm SHA256).Hash
Log "产物 $jarName（$size，$jarClasses 个 class）SHA256=$hash"

# ---------- 5. 安装 ----------
if (-not $NoInstall) {
    if (-not (Test-Path $modsDir)) { throw "mods 目录不存在：$modsDir" }
    Get-ChildItem $modsDir -File | Where-Object { $_.Name -match "^(cmsblueprints|blueprintnet|schematicsinternet)-.*\.jar$" } | Remove-Item -Force
    Copy-Item $jarPath (Join-Path $modsDir $jarName) -Force
    $downloads = Join-Path $env:USERPROFILE "Downloads"
    if (Test-Path $downloads) { Copy-Item $jarPath (Join-Path $downloads $jarName) -Force }
    Log "已安装到 $modsDir"
    $installed = Get-FileHash (Join-Path $modsDir $jarName) -Algorithm SHA256
    Log ("实例内哈希 " + $installed.Hash + " 一致=" + ($installed.Hash -eq $hash))
}
