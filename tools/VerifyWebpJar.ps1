param(
    [Parameter(Mandatory)][string]$Path,
    [Parameter(Mandatory)][string]$Version
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$jar = [System.IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $Path).ProviderPath)
try {
    # Also inspect class paths in multi-release JARs.
    $unrelocated = $jar.Entries | Where-Object {
        $_.FullName -cmatch '^(?:META-INF/versions/[0-9]+/)?com/twelvemonkeys/.+\.class$'
    } | Select-Object -First 1
    if ($unrelocated) {
        throw "Unrelocated TwelveMonkeys class in ${Path}: $($unrelocated.FullName)"
    }

    $provider = 'dev.cmsbp.shaded.twelvemonkeys.imageio.plugins.webp.WebPImageReaderSpi'
    if (-not $jar.GetEntry(($provider.Replace('.', '/') + '.class'))) {
        throw "Missing relocated WebP reader in $Path"
    }
    $readerRegistered = $false
    foreach ($service in ($jar.Entries | Where-Object { $_.FullName -cmatch '^META-INF/services/[^/]+$' })) {
        $reader = [System.IO.StreamReader]::new($service.Open())
        try { $providers = ($reader.ReadToEnd() -split '\r?\n') -replace '#.*$' -replace '^\s+|\s+$' }
        finally { $reader.Dispose() }
        if ($service.Name -cmatch '^com\.twelvemonkeys\.' -or ($providers -cmatch '^com\.twelvemonkeys\.')) {
            throw "Unrelocated TwelveMonkeys service in ${Path}: $($service.FullName)"
        }
        if ($service.Name -ceq 'javax.imageio.spi.ImageReaderSpi') {
            $readerRegistered = $providers -ccontains $provider
        }
    }
    if (-not $readerRegistered) { throw "Missing relocated WebP reader registration in $Path" }

    $metadataPath = if ([System.IO.Path]::GetFileName($Path) -like 'schematicsinternet-1.21.1-*') {
        'META-INF/neoforge.mods.toml'
    } else {
        'META-INF/mods.toml'
    }
    $metadata = $jar.GetEntry($metadataPath)
    if (-not $metadata) { throw "Missing $metadataPath in $Path" }
    $reader = [System.IO.StreamReader]::new($metadata.Open())
    try { $versionLine = $reader.ReadToEnd() -cmatch ('(?m)^\s*version\s*=\s*"' + [regex]::Escape($Version) + '"\s*$') }
    finally { $reader.Dispose() }
    if (-not $versionLine) { throw "Mod metadata in $Path does not match version $Version" }
} finally {
    $jar.Dispose()
}
