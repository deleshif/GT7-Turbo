[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Menu', 'Validate', 'Status', 'Apply', 'Pick', 'Undo', 'Restore', 'Freeze', 'Unfreeze', 'BgRestrict', 'BgRelease', 'AppLog', 'Health')]
    [string]$Mode,

    [ValidateSet('Safe', 'Optional', 'Blocked', 'All')]
    [string]$Profile = 'Safe',

    [string]$Package,

    [ValidateRange(0, 60)]
    [int]$TrialDays = 0,

    [string]$AdbPath,

    [string]$StatePath
)

$ErrorActionPreference = 'Stop'

$script:Adb = $AdbPath
$script:ResolvedAdb = $null
$script:Root = $PSScriptRoot
$script:CatalogFile = Join-Path $script:Root 'Debloat-Catalog.tsv'
$script:ProtectedFile = Join-Path $script:Root 'Debloat-Protected.txt'
$script:ReportDirectory = Join-Path $script:Root 'reports'
$script:BackupDirectory = Join-Path $script:Root 'backups'
if ([string]::IsNullOrWhiteSpace($StatePath)) {
    $script:StateFile = Join-Path $script:Root 'debloat-state.json'
} else {
    $script:StateFile = $StatePath
}

function Resolve-AdbExecutable {
    if (-not [string]::IsNullOrWhiteSpace($script:ResolvedAdb)) {
        return $script:ResolvedAdb
    }

    $candidates = @()
    if (-not [string]::IsNullOrWhiteSpace($script:Adb)) {
        $candidates += $script:Adb
    } elseif (-not [string]::IsNullOrWhiteSpace($env:GT7_ADB_PATH)) {
        $candidates += $env:GT7_ADB_PATH
    } else {
        $localConfigPath = Join-Path $script:Root 'GT7-Turbo.local.json'
        if (Test-Path -LiteralPath $localConfigPath -PathType Leaf) {
            try {
                $localConfig = Get-Content -Raw -LiteralPath $localConfigPath | ConvertFrom-Json
                if (-not [string]::IsNullOrWhiteSpace([string]$localConfig.AdbPath)) {
                    $candidates += [string]$localConfig.AdbPath
                }
            } catch {
                throw "Invalid local ADB config '$localConfigPath': $($_.Exception.Message)"
            }
        }
        $candidates += (Join-Path $script:Root 'platform-tools\adb.exe')
        $candidates += 'adb'
    }

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            $script:ResolvedAdb = (Resolve-Path -LiteralPath $candidate).Path
            return $script:ResolvedAdb
        }
        $command = Get-Command -Name $candidate -CommandType Application -ErrorAction SilentlyContinue
        if ($command) {
            $script:ResolvedAdb = $command.Source
            return $script:ResolvedAdb
        }
    }

    throw 'ADB was not found. Pass -AdbPath, set GT7_ADB_PATH, configure GT7-Turbo.local.json, or add adb to PATH.'
}

function Invoke-Adb {
    param([string[]]$AdbArguments)

    $adb = Resolve-AdbExecutable
    $output = & $adb @AdbArguments
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
        throw "adb $($AdbArguments -join ' ') failed with exit code ${exitCode}: $(@($output) -join ' ')"
    }
    return $output
}

function Invoke-AdbCapture {
    param([string[]]$AdbArguments)

    $adb = Resolve-AdbExecutable
    $previousPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = @(& $adb @AdbArguments 2>&1 | ForEach-Object { $_.ToString() })
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousPreference
    }
    return [PSCustomObject]@{
        ExitCode = $exitCode
        Output   = $output
        Text     = (($output -join "`n").Replace("`r", '')).Trim()
    }
}

function Get-AdbText {
    param([string[]]$AdbArguments)

    $output = Invoke-Adb -AdbArguments $AdbArguments
    return ((@($output) -join "`n").Replace("`r", '')).Trim()
}

function Get-DeviceProperty {
    param([string]$Name)
    return Get-AdbText -AdbArguments @('shell', 'getprop', $Name)
}

function Assert-TargetDevice {
    $serialResult = Invoke-AdbCapture -AdbArguments @('get-serialno')
    $serial = $serialResult.Text
    if ($serialResult.ExitCode -ne 0 -or [string]::IsNullOrWhiteSpace($serial) -or $serial -match 'no devices|offline|error:') {
        throw 'No ADB device is connected. Connect the phone over USB or wireless ADB first.'
    }

    $model = Get-DeviceProperty -Name 'ro.product.model'
    $device = Get-DeviceProperty -Name 'ro.product.device'
    $build = Get-DeviceProperty -Name 'ro.build.display.id'
    $android = Get-DeviceProperty -Name 'ro.build.version.release'
    $oplus = Get-DeviceProperty -Name 'ro.build.version.oplusrom'

    if ($model -ne 'RMX6688') {
        throw "This catalog is only for realme GT7 RMX6688. Connected model: '$model'."
    }
    if ($android -ne '17' -or $oplus -notmatch '^V17\.') {
        throw "This catalog requires Android 17 and ColorOS 17. Found Android '$android', OPlus '$oplus'."
    }

    return [PSCustomObject]@{
        Serial  = $serial
        Model   = $model
        Device  = $device
        Build   = $build
        Android = $android
        OPlus   = $oplus
    }
}

function Get-Catalog {
    if (-not (Test-Path -LiteralPath $script:CatalogFile -PathType Leaf)) {
        throw "Catalog not found: $($script:CatalogFile)"
    }

    $entries = @()
    foreach ($line in (Get-Content -LiteralPath $script:CatalogFile -Encoding UTF8)) {
        $trimmed = $line.Trim()
        if ($trimmed.Length -eq 0) { continue }
        if ($trimmed.StartsWith('#')) { continue }

        $parts = $trimmed.Split('|')
        if ($parts.Count -lt 5) { continue }

        $note = ''
        if ($parts.Count -gt 5) { $note = $parts[5].Trim() }

        $entries += [PSCustomObject]@{
            Package  = $parts[0].Trim()
            Risk     = $parts[1].Trim()
            Profile  = $parts[2].Trim()
            Category = $parts[3].Trim()
            Name     = $parts[4].Trim()
            Note     = $note
        }
    }
    return $entries
}

