[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$moduleRoot = $PSScriptRoot
$projectRoot = Split-Path -Parent $moduleRoot
$zipPath = Join-Path $projectRoot 'dist\GT7-Network-v1.1.0.zip'

& (Join-Path $moduleRoot 'Build-Module.ps1') -OutputPath $zipPath

$runtimeFiles = @(
    'common.sh', 'sysctl.sh', 'dns.sh', 'network-mode.sh', 'qdisc.sh',
    'watch.sh', 'service.sh', 'action.sh', 'uninstall.sh', 'gt7-net.sh', 'customize.sh', 'band-lock.sh'
)
$forbidden = @(
    'oplus\.radio\.smart5g',
    'preferred_network_mode[0-9*]',
    'settings\s+put\s+global\s+preferred_network_mode',
    '\bqmi\b',
    '\bqrtr\b',
    '\bnet5g\b',
    'echo\s+3\s*>\s*[^\r\n]*tcp_fastopen',
    'mount\s+[^\r\n]*(system|vendor)',
    'AT\+EMMCHLCK'
)
foreach ($relativePath in $runtimeFiles) {
    $path = Join-Path $moduleRoot $relativePath
    $text = [IO.File]::ReadAllText($path)
    $rawBytes = [IO.File]::ReadAllBytes($path)
    if ($rawBytes.Length -ge 3 -and $rawBytes[0] -eq 0xEF -and $rawBytes[1] -eq 0xBB -and $rawBytes[2] -eq 0xBF) {
        throw "BOM is not allowed: $relativePath"
    }
    foreach ($pattern in $forbidden) {
        if ([Text.RegularExpressions.Regex]::IsMatch($text, $pattern, 'IgnoreCase')) {
            throw "Forbidden runtime operation '$pattern' in $relativePath"
        }
    }
}

$configText = [IO.File]::ReadAllText((Join-Path $moduleRoot 'config.conf')) -replace "`r`n", "`n"
$requiredDefaults = @(
    'QDISC_ENABLED=0',
    'PRIVATE_DNS_MODE=system',
    'NETWORK_MODE=system'
)
foreach ($defaultLine in $requiredDefaults) {
    if ($configText -notmatch "(?m)^$([regex]::Escape($defaultLine))$") {
        throw "Conservative default missing: $defaultLine"
    }
}

$installerText = [IO.File]::ReadAllText((Join-Path $moduleRoot 'customize.sh'))
foreach ($gate in @('ro.product.model', 'RMX6688', 'ro.build.version.release', 'ro.build.version.oplusrom')) {
    if (-not $installerText.Contains($gate)) { throw "Installer gate missing: $gate" }
}

$bandText = [IO.File]::ReadAllText((Join-Path $moduleRoot 'band-lock.sh'))
foreach ($required in @('AT+EPBSEH=?', 'AT+EPBSEH?', '--confirm', 'bl_restore', 'bl_valid_mask4')) {
    if (-not $bandText.Contains($required)) { throw "Band-lock safety element missing: $required" }
}

Add-Type -AssemblyName System.IO.Compression.FileSystem
$archive = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
try {
    $names = @($archive.Entries | ForEach-Object { $_.FullName })
    if ($names.Count -ne 17) { throw "Unexpected ZIP entry count: $($names.Count)" }
    if ($names -contains 'system/') { throw 'Module must not mount a system directory.' }
    if (-not ($names -contains 'service.sh' -and $names -contains 'uninstall.sh')) {
        throw 'Boot service or uninstall restore is missing.'
    }
}
finally {
    $archive.Dispose()
}

Write-Output 'PASS: package structure, conservative defaults and forbidden-operation checks'
