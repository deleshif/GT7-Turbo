[CmdletBinding()]
param(
    [string]$OutputPath = (Join-Path (Split-Path -Parent $PSScriptRoot) 'dist\GT7-Network-v1.1.0.zip')
)

$ErrorActionPreference = 'Stop'
$moduleRoot = $PSScriptRoot
$payload = @(
    'META-INF/com/google/android/update-binary',
    'META-INF/com/google/android/updater-script',
    'module.prop',
    'customize.sh',
    'config.conf',
    'common.sh',
    'sysctl.sh',
    'dns.sh',
    'network-mode.sh',
    'qdisc.sh',
    'band-lock.sh',
    'watch.sh',
    'service.sh',
    'action.sh',
    'uninstall.sh',
    'gt7-net.sh',
    'README.md'
)

foreach ($relativePath in $payload) {
    $sourcePath = Join-Path $moduleRoot ($relativePath -replace '/', '\')
    if (-not (Test-Path -LiteralPath $sourcePath -PathType Leaf)) {
        throw "Missing module payload: $relativePath"
    }
}

if ([IO.Path]::GetExtension($OutputPath) -ne '.zip') {
    throw 'OutputPath must name a .zip file.'
}
$outputDirectory = Split-Path -Parent $OutputPath
if (-not [IO.Path]::IsPathRooted($OutputPath)) {
    $OutputPath = Join-Path (Get-Location) $OutputPath
    $outputDirectory = Split-Path -Parent $OutputPath
}
New-Item -ItemType Directory -Force -Path $outputDirectory | Out-Null

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
$fileStream = [IO.File]::Open($OutputPath, [IO.FileMode]::Create)
try {
    $archive = [System.IO.Compression.ZipArchive]::new(
        $fileStream,
        [System.IO.Compression.ZipArchiveMode]::Create,
        $false
    )
    try {
        foreach ($relativePath in $payload) {
            $sourcePath = Join-Path $moduleRoot ($relativePath -replace '/', '\')
            $text = [IO.File]::ReadAllText($sourcePath)
            if ($text.Contains([char]0)) { throw "NUL byte in $relativePath" }
            $text = $text -replace "`r`n", "`n" -replace "`r", "`n"
            $entry = $archive.CreateEntry($relativePath, [System.IO.Compression.CompressionLevel]::Optimal)
            $entry.LastWriteTime = [DateTimeOffset]::Parse('2026-12-29T00:00:00Z')
            $entryStream = $entry.Open()
            try {
                $bytes = $utf8NoBom.GetBytes($text)
                $entryStream.Write($bytes, 0, $bytes.Length)
            }
            finally {
                $entryStream.Dispose()
            }
        }
    }
    finally {
        $archive.Dispose()
    }
}
finally {
    $fileStream.Dispose()
}

$readArchive = [System.IO.Compression.ZipFile]::OpenRead($OutputPath)
try {
    $entryNames = @($readArchive.Entries | ForEach-Object { $_.FullName })
    foreach ($relativePath in $payload) {
        if ($entryNames -notcontains $relativePath) { throw "ZIP entry missing: $relativePath" }
    }
    foreach ($entryName in $entryNames) {
        if ($entryName.StartsWith('system/') -or $entryName.Contains('../') -or $entryName.Contains('..\')) {
            throw "Unsafe or mounted-system ZIP entry: $entryName"
        }
    }
}
finally {
    $readArchive.Dispose()
}

$hash = (Get-FileHash -Algorithm SHA256 -LiteralPath $OutputPath).Hash.ToLowerInvariant()
$hashPath = Join-Path $outputDirectory 'GT7-Network-v1.1.0.sha256'
[IO.File]::WriteAllText($hashPath, "$hash  GT7-Network-v1.1.0.zip`n", $utf8NoBom)
Write-Output "Built: $OutputPath"
Write-Output "SHA256: $hash"
Write-Output "Entries: $($payload.Count)"