function Get-ProtectedRegexes {
    if (-not (Test-Path -LiteralPath $script:ProtectedFile -PathType Leaf)) {
        throw "Protected list not found: $($script:ProtectedFile)"
    }

    $regexes = @()
    foreach ($line in (Get-Content -LiteralPath $script:ProtectedFile -Encoding UTF8)) {
        $trimmed = $line.Trim()
        if ($trimmed.Length -eq 0) { continue }
        if ($trimmed.StartsWith('#')) { continue }
        $escaped = [regex]::Escape($trimmed) -replace '\\\*', '.*'
        $regexes += "(?i)^$escaped$"
    }
    return $regexes
}

function Get-ComponentPackageName {
    param([string]$Text)

    $match = [regex]::Match($Text, '(?m)(?<pkg>[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+)/[A-Za-z0-9_.$]+')
    if ($match.Success) {
        return $match.Groups['pkg'].Value
    }
    return $null
}

function Get-DynamicProtectedPackages {
    $result = @()

    $homeResolution = Invoke-AdbCapture -AdbArguments @('shell', 'cmd', 'package', 'resolve-activity', '--brief', '-a', 'android.intent.action.MAIN', '-c', 'android.intent.category.HOME')
    $launcher = Get-ComponentPackageName -Text $homeResolution.Text
    if ($launcher) { $result += $launcher }

    $ime = Get-AdbText -AdbArguments @('shell', 'settings', 'get', 'secure', 'default_input_method')
    $keyboard = Get-ComponentPackageName -Text $ime
    if ($keyboard) { $result += $keyboard }

    $dial = Invoke-AdbCapture -AdbArguments @('shell', 'cmd', 'package', 'resolve-activity', '--brief', '-a', 'android.intent.action.DIAL')
    $dialer = Get-ComponentPackageName -Text $dial.Text
    if ($dialer) { $result += $dialer }

    return @($result | Where-Object { $_ } | Select-Object -Unique)
}

function Test-IsProtected {
    param(
        [string]$PackageName,
        [string[]]$Regexes,
        [string[]]$Dynamic
    )

    foreach ($item in $Dynamic) {
        if ($item -and $item -ieq $PackageName) { return $true }
    }
    foreach ($regex in $Regexes) {
        if ($PackageName -match $regex) { return $true }
    }
    return $false
}

function Get-InstalledSet {
    $set = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($line in (Invoke-Adb -AdbArguments @('shell', 'pm', 'list', 'packages'))) {
        $trimmed = $line.Trim()
        if ($trimmed.StartsWith('package:')) {
            [void]$set.Add($trimmed.Substring(8).Trim())
        }
    }
    return $set
}

function Get-PackageStates {
    param([string[]]$PackageNames)

    $wanted = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $PackageNames) {
        if (-not [string]::IsNullOrWhiteSpace($name)) { [void]$wanted.Add($name) }
    }

    $states = @{}
    if ($wanted.Count -eq 0) { return $states }

    $text = Get-AdbText -AdbArguments @('shell', 'dumpsys', 'package')
    $blocks = [regex]::Matches($text, '(?m)^\s*Package \[(?<name>[^\]]+)\]\s*(?:\([0-9a-fA-F]+\))?:(?<body>[\s\S]*?)(?=^\s*Package \[|\z)')

    # 全量 dumpsys 输出过大时会被截断（Broken pipe），未解析到的包逐个补查
    $parsed = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($block in $blocks) { [void]$parsed.Add($block.Groups['name'].Value) }
    foreach ($name in $wanted) {
        if ($parsed.Contains($name)) { continue }
        $single = Get-AdbText -AdbArguments @('shell', 'dumpsys', 'package', $name)
        $stateLine = [regex]::Match($single, '(?m)^\s*User 0:(?<line>[^\r\n]*)')
        if (-not $stateLine.Success) { continue }
        $enabled = -1
        $enabledMatch = [regex]::Match($stateLine.Groups['line'].Value, 'enabled=(\d+)')
        if ($enabledMatch.Success) { $enabled = [int]$enabledMatch.Groups[1].Value }
        $suspended = $single -match 'suspended=true'
        $states[$name] = [PSCustomObject]@{
            Package   = $name
            Enabled   = $enabled
            Suspended = $suspended
        }
    }
    foreach ($block in $blocks) {
        $name = $block.Groups['name'].Value
        if (-not $wanted.Contains($name)) { continue }

        $body = $block.Groups['body'].Value
        $enabled = -1
        $suspended = $false

        $lines = @([regex]::Matches($body, '(?m)^\s*User 0:(?<line>[^\r\n]*)') | ForEach-Object { $_.Groups['line'].Value })
        if ($lines.Count -gt 0) {
            # ColorOS 会输出多行 "User 0:"，只有带真实 ceDataInode 的那行反映实际状态
            $primary = @($lines | Where-Object { $_ -match 'ceDataInode=(?!0(\s|$))\d+' }) | Select-Object -First 1
            if (-not $primary) { $primary = $lines[0] }
            $enabledMatch = [regex]::Match($primary, 'enabled=(\d+)')
            if ($enabledMatch.Success) { $enabled = [int]$enabledMatch.Groups[1].Value }
            # 任一行标记为挂起都视为挂起，避免漏判
            $suspended = @($lines | Where-Object { $_ -match 'suspended=true' }).Count -gt 0
        }

        $states[$name] = [PSCustomObject]@{
            Package   = $name
            Enabled   = $enabled
            Suspended = $suspended
        }
    }
    return $states
}

function Get-StateDescription {
    param([PSCustomObject]$State)

    if ($null -eq $State) { return 'unknown' }
    if ($State.Suspended) { return 'suspended' }
    switch ($State.Enabled) {
        0 { return 'default' }
        1 { return 'enabled' }
        2 { return 'disabled' }
        3 { return 'disabled-user' }
        4 { return 'disabled-until-used' }
        default { return 'unknown' }
    }
}

function Get-AppOpMode {
    param(
        [string]$PackageName,
        [string]$Operation
    )

    $result = Invoke-AdbCapture -AdbArguments @('shell', 'cmd', 'appops', 'get', $PackageName, $Operation)
    $match = [regex]::Match($result.Text, "$([regex]::Escape($Operation)):\s*(\w+)")
    if ($match.Success) {
        return $match.Groups[1].Value
    }
    # 该操作从未显式设置过时，appops 只输出 "No operations. / Default mode: allow"
    if ($result.Text -match 'Default mode:\s*(\w+)') {
        return 'default'
    }
    return 'default'
}

function Set-AppOpMode {
    param(
        [string]$PackageName,
        [string]$Operation,
        [string]$ModeValue
    )

    if ([string]::IsNullOrWhiteSpace($ModeValue) -or $ModeValue -eq 'unknown') {
        $ModeValue = 'default'
    }

    $result = Invoke-AdbCapture -AdbArguments @('shell', 'cmd', 'appops', 'set', $PackageName, $Operation, $ModeValue)
    if ($result.ExitCode -ne 0) {
        throw "appops set failed for ${PackageName}/${Operation}: $($result.Text)"
    }

    $actual = Get-AppOpMode -PackageName $PackageName -Operation $Operation
    if ($actual -ne $ModeValue) {
        throw "AppOps verification failed for $PackageName/${Operation}: expected '$ModeValue', got '$actual'."
    }
}

function Read-State {
    if (-not (Test-Path -LiteralPath $script:StateFile -PathType Leaf)) {
        return [PSCustomObject]@{
            Format     = 1
            Device     = $null
            Batches    = @()
            Background = @()
        }
    }

    $state = Get-Content -Raw -LiteralPath $script:StateFile -Encoding UTF8 | ConvertFrom-Json
    $names = @($state.PSObject.Properties.Name)
    if ($names -notcontains 'Batches') {
        $state | Add-Member -NotePropertyName Batches -NotePropertyValue @()
    }
    if ($names -notcontains 'Background') {
        $state | Add-Member -NotePropertyName Background -NotePropertyValue @()
    }
    if ($null -eq $state.Batches) { $state.Batches = @() }
    if ($null -eq $state.Background) { $state.Background = @() }
    return $state
}

function Save-State {
    param([object]$State)

    $directory = Split-Path -Parent $script:StateFile
    if ($directory -and -not (Test-Path -LiteralPath $directory)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }
    $State | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $script:StateFile -Encoding UTF8
}

function Assert-StateDevice {
    param(
        [object]$State,
        [object]$Device
    )

    if ($null -eq $State.Device) { return }
    if ($State.Device.Serial -ne $Device.Serial) {
        throw "The state file belongs to device '$($State.Device.Serial)', not '$($Device.Serial)'. Use -StatePath for a separate state file."
    }
}

function New-DirectoryIfMissing {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -ItemType Directory -Path $Path -Force | Out-Null
    }
}

function Invoke-DisablePackage {
    param([string]$PackageName)

    $attempt = Invoke-AdbCapture -AdbArguments @('shell', 'pm', 'disable-user', '--user', '0', $PackageName)
    if ($attempt.ExitCode -eq 0) {
        return [PSCustomObject]@{ Method = 'disable-user'; Output = $attempt.Text }
    }

    $suspend = Invoke-AdbCapture -AdbArguments @('shell', 'pm', 'suspend', '--user', '0', $PackageName)
    if ($suspend.ExitCode -eq 0) {
        return [PSCustomObject]@{ Method = 'suspend'; Output = $suspend.Text }
    }

    return [PSCustomObject]@{
        Method = 'failed'
        Output = "disable-user: $($attempt.Text) | suspend: $($suspend.Text)"
    }
}

function Restore-PackageRecordedState {
    param(
        [PSCustomObject]$Record,
        [PSCustomObject]$Current,
        [object]$InstalledSet
    )

    $result = [PSCustomObject]@{
        Package = $Record.Package
        Action  = 'unchanged'
        Error   = $null
    }

    if (-not $InstalledSet.Contains($Record.Package)) {
        $install = Invoke-AdbCapture -AdbArguments @('shell', 'cmd', 'package', 'install-existing', $Record.Package)
        if ($install.ExitCode -ne 0) {
            $result.Action = 'failed'
            $result.Error = $install.Text
            return $result
        }
        [void]$InstalledSet.Add($Record.Package)
        $result.Action = 'reinstalled'
    }

    $current = $Current
    if ($null -eq $current) {
        $current = [PSCustomObject]@{
            Package   = $Record.Package
            Enabled   = -1
            Suspended = $false
        }
    }

    if ($current.Suspended -and -not [bool]$Record.Suspended) {
        $unsuspend = Invoke-AdbCapture -AdbArguments @('shell', 'pm', 'unsuspend', '--user', '0', $Record.Package)
        if ($unsuspend.ExitCode -ne 0) {
            $result.Action = 'failed'
            $result.Error = $unsuspend.Text
            return $result
        }
        $result.Action = 'unsuspended'
        $current = [PSCustomObject]@{
            Package   = $Record.Package
            Enabled   = $current.Enabled
            Suspended = $false
        }
    }

    if ([int]$Record.Enabled -ge 0 -and $current.Enabled -ne [int]$Record.Enabled) {
        switch ([int]$Record.Enabled) {
            0 { $arguments = @('shell', 'pm', 'default-state', '--user', '0', $Record.Package) }
            1 { $arguments = @('shell', 'pm', 'enable', '--user', '0', $Record.Package) }
            2 { $arguments = @('shell', 'pm', 'disable', '--user', '0', $Record.Package) }
            3 { $arguments = @('shell', 'pm', 'disable-user', '--user', '0', $Record.Package) }
            4 { $arguments = @('shell', 'pm', 'disable-until-used', '--user', '0', $Record.Package) }
            default {
                $result.Action = 'failed'
                $result.Error = "Unsupported recorded enabled state '$($Record.Enabled)'."
                return $result
            }
        }

        $change = Invoke-AdbCapture -AdbArguments $arguments
        if ($change.ExitCode -ne 0) {
            $result.Action = 'failed'
            $result.Error = $change.Text
            return $result
        }
        $result.Action = 'enabled-state-restored'
        $current = [PSCustomObject]@{
            Package   = $Record.Package
            Enabled   = [int]$Record.Enabled
            Suspended = $current.Suspended
        }
    }

    if ([bool]$Record.Suspended -and -not $current.Suspended) {
        $suspend = Invoke-AdbCapture -AdbArguments @('shell', 'pm', 'suspend', '--user', '0', $Record.Package)
        if ($suspend.ExitCode -ne 0) {
            $result.Action = 'failed'
            $result.Error = $suspend.Text
            return $result
        }
        $result.Action = 'resuspended'
    }

    return $result
}

function Resolve-TargetPackage {
    param(
        [string]$Value,
        [string]$Purpose
    )

    if ([string]::IsNullOrWhiteSpace($Value)) {
        throw "-Package is required for $Purpose."
    }

    $trimmed = $Value.Trim()
    if ($trimmed -notmatch '^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$') {
        throw "Package name '$trimmed' is not a valid package identifier."
    }

    $installed = Get-InstalledSet
    if (-not $installed.Contains($trimmed)) {
        throw "Package '$trimmed' is not installed for user 0."
    }

    $regexes = Get-ProtectedRegexes
    $dynamic = Get-DynamicProtectedPackages
    if (Test-IsProtected -PackageName $trimmed -Regexes $regexes -Dynamic $dynamic) {
        throw "Package '$trimmed' is on the protected list. Refusing to modify it."
    }
    return $trimmed
}

function Read-Choice {
    param([string]$Prompt)

    if ([Console]::IsInputRedirected) {
        Write-Host $Prompt
        $line = [Console]::In.ReadLine()
        if ($null -ne $line) { return ([string]$line).Trim() }
        return ''
    }
    try {
        return ([string](Read-Host $Prompt)).Trim()
    } catch {
        return ''
    }
}

function Write-Table {
    param([object[]]$Rows)

    if ($Rows.Count -eq 0) {
        Write-Host '  (none)'
        return
    }
    $Rows | Format-Table -AutoSize | Out-String -Width 200 | Write-Host
}

function Run-Validate {
    $catalog = Get-Catalog
    $regexes = Get-ProtectedRegexes

    $issues = @()
    $seen = @{}
    $safeCount = 0
    $optionalCount = 0
    $blockedCount = 0
    foreach ($entry in $catalog) {
        if ($entry.Package -notmatch '^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$') {
            $issues += "Invalid package name: '$($entry.Package)'"
        }
        if ($entry.Risk -ne 'safe' -and $entry.Risk -ne 'caution') {
            $issues += "Unknown risk '$($entry.Risk)' for $($entry.Package)"
        }
        if ($entry.Profile -eq 'safe') {
            $safeCount++
        } elseif ($entry.Profile -eq 'optional') {
            $optionalCount++
        } elseif ($entry.Profile -eq 'blocked') {
            $blockedCount++
        } else {
            $issues += "Unknown profile '$($entry.Profile)' for $($entry.Package)"
        }
        if ($seen.ContainsKey($entry.Package)) {
            $issues += "Duplicate entry: $($entry.Package)"
        } else {
            $seen[$entry.Package] = $true
        }
        foreach ($regex in $regexes) {
            if ($entry.Package -match $regex) {
                $issues += "Entry is also on the protected list: $($entry.Package)"
                break
            }
        }
    }

    Write-Host 'GT7-Debloat catalog validation'
    Write-Host ''
    Write-Host "Catalog:    $($script:CatalogFile)"
    Write-Host "Protected:  $($script:ProtectedFile)"
    Write-Host "Entries:    $($catalog.Count)  (safe $safeCount / optional $optionalCount / blocked $blockedCount)"
    Write-Host "Protection patterns: $($regexes.Count)"
    Write-Host ''

    if ($issues.Count -eq 0) {
        Write-Host 'No problems found.'
        return
    }
    Write-Host "Problems: $($issues.Count)"
    foreach ($issue in $issues) { Write-Host "  $issue" }
    throw 'Catalog validation failed.'
}

function Run-Status {
    $device = Assert-TargetDevice
    $catalog = Get-Catalog
    $installed = Get-InstalledSet
    $regexes = Get-ProtectedRegexes
    $dynamic = Get-DynamicProtectedPackages

    $present = @($catalog | Where-Object { $installed.Contains($_.Package) })
    if ($present.Count -eq 0) {
        Write-Host 'No catalog package is installed on this device.'
        return
    }

    $states = Get-PackageStates -PackageNames @($present.Package)
    $rows = @()
    foreach ($entry in $present) {
        $state = $states[$entry.Package]
        $protection = ''
        if (Test-IsProtected -PackageName $entry.Package -Regexes $regexes -Dynamic $dynamic) {
            $protection = 'protected'
        }
        $rows += [PSCustomObject]@{
            Profile    = $entry.Profile
            Risk       = $entry.Risk
            Package    = $entry.Package
            Name       = $entry.Name
            State      = (Get-StateDescription -State $state)
            Protection = $protection
        }
    }

    Write-Host "Device: $($device.Model) / $($device.Serial)"
    Write-Host "Catalog entries installed on this device: $($present.Count)"
    Write-Host ''
    Write-Table -Rows $rows

    $disabled = @($rows | Where-Object { $_.State -like 'disabled*' -or $_.State -eq 'suspended' })
    $active = @($rows | Where-Object { $_.State -eq 'enabled' -or $_.State -eq 'default' })
    Write-Host "Active: $($active.Count)   Already disabled or suspended: $($disabled.Count)"
    Write-Host 'Status is read-only. Nothing was changed.'
}

function Run-Pick {
    $device = Assert-TargetDevice
    $catalog = Get-Catalog
    $installed = Get-InstalledSet
    $candidates = @($catalog | Where-Object {
        ($Profile -eq 'All' -or $_.Profile -ieq $Profile) -and $installed.Contains($_.Package)
    })
    if ($candidates.Count -eq 0) {
        throw "No catalog entries available for profile '$Profile'."
    }

    $states = Get-PackageStates -PackageNames @($candidates | ForEach-Object { $_.Package })
    $chosen = @()
    $index = 0
    $stop = $false

    Write-Host "逐个确认模式：档位 $Profile，共 $($candidates.Count) 个候选"
    Write-Host 'y=停用   n=跳过   a=停用剩余全部   q=结束并应用'
    foreach ($entry in $candidates) {
        if ($stop) { break }
        $index++
        $state = $states[$entry.Package]
        Write-Host ''
        Write-Host ("[{0}/{1}] {2}" -f $index, $candidates.Count, $entry.Package)
        Write-Host ("         {0} | 风险={1} | 分类={2}" -f $entry.Name, $entry.Risk, $entry.Category)
        Write-Host ("         {0}" -f $entry.Note)
        Write-Host ("         当前状态：{0}" -f (Get-StateDescription -State $state))

        if ($state -and ($state.Suspended -or $state.Enabled -ge 2)) {
            Write-Host '         已是停用/挂起状态，自动跳过。'
            continue
        }

        $answer = (Read-Choice '    是否停用 (y/n/a/q)').ToLowerInvariant()
        switch ($answer) {
            'y' { $chosen += $entry }
            'a' { $chosen += $entry; $stop = $true }
            'q' { $stop = $true }
            default { }
        }
    }

    if ($chosen.Count -eq 0) {
        Write-Host ''
        Write-Host '未选择任何应用，没有做任何修改。'
        return
    }

    Write-Host ''
    Write-Host "已选中 $($chosen.Count) 个应用："
    Write-Table -Rows ($chosen | ForEach-Object { [PSCustomObject]@{ Package = $_.Package; Name = $_.Name; Risk = $_.Risk } })
    $confirm = Read-Choice '确认停用以上应用？输入 Y 继续'
    if ($confirm -notmatch '^(y|Y)') {
        Write-Host '已取消，没有做任何修改。'
        return
    }

    Run-Apply -SelectedEntries $chosen
}

function Run-Apply {
    param([object[]]$SelectedEntries)

    $device = Assert-TargetDevice
    $catalog = Get-Catalog
    if ($SelectedEntries -and $SelectedEntries.Count -gt 0) {
        $targets = @($SelectedEntries)
    } elseif (-not [string]::IsNullOrWhiteSpace($Package)) {
        $wantedPackage = $Package.Trim()
        $targets = @($catalog | Where-Object { $_.Package -ieq $wantedPackage })
        if ($targets.Count -eq 0) {
            throw "Package '$wantedPackage' is not in the catalog."
        }
    } else {
        $targets = @($catalog | Where-Object { $Profile -eq 'All' -or $_.Profile -ieq $Profile })
        if ($targets.Count -eq 0) {
            throw "No catalog entries for profile '$Profile'."
        }
    }

    $installed = Get-InstalledSet
    $regexes = Get-ProtectedRegexes
    $dynamic = Get-DynamicProtectedPackages

    $plan = @()
    $protectedSkipped = @()
    foreach ($entry in $targets) {
        if (-not $installed.Contains($entry.Package)) { continue }
        if (Test-IsProtected -PackageName $entry.Package -Regexes $regexes -Dynamic $dynamic) {
            $protectedSkipped += $entry.Package
            continue
        }
        $plan += $entry
    }

    if ($plan.Count -eq 0) {
        Write-Host "No installed package matched profile '$Profile' outside the protected list."
        return
    }

    $before = Get-PackageStates -PackageNames @($plan.Package)
    $pending = @()
    foreach ($entry in $plan) {
        $state = $before[$entry.Package]
        if ($null -eq $state) { continue }
        if ($state.Enabled -eq 3 -or $state.Suspended) { continue }
        $pending += $entry
    }

    if ($pending.Count -eq 0) {
        Write-Host "Every matched package in profile '$Profile' is already disabled or suspended."
        return
    }

    $batchId = Get-Date -Format 'yyyyMMdd-HHmmss'
    $trialUntil = $null
    if ($TrialDays -gt 0) {
        $trialUntil = (Get-Date).AddDays($TrialDays).ToString('o')
    }

    New-DirectoryIfMissing -Path $script:BackupDirectory
    $serialToken = ([string]$device.Serial) -replace '[^A-Za-z0-9._-]', '_'
    if ([string]::IsNullOrWhiteSpace($serialToken)) { $serialToken = 'unknown-device' }
    $snapshotPath = Join-Path $script:BackupDirectory ('debloat-{0}-{1}.json' -f $serialToken, $batchId)
    $snapshot = [PSCustomObject]@{
        Format   = 1
        BatchId  = $batchId
        Created  = (Get-Date).ToString('o')
        Profile  = $Profile
        Device   = $device
        Packages = @()
    }
    foreach ($entry in $pending) {
        $state = $before[$entry.Package]
        $snapshot.Packages += [PSCustomObject]@{
            Package   = $entry.Package
            Name      = $entry.Name
            Profile   = $entry.Profile
            Risk      = $entry.Risk
            Enabled   = $state.Enabled
            Suspended = $state.Suspended
        }
    }
    $snapshot | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $snapshotPath -Encoding UTF8

    Write-Host "Device: $($device.Model) / $($device.Serial)"
    Write-Host "Profile: $Profile   Trial: $(if ($TrialDays -gt 0) { "$TrialDays day(s)" } else { 'off' })"
    Write-Host "Packages to process: $($pending.Count)"
    Write-Host "Snapshot: $snapshotPath"
    if ($protectedSkipped.Count -gt 0) {
        Write-Host "Skipped by protected list: $($protectedSkipped -join ', ')"
    }
    Write-Host ''

    $records = @()
    $failed = @()
    foreach ($entry in $pending) {
        $attempt = Invoke-DisablePackage -PackageName $entry.Package
        $beforeState = $before[$entry.Package]
        if ($attempt.Method -eq 'failed') {
            $failed += [PSCustomObject]@{ Package = $entry.Package; Reason = $attempt.Output }
            Write-Host ("[FAILED] {0}" -f $entry.Package)
            continue
        }

        $records += [PSCustomObject]@{
            Package    = $entry.Package
            Name       = $entry.Name
            Method     = $attempt.Method
            Enabled    = $beforeState.Enabled
            Suspended  = $beforeState.Suspended
            TrialUntil = $trialUntil
        }
        Write-Host ("[OK] {0} ({1})" -f $entry.Package, $attempt.Method)
    }

    $after = Get-PackageStates -PackageNames @($records | ForEach-Object { $_.Package })
    $verified = @()
    $unverified = @()
    foreach ($record in $records) {
        $state = $after[$record.Package]
        if ($null -eq $state) {
            # 读回失败也必须保留记录，否则 Undo 无法回滚这个包
            $unverified += $record
            continue
        }
        if ($state.Enabled -eq 3 -or $state.Suspended) {
            $verified += $record
        } else {
            $failed += [PSCustomObject]@{ Package = $record.Package; Reason = 'State read back as still enabled.' }
            $unverified += $record
        }
    }

    $state = Read-State
    Assert-StateDevice -State $state -Device $device
    $batch = [PSCustomObject]@{
        Id         = $batchId
        Created    = (Get-Date).ToString('o')
        Profile    = $Profile
        TrialUntil = $trialUntil
        Snapshot   = $snapshotPath
        Entries    = $records
    }
    $state.Device = $device
    $state.Batches = @($state.Batches) + $batch
    Save-State -State $state

    Write-Host ''
    Write-Host "Applied and verified: $($verified.Count)"
    if ($unverified.Count -gt 0) {
        Write-Host "Recorded but not verified: $($unverified.Count)"
        Write-Table -Rows ($unverified | Select-Object -ExpandProperty Package | ForEach-Object { [PSCustomObject]@{ Package = $_ } })
    }
    if ($failed.Count -gt 0) {
        Write-Host "Failed: $($failed.Count)"
        Write-Table -Rows $failed
    }
    Write-Host "State file: $($script:StateFile)"
    Write-Host 'Run -Mode Undo to revert this batch, or -Mode Restore to revert every batch.'
}

function Run-Undo {
    $device = Assert-TargetDevice
    $state = Read-State
    Assert-StateDevice -State $state -Device $device

    $batches = @($state.Batches)
    if ($batches.Count -eq 0) {
        Write-Host 'No recorded batch. Nothing to undo.'
        return
    }

    $batch = $batches[$batches.Count - 1]
    $entries = @($batch.Entries)
    Write-Host "Undoing batch $($batch.Id) ($($batch.Profile)), $($entries.Count) package(s)."

    $installed = Get-InstalledSet
    $current = Get-PackageStates -PackageNames @($entries | ForEach-Object { $_.Package })

    $results = @()
    foreach ($record in $entries) {
        $result = Restore-PackageRecordedState -Record $record -Current $current[$record.Package] -InstalledSet $installed
        $results += $result
        if ($result.Error) {
            Write-Host ("[FAILED] {0}: {1}" -f $result.Package, $result.Error)
        } else {
            Write-Host ("[OK] {0} ({1})" -f $result.Package, $result.Action)
        }
    }

    $state.Batches = @($batches | Select-Object -First ($batches.Count - 1))
    Save-State -State $state

    $failures = @($results | Where-Object { $_.Error })
    Write-Host ''
    Write-Host "Restored: $($results.Count - $failures.Count)   Failed: $($failures.Count)"

    # 部分厂商包会被系统立即重新禁用，恢复后必须回读确认真实状态
    $post = Get-PackageStates -PackageNames @($results | ForEach-Object { $_.Package })
    $still = @($post.Values | Where-Object { $_.Suspended -or $_.Enabled -eq 2 -or $_.Enabled -eq 3 -or $_.Enabled -eq 4 })
    if ($still.Count -gt 0) {
        Write-Host "Still restricted after undo: $($still.Count)"
        Write-Table -Rows ($still | ForEach-Object { [PSCustomObject]@{ Package = $_.Package; State = (Get-StateDescription -State $_) } })
    }
}

function Run-Restore {
    $device = Assert-TargetDevice
    $state = Read-State
    Assert-StateDevice -State $state -Device $device

    $batches = @($state.Batches)
    if ($batches.Count -eq 0) {
        Write-Host 'No recorded batch. Nothing to restore.'
        return
    }

    $records = @()
    foreach ($batch in $batches) {
        foreach ($record in @($batch.Entries)) {
            $records += $record
        }
    }

    Write-Host "Restoring $($records.Count) package record(s) from $($batches.Count) batch(es)."

    $installed = Get-InstalledSet
    $current = Get-PackageStates -PackageNames @($records | ForEach-Object { $_.Package })

    $results = @()
    foreach ($record in $records) {
        $result = Restore-PackageRecordedState -Record $record -Current $current[$record.Package] -InstalledSet $installed
        $results += $result
        if ($result.Error) {
            Write-Host ("[FAILED] {0}: {1}" -f $result.Package, $result.Error)
        } else {
            Write-Host ("[OK] {0} ({1})" -f $result.Package, $result.Action)
        }
    }

    $state.Batches = @()
    Save-State -State $state

    $failures = @($results | Where-Object { $_.Error })
    Write-Host ''
    Write-Host "Restored: $($results.Count - $failures.Count)   Failed: $($failures.Count)"
}

function Run-Freeze {
    $packageName = Resolve-TargetPackage -Value $Package -Purpose 'Freeze'
    $result = Invoke-AdbCapture -AdbArguments @('shell', 'pm', 'suspend', '--user', '0', $packageName)
    if ($result.ExitCode -ne 0) {
        throw "Suspend failed for '$packageName': $($result.Text)"
    }

    $state = (Get-PackageStates -PackageNames @($packageName))[$packageName]
    if ($null -eq $state -or -not $state.Suspended) {
        throw "Suspend verification failed for '$packageName'. It may have been refused by the system."
    }
    Write-Host "Suspended: $packageName"
}

function Run-Unfreeze {
    if ([string]::IsNullOrWhiteSpace($Package)) {
        throw '-Package is required for Unfreeze.'
    }
    $packageName = $Package.Trim()

    $result = Invoke-AdbCapture -AdbArguments @('shell', 'pm', 'unsuspend', '--user', '0', $packageName)
    if ($result.ExitCode -ne 0) {
        throw "Unsuspend failed for '$packageName': $($result.Text)"
    }

    $state = (Get-PackageStates -PackageNames @($packageName))[$packageName]
    if ($null -ne $state -and $state.Suspended) {
        throw "Unsuspend verification failed for '$packageName'."
    }
    Write-Host "Unsuspended: $packageName"
}

function Run-BgRestrict {
    $packageName = Resolve-TargetPackage -Value $Package -Purpose 'BgRestrict'
    $original = Get-AppOpMode -PackageName $packageName -Operation 'RUN_ANY_IN_BACKGROUND'

    if ($original -eq 'ignore') {
        Write-Host "Background execution is already restricted for '$packageName'."
        return
    }

    Set-AppOpMode -PackageName $packageName -Operation 'RUN_ANY_IN_BACKGROUND' -ModeValue 'ignore'

    $state = Read-State
    $device = Assert-TargetDevice
    Assert-StateDevice -State $state -Device $device
    $existing = @($state.Background | Where-Object { $_.Package -ieq $packageName })
    if ($existing.Count -eq 0) {
        $state.Background = @($state.Background) + [PSCustomObject]@{
            Package  = $packageName
            Original = $original
            Applied  = (Get-Date).ToString('o')
        }
    }
    $state.Device = $device
    Save-State -State $state

    Write-Host "Background execution restricted: $packageName (was '$original')"
    Write-Host 'Notifications from this app may be delayed. Run BgRelease to restore the original value.'
}

function Run-BgRelease {
    if ([string]::IsNullOrWhiteSpace($Package)) {
        throw '-Package is required for BgRelease.'
    }
    $packageName = $Package.Trim()
    Assert-TargetDevice | Out-Null

    $state = Read-State
    $recorded = @($state.Background | Where-Object { $_.Package -ieq $packageName })
    $target = 'default'
    if ($recorded.Count -gt 0) {
        $target = [string]$recorded[0].Original
    }
    if ([string]::IsNullOrWhiteSpace($target) -or $target -eq 'unknown') {
        $target = 'default'
    }

    Set-AppOpMode -PackageName $packageName -Operation 'RUN_ANY_IN_BACKGROUND' -ModeValue $target

    if ($recorded.Count -gt 0) {
        $state.Background = @($state.Background | Where-Object { $_.Package -ine $packageName })
        Save-State -State $state
    }
    Write-Host "Background execution restored to '$target' for $packageName"
}

function Run-AppLog {
    if ([string]::IsNullOrWhiteSpace($Package)) {
        throw '-Package is required for AppLog.'
    }
    $packageName = $Package.Trim()

    $device = Assert-TargetDevice
    $installed = Get-InstalledSet
    if (-not $installed.Contains($packageName)) {
        throw "Package '$packageName' is not installed for user 0."
    }

    $states = Get-PackageStates -PackageNames @($packageName)
    $packageState = $states[$packageName]

    $events = Invoke-AdbCapture -AdbArguments @('shell', 'logcat', '-b', 'events', '-b', 'crash', '-d', '-t', '1500')
    $background = Get-AppOpMode -PackageName $packageName -Operation 'RUN_ANY_IN_BACKGROUND'
    $bucket = Invoke-AdbCapture -AdbArguments @('shell', 'am', 'get-standby-bucket', $packageName)
    $processes = Invoke-AdbCapture -AdbArguments @('shell', 'dumpsys', 'activity', 'processes', $packageName)

    $matched = @($events.Output | Where-Object { $_ -match [regex]::Escape($packageName) })

    $report = [PSCustomObject]@{
        Format     = 1
        Created    = (Get-Date).ToString('o')
        Device     = $device
        Package    = $packageName
        State      = (Get-StateDescription -State $packageState)
        Enabled    = $packageState.Enabled
        Suspended  = $packageState.Suspended
        Background = $background
        Bucket     = $bucket.Text
        MatchCount = $matched.Count
        Events     = @($matched | Select-Object -Last 200)
        CrashBufferAvailable = ($events.ExitCode -eq 0)
    }

    New-DirectoryIfMissing -Path $script:ReportDirectory
    $reportPath = Join-Path $script:ReportDirectory ('debloat-applog-{0}.json' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $reportPath -Encoding UTF8

    Write-Host "Package:  $packageName"
    Write-Host "State:    $(Get-StateDescription -State $packageState)"
    Write-Host "Bucket:   $($bucket.Text)"
    Write-Host "BgOp:     $background"
    Write-Host "Events:   $($matched.Count) matching line(s) in the current event and crash buffers"
    Write-Host ''
    if ($matched.Count -gt 0) {
        Write-Host 'Recent matching events (oldest first, last 40):'
        foreach ($line in @($matched | Select-Object -Last 40)) {
            Write-Host "  $line"
        }
    }
    Write-Host ''
    Write-Host "Report: $reportPath"
    if ($processes.Text -match '\bProcessRecord\b') {
        Write-Host 'The package has a recorded process entry in the current activity snapshot.'
    }
}

function Run-Health {
    $device = Assert-TargetDevice
    $state = Read-State
    Assert-StateDevice -State $state -Device $device

    $issues = @()
    $notes = @()
    $records = @()
    foreach ($batch in @($state.Batches)) {
        foreach ($record in @($batch.Entries)) {
            $records += $record
        }
    }

    if ($records.Count -eq 0) {
        Write-Host 'No recorded batch. Debloat health has nothing to verify.'
    }

    $installed = Get-InstalledSet
    $current = Get-PackageStates -PackageNames @($records | ForEach-Object { $_.Package })

    $reverted = @()
    $missing = @()
    $expired = @()
    foreach ($record in $records) {
        if (-not $installed.Contains($record.Package)) {
            $missing += $record.Package
            continue
        }

        $now = $current[$record.Package]
        if ($null -eq $now) { continue }
        if ($now.Enabled -ne 3 -and -not $now.Suspended) {
            $reverted += $record.Package
        }
        if ($record.PSObject.Properties.Name -contains 'TrialUntil' -and $record.TrialUntil) {
            $until = [datetime]::MinValue
            if ([datetime]::TryParse([string]$record.TrialUntil, [ref]$until)) {
                if ($until -lt (Get-Date)) {
                    $expired += ('{0} (trial ended {1:yyyy-MM-dd HH:mm})' -f $record.Package, $until)
                }
            }
        }
    }

    Write-Host "Device:   $($device.Model) / $($device.Serial)"
    Write-Host "State:    $($script:StateFile)"
    Write-Host "Batches:  $(@($state.Batches).Count)   Records: $($records.Count)"
    Write-Host "Protected patterns loaded: $((Get-ProtectedRegexes).Count)"
    Write-Host ''

    if ($reverted.Count -gt 0) {
        $issues += "Re-enabled since the last apply (likely after an OTA or a system reset): $($reverted -join ', ')"
    }
    if ($missing.Count -gt 0) {
        $notes += "Not installed any more: $($missing -join ', ')"
    }
    if ($expired.Count -gt 0) {
        $notes += "Trial ended, decide whether to keep: $($expired -join '; ')"
    }
    if (@($state.Background).Count -gt 0) {
        $notes += "Background restrictions recorded: $(@($state.Background).Count)"
    }

    if ($issues.Count -eq 0) {
        Write-Host 'No state drift detected.'
    } else {
        foreach ($issue in $issues) { Write-Host "[ACTION] $issue" }
        Write-Host 'Run -Mode Apply again to re-apply, or -Mode Restore to revert everything.'
    }
    foreach ($note in $notes) { Write-Host "[INFO] $note" }

    if (@($state.Batches).Count -gt 0) {
        Write-Host ''
        Write-Host 'Recorded batches:'
        foreach ($batch in @($state.Batches)) {
            Write-Host ("  {0}  profile={1}  packages={2}  snapshot={3}" -f $batch.Id, $batch.Profile, @($batch.Entries).Count, $batch.Snapshot)
        }
    }
}

function Read-MenuPackage {
    param([string]$Prompt)

    $value = Read-Host $Prompt
    if ([string]::IsNullOrWhiteSpace($value)) { return $null }
    return $value.Trim().Trim('"').Trim("'")
}

function Confirm-MenuAction {
    param([string]$Message)

    Write-Host ''
    Write-Host $Message
    $answer = Read-Host '输入 Y 回车继续，其他任意内容返回'
    return ($answer -eq 'Y' -or $answer -eq 'y')
}

function Invoke-DebloatMenu {
    while ($true) {
        Clear-Host
        Write-Host '============================================================'
        Write-Host '                  GT7-Debloat 应用管理'
        Write-Host '============================================================'
        Write-Host ''
        Write-Host '  只读'
        Write-Host '    [1]  查看组件状态（目录对照实际安装）'
        Write-Host '    [2]  健康检查与状态漂移'
        Write-Host '    [3]  查看应用事件日志'
        Write-Host ''
        Write-Host '  应用与撤销'
        Write-Host '    [4]  应用 SAFE 安全档'
        Write-Host '    [5]  应用 OPTIONAL 可选档'
        Write-Host '    [6]  逐个确认是否停用'
        Write-Host '    [7]  撤销上一批'
        Write-Host '    [8]  恢复全部已记录改动'
        Write-Host ''
        Write-Host '  单应用工具'
        Write-Host '    [9]  冻结应用'
        Write-Host '    [10] 解冻应用'
        Write-Host '    [11] 限制后台执行'
        Write-Host '    [12] 恢复后台执行'
        Write-Host ''
        Write-Host '  离线'
        Write-Host '    [13] 校验目录与保护清单（不需要手机）'
        Write-Host ''
        Write-Host '    [0]  退出'
        Write-Host ''

        $choice = Read-Host '请输入编号后回车'
        if ([string]::IsNullOrWhiteSpace($choice)) { continue }

        $trimmed = $choice.Trim()
        if ($trimmed -eq '0') { return }

        try {
            switch ($trimmed) {
                '1' { Run-Status }
                '2' { Run-Health }
                '3' {
                    $packageName = Read-MenuPackage '输入要查看的包名，例如 com.aiunit.aon：'
                    if (-not $packageName) { Write-Host '已取消。'; break }
                    $script:Package = $packageName
                    Run-AppLog
                }
                '4' {
                    if (-not (Confirm-MenuAction 'SAFE 档会停用统计、诊断、日志、推广和快应用类组件，改动前会先写快照。')) { Write-Host '已取消。'; break }
                    $script:Profile = 'Safe'
                    Run-Apply
                }
                '5' {
                    if (-not (Confirm-MenuAction 'OPTIONAL 档会移除你可能仍在使用的功能入口，例如负一屏、媒体应用、车机互联和工具。建议先用 [1] 查看清单。')) { Write-Host '已取消。'; break }
                    $script:Profile = 'Optional'
                    Run-Apply
                }
                '6' {
                    $script:Profile = 'All'
                    Run-Pick
                }
                '7' { Run-Undo }
                '8' {
                    if (-not (Confirm-MenuAction '这会恢复 debloat-state.json 中记录的全部改动。')) { Write-Host '已取消。'; break }
                    Run-Restore
                }
                '9' {
                    $packageName = Read-MenuPackage '输入要冻结的包名，例如 com.heytap.music：'
                    if (-not $packageName) { Write-Host '已取消。'; break }
                    $script:Package = $packageName
                    Run-Freeze
                }
                '10' {
                    $packageName = Read-MenuPackage '输入要解冻的包名：'
                    if (-not $packageName) { Write-Host '已取消。'; break }
                    $script:Package = $packageName
                    Run-Unfreeze
                }
                '11' {
                    $packageName = Read-MenuPackage '输入要限制后台的包名（该应用的通知可能延迟）：'
                    if (-not $packageName) { Write-Host '已取消。'; break }
                    $script:Package = $packageName
                    Run-BgRestrict
                }
                '12' {
                    $packageName = Read-MenuPackage '输入要恢复后台的包名：'
                    if (-not $packageName) { Write-Host '已取消。'; break }
                    $script:Package = $packageName
                    Run-BgRelease
                }
                '13' { Run-Validate }
                default { Write-Host '无效编号，请重新输入。' }
            }
        } catch {
            Write-Host ''
            Write-Host "执行失败：$($_.Exception.Message)"
        }

        Write-Host ''
        Read-Host '按回车返回菜单' | Out-Null
    }
}

switch ($Mode) {
    'Menu'       { Invoke-DebloatMenu }
    'Validate'   { Run-Validate }
    'Status'     { Run-Status }
    'Apply'      { Run-Apply }
    'Undo'       { Run-Undo }
    'Restore'    { Run-Restore }
    'Freeze'     { Run-Freeze }
    'Unfreeze'   { Run-Unfreeze }
    'BgRestrict' { Run-BgRestrict }
    'Pick' { Run-Pick }
    'BgRelease'  { Run-BgRelease }
    'AppLog'     { Run-AppLog }
    'Health'     { Run-Health }
}
