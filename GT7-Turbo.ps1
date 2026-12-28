[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('Audit', 'PowerAudit', 'Backup', 'Optimize', 'CompileAll', 'StopCompile', 'TestRefresh', 'LockRefresh', 'Restore', 'FullOptimize', 'FullRestore')]
    [string]$Mode,

    [ValidateSet(120, 144)]
    [int]$RefreshRate = 144,

    [string]$BackupPath,

    [string]$AdbPath,

    [ValidateRange(0.0, 60.0)]
    [double]$CompilePauseTemperature = 40.5,

    [ValidateRange(0.1, 60.0)]
    [double]$CompileAbortTemperature = 42.0,

    [ValidateRange(1, 600)]
    [int]$CompileMaxPauseSeconds = 120
)

$ErrorActionPreference = 'Stop'
$script:Adb = $AdbPath
$script:ResolvedAdb = $null
$script:TargetRate = ([double]$RefreshRate).ToString('0.0', [System.Globalization.CultureInfo]::InvariantCulture)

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
        $localConfigPath = Join-Path $PSScriptRoot 'GT7-Turbo.local.json'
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
        $candidates += (Join-Path $PSScriptRoot 'platform-tools\adb.exe')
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
    $output = @(& $adb @AdbArguments 2>&1 | ForEach-Object { $_.ToString() })
    $exitCode = $LASTEXITCODE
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

function Get-Setting {
    param(
        [string]$Namespace,
        [string]$Key
    )
    return Get-AdbText -AdbArguments @('shell', 'settings', 'get', $Namespace, $Key)
}

function Get-StandbyBucketDescription {
    param([string]$Bucket)

    switch ($Bucket) {
        '5'  { return 'exempted / no standby throttling' }
        '10' { return 'active' }
        '20' { return 'working_set' }
        '30' { return 'frequent' }
        '40' { return 'rare' }
        '45' { return 'restricted' }
        '50' { return 'never' }
        default { return 'unknown bucket value' }
    }
}

function Set-Setting {
    param(
        [string]$Namespace,
        [string]$Key,
        [string]$Value
    )

    if ([string]::IsNullOrWhiteSpace($Value) -or $Value -eq 'null') {
        Invoke-Adb -AdbArguments @('shell', 'settings', 'delete', $Namespace, $Key) | Out-Null
        $expected = 'null'
    } else {
        Invoke-Adb -AdbArguments @('shell', 'settings', 'put', $Namespace, $Key, $Value) | Out-Null
        $expected = $Value
    }

    $actual = Get-Setting -Namespace $Namespace -Key $Key
    if ($actual -ne $expected) {
        throw "Verification failed for ${Namespace}/${Key}: expected '$expected', got '$actual'."
    }
}

function Assert-TargetDevice {
    $serial = Get-AdbText -AdbArguments @('get-serialno')
    $model = Get-DeviceProperty -Name 'ro.product.model'
    $device = Get-DeviceProperty -Name 'ro.product.device'
    $build = Get-DeviceProperty -Name 'ro.build.display.id'
    $android = Get-DeviceProperty -Name 'ro.build.version.release'
    $oplus = Get-DeviceProperty -Name 'ro.build.version.oplusrom'

    if ($model -ne 'RMX6688') {
        throw "This build is only for realme GT7 RMX6688. Connected model: '$model'."
    }
    if ($android -ne '17' -or $oplus -notmatch '^V17\.') {
        throw "This build requires Android 17 and ColorOS 17. Found Android '$android', OPlus '$oplus'."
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

function Get-DisplaySettings {
    $definitions = @(
        @{ Namespace = 'system'; Key = 'min_refresh_rate' },
        @{ Namespace = 'system'; Key = 'peak_refresh_rate' },
        @{ Namespace = 'system'; Key = 'oplus_customize_screen_refresh_rate' }
    )

    foreach ($definition in $definitions) {
        [PSCustomObject]@{
            Namespace = $definition.Namespace
            Key       = $definition.Key
            Value     = Get-Setting -Namespace $definition.Namespace -Key $definition.Key
        }
    }
}

function Restore-DisplaySettings {
    param([object[]]$Settings)

    foreach ($setting in $Settings) {
        Set-Setting -Namespace $setting.Namespace -Key $setting.Key -Value ([string]$setting.Value)
    }
}

function Get-DisplayState {
    $dump = Get-AdbText -AdbArguments @('shell', 'dumpsys', 'display')
    $activeMode = [regex]::Match($dump, 'mActiveModeId=(\d+)').Groups[1].Value
    $activeRender = [regex]::Match($dump, 'mActiveRenderFrameRate=([0-9.]+)').Groups[1].Value
    $sfMode = [regex]::Match($dump, 'mActiveSfDisplayMode=DisplayMode\{id=(\d+),[^\r\n]*?peakRefreshRate=([0-9.]+)')
    $supported = [regex]::Match($dump, 'supportedRefreshRates \[([^\]]+)\]', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase).Groups[1].Value
    $appRequest = [regex]::Match($dump, 'PRIORITY_APP_REQUEST_RENDER_FRAME_RATE_RANGE -> RenderVote\{ RefreshRateVote\{\s*mMinRefreshRate=([0-9.]+),\s*mMaxRefreshRate=([0-9.]+)')

    return [PSCustomObject]@{
        ActiveModeId       = $activeMode
        ActivePhysicalHz   = $sfMode.Groups[2].Value
        ActiveRenderHz     = $activeRender
        AppRequestedMaxHz  = $appRequest.Groups[2].Value
        SupportedRates     = $supported
    }
}

function Write-DeviceSummary {
    param([PSCustomObject]$Device)

    Write-Host "Device:  $($Device.Model) ($($Device.Device))"
    Write-Host "Build:   $($Device.Build)"
    Write-Host "System:  Android $($Device.Android), ColorOS/OPlus $($Device.OPlus)"
}

function Write-DisplaySummary {
    param([PSCustomObject]$State)

    Write-Host "Active mode:          $($State.ActiveModeId)"
    Write-Host "Active physical rate: $($State.ActivePhysicalHz) Hz"
    Write-Host "Active render rate:   $($State.ActiveRenderHz) Hz"
    if ($State.AppRequestedMaxHz) {
        Write-Host "Foreground app cap:   $($State.AppRequestedMaxHz) Hz"
    }
}

function New-GT7Backup {
    param([string]$RequestedPath)

    $deviceInfo = Assert-TargetDevice
    if ([string]::IsNullOrWhiteSpace($RequestedPath)) {
        $backupDirectory = Join-Path $PSScriptRoot 'backups'
        $fileName = '{0}-{1}.json' -f $deviceInfo.Serial, (Get-Date -Format 'yyyyMMdd-HHmmss')
        $path = Join-Path $backupDirectory $fileName
    } else {
        $path = $RequestedPath
    }

    $parent = Split-Path -Parent $path
    if (-not [string]::IsNullOrWhiteSpace($parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }

    $payload = [ordered]@{
        Format    = 1
        CreatedAt = (Get-Date).ToString('o')
        Device    = $deviceInfo
        Settings  = @(Get-DisplaySettings)
    }
    $json = ConvertTo-Json -InputObject $payload -Depth 6
    Set-Content -LiteralPath $path -Value $json -Encoding UTF8
    return (Resolve-Path -LiteralPath $path).Path
}

function Resolve-BackupFile {
    param(
        [PSCustomObject]$Device,
        [string]$RequestedPath
    )

    if (-not [string]::IsNullOrWhiteSpace($RequestedPath)) {
        if (-not (Test-Path -LiteralPath $RequestedPath -PathType Leaf)) {
            throw "Backup file not found: '$RequestedPath'."
        }
        return (Resolve-Path -LiteralPath $RequestedPath).Path
    }

    $backupDirectory = Join-Path $PSScriptRoot 'backups'
    if (Test-Path -LiteralPath $backupDirectory -PathType Container) {
        $latest = Get-ChildItem -LiteralPath $backupDirectory -Filter "$($Device.Serial)-*.json" -File |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($latest) {
            return $latest.FullName
        }
    }
    throw 'No backup was specified and no backup for this device was found.'
}

function Get-FirstRegexValue {
    param(
        [string]$Text,
        [string]$Pattern
    )

    $match = [regex]::Match($Text, $Pattern, [System.Text.RegularExpressions.RegexOptions]::Multiline)
    if ($match.Success) {
        return $match.Groups[1].Value.Trim()
    }
    return $null
}

function Convert-StatsNumber {
    param([string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return $null
    }
    return [double]::Parse($Value, [System.Globalization.CultureInfo]::InvariantCulture)
}

function Convert-AndroidDurationToSeconds {
    param([string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) {
        return $null
    }

    $seconds = 0.0
    $found = $false
    foreach ($match in [regex]::Matches($Text, '(\d+(?:\.\d+)?)(ms|d|h|m|s)')) {
        $value = [double]::Parse($match.Groups[1].Value, [System.Globalization.CultureInfo]::InvariantCulture)
        switch ($match.Groups[2].Value) {
            'd'  { $seconds += $value * 86400.0 }
            'h'  { $seconds += $value * 3600.0 }
            'm'  { $seconds += $value * 60.0 }
            's'  { $seconds += $value }
            'ms' { $seconds += $value / 1000.0 }
        }
        $found = $true
    }
    if ($found) {
        return [math]::Round($seconds, 3)
    }
    return $null
}

function New-DurationMeasurement {
    param([string]$Raw)

    $normalized = $Raw
    if (-not [string]::IsNullOrWhiteSpace($Raw)) {
        $durationMatch = [regex]::Match($Raw, '^\s*(?<duration>(?:(?:\d+(?:\.\d+)?)(?:ms|d|h|m|s)\s*)+)')
        if ($durationMatch.Success) {
            $normalized = $durationMatch.Groups['duration'].Value.Trim()
        }
    }
    return [PSCustomObject]@{
        Raw     = $normalized
        Seconds = Convert-AndroidDurationToSeconds -Text $normalized
    }
}

function Get-StatsField {
    param(
        [string]$Section,
        [string]$Name
    )

    return Get-FirstRegexValue -Text $Section -Pattern ('^\s*{0}:\s*(.+?)\s*$' -f [regex]::Escape($Name))
}

function Get-StatsFieldNumber {
    param(
        [string]$Section,
        [string]$Name
    )

    $value = Get-FirstRegexValue -Text $Section -Pattern ('^\s*{0}:\s*([0-9.]+)' -f [regex]::Escape($Name))
    return Convert-StatsNumber -Value $value
}

function Get-PowerSettingDefinitions {
    return @(
        @{ Namespace = 'system'; Key = 'screen_brightness_mode' },
        @{ Namespace = 'system'; Key = 'screen_brightness' },
        @{ Namespace = 'system'; Key = 'screen_off_timeout' },
        @{ Namespace = 'system'; Key = 'min_refresh_rate' },
        @{ Namespace = 'system'; Key = 'peak_refresh_rate' },
        @{ Namespace = 'secure'; Key = 'ui_night_mode' },
        @{ Namespace = 'secure'; Key = 'doze_always_on' },
        @{ Namespace = 'global'; Key = 'power_adaptive_mode' },
        @{ Namespace = 'global'; Key = 'mobile_data_always_on' },
        @{ Namespace = 'global'; Key = 'network_avoid_bad_wifi' },
        @{ Namespace = 'global'; Key = 'wifi_scan_always_enabled' },
        @{ Namespace = 'global'; Key = 'ble_scan_always_enabled' },
        @{ Namespace = 'global'; Key = 'network_recommendations_enabled' },
        @{ Namespace = 'global'; Key = 'wifi_wakeup_enabled' }
    )
}

function Get-PowerSettings {
    foreach ($definition in @(Get-PowerSettingDefinitions)) {
        [PSCustomObject]@{
            Namespace = $definition.Namespace
            Key       = $definition.Key
            Value     = Get-Setting -Namespace $definition.Namespace -Key $definition.Key
        }
    }
}

function Get-BatteryPowerSnapshot {
    $battery = Get-AdbText -AdbArguments @('shell', 'dumpsys', 'battery')
    $power = Get-AdbText -AdbArguments @('shell', 'dumpsys', 'power')
    $status = Get-FirstRegexValue -Text $battery -Pattern '^\s*status:\s*(\d+)\s*$'
    $acPowered = (Get-FirstRegexValue -Text $battery -Pattern '^\s*AC powered:\s*(\w+)') -eq 'true'
    $usbPowered = (Get-FirstRegexValue -Text $battery -Pattern '^\s*USB powered:\s*(\w+)') -eq 'true'
    $wirelessPowered = (Get-FirstRegexValue -Text $battery -Pattern '^\s*Wireless powered:\s*(\w+)') -eq 'true'
    $dockPowered = (Get-FirstRegexValue -Text $battery -Pattern '^\s*Dock powered:\s*(\w+)') -eq 'true'
    $temperature = Get-FirstRegexValue -Text $battery -Pattern '^\s*temperature:\s*(-?\d+)\s*$'

    return [PSCustomObject]@{
        LevelPercent         = Convert-StatsNumber -Value (Get-FirstRegexValue -Text $battery -Pattern '^\s*level:\s*(\d+)\s*$')
        Scale                = Convert-StatsNumber -Value (Get-FirstRegexValue -Text $battery -Pattern '^\s*scale:\s*(\d+)\s*$')
        StatusCode           = Convert-StatsNumber -Value $status
        HealthCode           = Convert-StatsNumber -Value (Get-FirstRegexValue -Text $battery -Pattern '^\s*health:\s*(\d+)\s*$')
        TemperatureC         = if ($temperature) { [double]$temperature / 10.0 } else { $null }
        ChargeCounterMicroAh = Convert-StatsNumber -Value (Get-FirstRegexValue -Text $battery -Pattern '^\s*Charge counter:\s*(\d+)\s*$')
        AcPowered            = $acPowered
        UsbPowered           = $usbPowered
        WirelessPowered      = $wirelessPowered
        DockPowered          = $dockPowered
        IsPowered            = ($acPowered -or $usbPowered -or $wirelessPowered -or $dockPowered)
        Wakefulness          = Get-FirstRegexValue -Text $power -Pattern '^\s*mWakefulness=([^\r\n]+)'
        StayOn               = (Get-FirstRegexValue -Text $power -Pattern '^\s*mStayOn=(\w+)') -eq 'true'
    }
}

function Get-DozeSnapshot {
    $doze = Get-AdbText -AdbArguments @('shell', 'dumpsys', 'deviceidle')
    return [PSCustomObject]@{
        DeepEnabled     = (Get-FirstRegexValue -Text $doze -Pattern '(?<!\w)mDeepEnabled=(\w+)') -eq 'true'
        LightEnabled    = (Get-FirstRegexValue -Text $doze -Pattern '(?<!\w)mLightEnabled=(\w+)') -eq 'true'
        ScreenOn        = (Get-FirstRegexValue -Text $doze -Pattern '^\s*mScreenOn=(\w+)') -eq 'true'
        NetworkConnected = (Get-FirstRegexValue -Text $doze -Pattern '^\s*mNetworkConnected=(\w+)') -eq 'true'
        Charging        = (Get-FirstRegexValue -Text $doze -Pattern '^\s*mCharging=(\w+)') -eq 'true'
        ForceIdle       = (Get-FirstRegexValue -Text $doze -Pattern '^\s*mForceIdle=(\w+)') -eq 'true'
        DeepState       = Get-FirstRegexValue -Text $doze -Pattern '^\s*mState=([^\s]+)'
        LightState      = Get-FirstRegexValue -Text $doze -Pattern 'mLightState=([^\s]+)'
        InactiveTimeout = Get-FirstRegexValue -Text $doze -Pattern '^\s*inactive_to=([^\r\n]+)'
        LightAfterInactiveTimeout = Get-FirstRegexValue -Text $doze -Pattern '^\s*light_after_inactive_to=([^\r\n]+)'
        IdleAfterInactiveTimeout  = Get-FirstRegexValue -Text $doze -Pattern '^\s*idle_after_inactive_to=([^\r\n]+)'
    }
}

function Get-BatteryStatsSnapshot {
    $stats = Get-AdbText -AdbArguments @('shell', 'dumpsys', 'batterystats')
    $chargeMatch = [regex]::Match($stats, '(?ms)^Statistics since last charge:\s*$\n(?<body>.*?)(?=^  Estimated power use \(mAh\):|\z)')
    $powerMatch = [regex]::Match($stats, '(?ms)^  Estimated power use \(mAh\):\s*$\n(?<body>.*?)(?=^UIDs removed|\z)')
    if (-not $chargeMatch.Success -or -not $powerMatch.Success) {
        throw 'The Android battery statistics format was not recognized. No statistics were reset and no settings were changed.'
    }

    $charge = $chargeMatch.Groups['body'].Value
    $power = $powerMatch.Groups['body'].Value
    $screenOff = Get-StatsField -Section $charge -Name 'Time on battery screen off'
    $screenOffRealtime = if ($screenOff) { ($screenOff -split '\s+realtime')[0] } else { $null }
    $screenOffUptimeMatch = [regex]::Match($screenOff, 'realtime,\s*(?<uptime>.+?)\s*\(')

    $components = @()
    foreach ($match in [regex]::Matches($power, '(?m)^    (?<name>[a-z_]+):\s*(?<value>[0-9.]+)\s+apps:')) {
        $components += [PSCustomObject]@{
            Component    = $match.Groups['name'].Value
            EstimatedMah = Convert-StatsNumber -Value $match.Groups['value'].Value
        }
    }

    $packagesByUid = @{}
    $packageList = Get-AdbText -AdbArguments @('shell', 'pm', 'list', 'packages', '-U')
    foreach ($match in [regex]::Matches($packageList, '(?m)^package:(?<package>.+?)\s+uid:(?<uid>\d+)\s*$')) {
        $uid = $match.Groups['uid'].Value
        if (-not $packagesByUid.ContainsKey($uid)) {
            $packagesByUid[$uid] = @()
        }
        $packagesByUid[$uid] += $match.Groups['package'].Value
    }

    $topConsumers = @()
    $uidMatches = [regex]::Matches($power, '(?m)^  UID (?<uid>[^:]+):\s*(?<total>[0-9.]+)(?<rest>[^\n]*)')
    foreach ($match in @($uidMatches | Select-Object -First 10)) {
        $uidText = $match.Groups['uid'].Value.Trim()
        $packages = @()
        if ($uidText -match '^u(?<user>\d+)a(?<app>\d+)$') {
            $uidNumber = ([int64]$Matches.user * 100000) + 10000 + [int64]$Matches.app
            if ($packagesByUid.ContainsKey([string]$uidNumber)) {
                $packages = @($packagesByUid[[string]$uidNumber] | Sort-Object -Unique)
            }
        }
        $rest = $match.Groups['rest'].Value
        $topConsumers += [PSCustomObject]@{
            Uid           = $uidText
            Packages      = $packages
            EstimatedMah  = Convert-StatsNumber -Value $match.Groups['total'].Value
            ForegroundMah = Convert-StatsNumber -Value (Get-FirstRegexValue -Text $rest -Pattern '\sfg:\s*([0-9.]+)')
            BackgroundMah = Convert-StatsNumber -Value (Get-FirstRegexValue -Text $rest -Pattern '\sbg:\s*([0-9.]+)')
            CachedMah     = Convert-StatsNumber -Value (Get-FirstRegexValue -Text $rest -Pattern '\scached:\s*([0-9.]+)')
        }
    }

    return [PSCustomObject]@{
        StatsStartClockTime = Get-StatsField -Section $charge -Name 'Start clock time'
        EstimatedBatteryCapacityMah = Get-StatsFieldNumber -Section $charge -Name 'Estimated battery capacity'
        TimeOnBatteryRealtime = New-DurationMeasurement -Raw ((Get-StatsField -Section $charge -Name 'Time on battery') -split '\s+realtime')[0]
        TimeOnBatteryUptime = New-DurationMeasurement -Raw ([regex]::Match((Get-StatsField -Section $charge -Name 'Time on battery'), 'realtime,\s*(?<uptime>.+?)\s*\(').Groups['uptime'].Value)
        ScreenOffRealtime = New-DurationMeasurement -Raw $screenOffRealtime
        ScreenOffUptime = New-DurationMeasurement -Raw $screenOffUptimeMatch.Groups['uptime'].Value
        ScreenOn = New-DurationMeasurement -Raw ((Get-StatsField -Section $charge -Name 'Screen on') -split '\s+\(')[0]
        ScreenDoze = New-DurationMeasurement -Raw ((Get-StatsField -Section $charge -Name 'Time on battery screen doze') -split '\s+\(')[0]
        DeviceLightIdling = New-DurationMeasurement -Raw ((Get-StatsField -Section $charge -Name 'Device light idling') -split '\s+\(')[0]
        DeviceDeepIdling = New-DurationMeasurement -Raw ((Get-StatsField -Section $charge -Name 'Device full idling') -split '\s+\(')[0]
        PartialWakelock = New-DurationMeasurement -Raw (Get-StatsField -Section $charge -Name 'Total partial wakelock time')
        DischargeMah = Get-StatsFieldNumber -Section $charge -Name 'Discharge'
        ScreenOffDischargeMah = Get-StatsFieldNumber -Section $charge -Name 'Screen off discharge'
        ScreenDozeDischargeMah = Get-StatsFieldNumber -Section $charge -Name 'Screen doze discharge'
        ScreenOnDischargeMah = Get-StatsFieldNumber -Section $charge -Name 'Screen on discharge'
        LightDozeDischargeMah = Get-StatsFieldNumber -Section $charge -Name 'Device light doze discharge'
        DeepDozeDischargeMah = Get-StatsFieldNumber -Section $charge -Name 'Device deep doze discharge'
        EstimatedPowerUse = [PSCustomObject]@{
            CapacityMah = Convert-StatsNumber -Value (Get-FirstRegexValue -Text $power -Pattern '^\s*Capacity:\s*([0-9.]+)')
            ComputedDrainMah = Convert-StatsNumber -Value (Get-FirstRegexValue -Text $power -Pattern 'Computed drain:\s*([0-9.]+)')
            ActualDrainMah = Convert-StatsNumber -Value (Get-FirstRegexValue -Text $power -Pattern 'actual drain:\s*([0-9.]+)')
            GlobalComponents = $components
            TopUidConsumers = $topConsumers
            Scope = 'Android model estimates for all charge states in the current statistics window. UID totals can include screen-attributed and charging-period use; they are not background-only measurements.'
        }
    }
}

function Run-PowerAudit {
    $deviceInfo = Assert-TargetDevice
    Write-DeviceSummary -Device $deviceInfo
    Write-Host "`nRunning read-only power audit. Battery statistics will not be reset."

    $battery = Get-BatteryPowerSnapshot
    $doze = Get-DozeSnapshot
    $settings = @(Get-PowerSettings)
    $stats = Get-BatteryStatsSnapshot
    $display = Get-DisplayState

    $observations = @(
        'PowerAudit never applies changes. Preserve normal third-party app background and notification policies unless a separate controlled test identifies a specific problem.',
        'Keep the user-selected light mode and current always-on-display configuration; this audit does not change either one.',
        'For a controlled comparison, use separate fixed-duration unplugged sessions with similar brightness, network and app workload. Do not treat one battery-level step as an exact mAh measurement.'
    )
    if ($battery.IsPowered) {
        $observations += 'The device was powered during this snapshot. This is a configuration and cumulative-statistics baseline, not a controlled unplugged screen-off measurement.'
    }
    if ($doze.DeepEnabled -and $doze.LightEnabled) {
        $observations += 'Both deep and light Doze are enabled; forcing additional idle restrictions has no demonstrated benefit in this audit.'
    }
    $bleScan = $settings | Where-Object { $_.Namespace -eq 'global' -and $_.Key -eq 'ble_scan_always_enabled' } | Select-Object -First 1
    if ($bleScan -and $bleScan.Value -eq '1') {
        $observations += 'Background Bluetooth scanning remains at the ColorOS-managed value 1. A previous write of 0 was automatically restored by the system, so this audit does not repeat it.'
    }

    $reportDirectory = Join-Path $PSScriptRoot 'reports'
    New-Item -ItemType Directory -Path $reportDirectory -Force | Out-Null
    $reportPath = Join-Path $reportDirectory ('power-audit-{0}.json' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $report = [ordered]@{
        Format          = 1
        CreatedAt       = (Get-Date).ToString('o')
        ReadOnly        = $true
        ChangesApplied  = $false
        BatteryStatsReset = $false
        Device          = $deviceInfo
        Battery         = $battery
        Settings        = $settings
        Display         = $display
        Doze            = $doze
        SinceLastCharge = $stats
        Observations    = $observations
        MeasurementLimits = @(
            'Android battery statistics and power-use values are system accounting data and model estimates, not an external power-meter measurement.',
            'Cumulative since-last-charge values can mix battery and charging periods. Compare matching fields and session conditions rather than treating every total as unplugged drain.',
            'A single snapshot establishes a baseline; it does not prove a change in battery life.'
        )
    }
    Set-Content -LiteralPath $reportPath -Value (ConvertTo-Json -InputObject $report -Depth 10) -Encoding UTF8

    Write-Host "Battery: $($battery.LevelPercent)% | $($battery.TemperatureC) degC | powered=$($battery.IsPowered)"
    Write-Host "Doze: deep=$($doze.DeepEnabled), light=$($doze.LightEnabled), state=$($doze.DeepState)/$($doze.LightState)"
    Write-Host "Statistics start: $($stats.StatsStartClockTime)"
    Write-Host "On battery: $($stats.TimeOnBatteryRealtime.Raw)"
    Write-Host "Screen on/off: $($stats.ScreenOn.Raw) / $($stats.ScreenOffRealtime.Raw)"
    Write-Host "Recorded discharge total/screen-on/screen-off: $($stats.DischargeMah)/$($stats.ScreenOnDischargeMah)/$($stats.ScreenOffDischargeMah) mAh"
    Write-Host "`nPower audit report: $reportPath"
    Write-Host 'Audit only: no setting, package state, AppOps mode or battery statistics history was changed.'
}

function Run-Audit {
    $deviceInfo = Assert-TargetDevice
    Write-DeviceSummary -Device $deviceInfo
    $state = Get-DisplayState
    Write-Host "Supported rates:      $($state.SupportedRates)"
    Write-DisplaySummary -State $state
    Write-Host "`nStored refresh settings:"
    foreach ($setting in @(Get-DisplaySettings)) {
        Write-Host "  $($setting.Namespace)/$($setting.Key) = $($setting.Value)"
    }

    $bucket = Get-AdbText -AdbArguments @('shell', 'am', 'get-standby-bucket', 'com.heytap.htms')
    $notification = Get-AdbText -AdbArguments @('shell', 'cmd', 'appops', 'get', 'com.heytap.htms', 'POST_NOTIFICATION')
    Write-Host "`nHTMS standby bucket: $bucket ($(Get-StandbyBucketDescription -Bucket $bucket))"
    Write-Host "HTMS notification op: $notification"
    Write-Host "`nAudit only: no setting or package was changed."
}

function Run-Optimize {
    $deviceInfo = Assert-TargetDevice
    Write-DeviceSummary -Device $deviceInfo
    Write-Host "`nRunning conservative speed-profile compilation. No settings or packages are removed."

    $installed = Get-AdbText -AdbArguments @('shell', 'pm', 'list', 'packages')
    $priorityPackages = @(
        'com.oplus.camera',
        'com.android.cameraextensions',
        'com.coloros.gallery3d'
    )
    $failures = @()

    foreach ($package in $priorityPackages) {
        if ($installed -notmatch "(?m)^package:$([regex]::Escape($package))$") {
            Write-Warning "$package is not installed for user 0; skipped."
            continue
        }

        $timer = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            $result = Get-AdbText -AdbArguments @('shell', 'cmd', 'package', 'compile', '-m', 'speed-profile', $package)
            $timer.Stop()
            if ($result -notmatch 'Success') {
                throw "Compiler returned '$result'."
            }
            Write-Host "  [OK] $package ($([math]::Round($timer.Elapsed.TotalSeconds, 2)) s): $result"
        } catch {
            $timer.Stop()
            $failures += $package
            Write-Warning "$package failed: $($_.Exception.Message)"
        }
    }

    if ($failures.Count -gt 0) {
        throw "Compilation failed for: $($failures -join ', ')"
    }
    Write-Host "`nConservative optimization completed. Debloat, standby changes, fstrim and persistent refresh locks were not applied."
}

function Run-RefreshTest {
    $deviceInfo = Assert-TargetDevice
    Write-DeviceSummary -Device $deviceInfo
    $original = @(Get-DisplaySettings)
    Write-Host "`nTemporarily requesting $script:TargetRate Hz. Original settings will be restored in a finally block."

    try {
        Invoke-Adb -AdbArguments @('shell', 'input', 'keyevent', 'KEYCODE_WAKEUP') | Out-Null
        Set-Setting -Namespace 'system' -Key 'min_refresh_rate' -Value $script:TargetRate
        Set-Setting -Namespace 'system' -Key 'peak_refresh_rate' -Value $script:TargetRate
        Start-Sleep -Seconds 3
        Write-Host "`nState during the test:"
        Write-DisplaySummary -State (Get-DisplayState)
        Write-Host 'Note: a foreground app cap can keep the active rate below the requested user setting.'
    } finally {
        Restore-DisplaySettings -Settings $original
        Start-Sleep -Seconds 2
        Write-Host "`nOriginal settings restored and verified:"
        foreach ($setting in @(Get-DisplaySettings)) {
            Write-Host "  $($setting.Namespace)/$($setting.Key) = $($setting.Value)"
        }
    }
}

function Run-RefreshLock {
    $deviceInfo = Assert-TargetDevice
    $original = @(Get-DisplaySettings)
    $backupFile = New-GT7Backup -RequestedPath $BackupPath
    Write-Host "Backup saved to: $backupFile"

    try {
        Set-Setting -Namespace 'system' -Key 'min_refresh_rate' -Value $script:TargetRate
        Set-Setting -Namespace 'system' -Key 'peak_refresh_rate' -Value $script:TargetRate
        Write-Host "Requested $script:TargetRate Hz minimum and peak. The OPPO private key was left unchanged."
        Write-DisplaySummary -State (Get-DisplayState)
        Write-Warning 'This can increase power use, and per-app limits can still override the requested rate.'
    } catch {
        Restore-DisplaySettings -Settings $original
        throw 'The refresh lock failed; the previous display settings were restored. ' + $_.Exception.Message
    }
}

function Run-Restore {
    $deviceInfo = Assert-TargetDevice
    $backupFile = Resolve-BackupFile -Device $deviceInfo -RequestedPath $BackupPath
    $backup = Get-Content -Raw -LiteralPath $backupFile | ConvertFrom-Json

    if ($backup.Format -ne 1) {
        throw "Unsupported backup format in '$backupFile'."
    }
    if ($backup.Device.Serial -ne $deviceInfo.Serial -or $backup.Device.Model -ne $deviceInfo.Model) {
        throw 'The backup belongs to a different device. Refusing to restore it.'
    }

    Restore-DisplaySettings -Settings @($backup.Settings)
    Write-Host "Restored and verified display settings from: $backupFile"
    foreach ($setting in @(Get-DisplaySettings)) {
        Write-Host "  $($setting.Namespace)/$($setting.Key) = $($setting.Value)"
    }
}

function Get-FullSettingDefinitions {
    return @(
        @{ Namespace = 'system'; Key = 'min_refresh_rate' },
        @{ Namespace = 'system'; Key = 'peak_refresh_rate' },
        @{ Namespace = 'global'; Key = 'window_animation_scale' },
        @{ Namespace = 'global'; Key = 'transition_animation_scale' },
        @{ Namespace = 'global'; Key = 'animator_duration_scale' },
        @{ Namespace = 'global'; Key = 'wifi_scan_always_enabled' },
        @{ Namespace = 'global'; Key = 'ble_scan_always_enabled' },
        @{ Namespace = 'global'; Key = 'network_recommendations_enabled' },
        @{ Namespace = 'global'; Key = 'wifi_wakeup_enabled' }
    )
}

function Get-FullSettings {
    foreach ($definition in @(Get-FullSettingDefinitions)) {
        [PSCustomObject]@{
            Namespace = $definition.Namespace
            Key       = $definition.Key
            Value     = Get-Setting -Namespace $definition.Namespace -Key $definition.Key
        }
    }
}

function Get-FullPackageNames {
    return @('com.heytap.pictorial', 'com.coloros.operationManual')
}

function Get-AppOpMode {
    param(
        [string]$Package,
        [string]$Operation
    )

    $result = Get-AdbText -AdbArguments @('shell', 'cmd', 'appops', 'get', $Package, $Operation)
    $match = [regex]::Match($result, "$([regex]::Escape($Operation)):\s*(\w+)")
    if ($match.Success) {
        return $match.Groups[1].Value
    }
    return 'default'
}

function Set-AppOpMode {
    param(
        [string]$Package,
        [string]$Operation,
        [string]$ModeValue
    )

    if ((Get-AppOpMode -Package $Package -Operation $Operation) -ne $ModeValue) {
        Invoke-Adb -AdbArguments @('shell', 'cmd', 'appops', 'set', $Package, $Operation, $ModeValue) | Out-Null
    }
    $actual = Get-AppOpMode -Package $Package -Operation $Operation
    if ($actual -ne $ModeValue) {
        throw "AppOps verification failed for $Package/${Operation}: expected '$ModeValue', got '$actual'."
    }
}

function Get-PackageState {
    param([string]$Package)

    $installedList = Get-AdbText -AdbArguments @('shell', 'pm', 'list', 'packages')
    $installed = $installedList -match "(?m)^package:$([regex]::Escape($Package))$"
    $dump = Get-AdbText -AdbArguments @('shell', 'dumpsys', 'package', $Package)
    $userState = [regex]::Match($dump, 'User 0:[^\r\n]*installed=(true|false)[^\r\n]*suspended=(true|false)[^\r\n]*enabled=(\d+)')
    $enabled = -1
    $suspended = $false
    if ($userState.Success) {
        $suspended = $userState.Groups[2].Value -eq 'true'
        $enabled = [int]$userState.Groups[3].Value
    }

    $idleWhitelist = Get-AdbText -AdbArguments @('shell', 'dumpsys', 'deviceidle', 'whitelist')
    $whitelisted = $idleWhitelist -match "(?m)^\s*(user|system),$([regex]::Escape($Package)),"
    $bucket = 'not-installed'
    if ($installed) {
        $bucket = Get-AdbText -AdbArguments @('shell', 'am', 'get-standby-bucket', $Package)
    }

    return [PSCustomObject]@{
        Package    = $Package
        Installed  = $installed
        Enabled    = $enabled
        Suspended  = $suspended
        Whitelisted = $whitelisted
        Bucket     = $bucket
    }
}

function Restore-PackageState {
    param([PSCustomObject]$Expected)

    if (-not $Expected.Installed) {
        return
    }

    $current = Get-PackageState -Package $Expected.Package
    if (-not $current.Installed) {
        Invoke-Adb -AdbArguments @('shell', 'cmd', 'package', 'install-existing', $Expected.Package) | Out-Null
        $current = Get-PackageState -Package $Expected.Package
        if (-not $current.Installed) {
            throw "Package restoration failed for $($Expected.Package)."
        }
    }

    if ($current.Enabled -ne [int]$Expected.Enabled) {
        switch ([int]$Expected.Enabled) {
            0 { Invoke-Adb -AdbArguments @('shell', 'pm', 'default-state', '--user', '0', $Expected.Package) | Out-Null }
            1 { Invoke-Adb -AdbArguments @('shell', 'pm', 'enable', '--user', '0', $Expected.Package) | Out-Null }
            2 { Invoke-Adb -AdbArguments @('shell', 'pm', 'disable', '--user', '0', $Expected.Package) | Out-Null }
            3 { Invoke-Adb -AdbArguments @('shell', 'pm', 'disable-user', '--user', '0', $Expected.Package) | Out-Null }
            4 { Invoke-Adb -AdbArguments @('shell', 'pm', 'disable-until-used', '--user', '0', $Expected.Package) | Out-Null }
            default { throw "Unsupported original enabled state '$($Expected.Enabled)' for $($Expected.Package)." }
        }
    }

    $current = Get-PackageState -Package $Expected.Package
    if ($current.Suspended -ne [bool]$Expected.Suspended) {
        if ([bool]$Expected.Suspended) {
            Invoke-Adb -AdbArguments @('shell', 'pm', 'suspend', '--user', '0', $Expected.Package) | Out-Null
        } else {
            Invoke-Adb -AdbArguments @('shell', 'pm', 'unsuspend', '--user', '0', $Expected.Package) | Out-Null
        }
    }

    $current = Get-PackageState -Package $Expected.Package
    if ($current.Whitelisted -ne [bool]$Expected.Whitelisted) {
        if ([bool]$Expected.Whitelisted) {
            Invoke-Adb -AdbArguments @('shell', 'cmd', 'deviceidle', 'whitelist', "+$($Expected.Package)") | Out-Null
        } else {
            Invoke-Adb -AdbArguments @('shell', 'cmd', 'deviceidle', 'whitelist', "-$($Expected.Package)") | Out-Null
        }
    }

    $current = Get-PackageState -Package $Expected.Package
    if (-not $current.Installed -or $current.Enabled -ne [int]$Expected.Enabled -or
        $current.Suspended -ne [bool]$Expected.Suspended -or $current.Whitelisted -ne [bool]$Expected.Whitelisted) {
        throw "Package state verification failed after restoring $($Expected.Package)."
    }
}

function New-FullBackup {
    param([string]$RequestedPath)

    $deviceInfo = Assert-TargetDevice
    if ([string]::IsNullOrWhiteSpace($RequestedPath)) {
        $directory = Join-Path $PSScriptRoot 'full-backups'
        $fileName = '{0}-full-{1}.json' -f $deviceInfo.Serial, (Get-Date -Format 'yyyyMMdd-HHmmss')
        $path = Join-Path $directory $fileName
    } else {
        $path = $RequestedPath
    }
    $parent = Split-Path -Parent $path
    if (-not [string]::IsNullOrWhiteSpace($parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }

    $packageStates = @()
    foreach ($package in @(Get-FullPackageNames)) {
        $packageStates += Get-PackageState -Package $package
    }
    $payload = [ordered]@{
        Format       = 2
        CreatedAt    = (Get-Date).ToString('o')
        Device       = $deviceInfo
        Settings     = @(Get-FullSettings)
        Packages     = $packageStates
        HtmsBucket   = Get-AdbText -AdbArguments @('shell', 'am', 'get-standby-bucket', 'com.heytap.htms')
        HtmsPostNotification = Get-AppOpMode -Package 'com.heytap.htms' -Operation 'POST_NOTIFICATION'
    }
    Set-Content -LiteralPath $path -Value (ConvertTo-Json -InputObject $payload -Depth 6) -Encoding UTF8
    return (Resolve-Path -LiteralPath $path).Path
}

function Resolve-FullBackupFile {
    param(
        [PSCustomObject]$Device,
        [string]$RequestedPath
    )

    if (-not [string]::IsNullOrWhiteSpace($RequestedPath)) {
        if (-not (Test-Path -LiteralPath $RequestedPath -PathType Leaf)) {
            throw "Full backup not found: '$RequestedPath'."
        }
        return (Resolve-Path -LiteralPath $RequestedPath).Path
    }
    $directory = Join-Path $PSScriptRoot 'full-backups'
    if (Test-Path -LiteralPath $directory -PathType Container) {
        $latest = Get-ChildItem -LiteralPath $directory -Filter "$($Device.Serial)-full-*.json" -File |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($latest) {
            return $latest.FullName
        }
    }
    throw 'No full backup was specified and no full backup for this device was found.'
}

function Restore-FullBackupData {
    param([PSCustomObject]$Backup)

    foreach ($setting in @($Backup.Settings)) {
        Set-Setting -Namespace $setting.Namespace -Key $setting.Key -Value ([string]$setting.Value)
    }
    Set-AppOpMode -Package 'com.heytap.htms' -Operation 'POST_NOTIFICATION' -ModeValue ([string]$Backup.HtmsPostNotification)
    foreach ($package in @($Backup.Packages)) {
        Restore-PackageState -Expected $package
    }
    $currentBucket = Get-AdbText -AdbArguments @('shell', 'am', 'get-standby-bucket', 'com.heytap.htms')
    if ($currentBucket -ne [string]$Backup.HtmsBucket) {
        throw "HTMS bucket changed unexpectedly: original '$($Backup.HtmsBucket)', current '$currentBucket'."
    }
}

function Set-BleScanPreference {
    Set-Setting -Namespace 'global' -Key 'ble_scan_always_enabled' -Value '0'
    $immediate = Get-Setting -Namespace 'global' -Key 'ble_scan_always_enabled'
    Start-Sleep -Seconds 5
    $delayed = Get-Setting -Namespace 'global' -Key 'ble_scan_always_enabled'
    $persistent = $delayed -eq '0'

    if ($persistent) {
        Write-Host "  [OK] Background Bluetooth scanning remained disabled after 5 seconds."
        $note = 'The requested value remained in place after 5 seconds.'
    } else {
        Write-Host "  [INFO] ColorOS restored ble_scan_always_enabled to '$delayed' within 5 seconds; keeping the system value."
        $note = 'ColorOS restored the system value within 5 seconds. Persistent disable is not supported by this non-Root method.'
    }

    return [PSCustomObject]@{
        RequestedValue = '0'
        ImmediateValue = $immediate
        DelayedValue   = $delayed
        DelaySeconds   = 5
        Persistent     = $persistent
        Note           = $note
    }
}

function Get-CompileControlPaths {
    param([PSCustomObject]$DeviceInfo)

    $safeSerial = [regex]::Replace($DeviceInfo.Serial, '[^A-Za-z0-9_.-]', '_')
    $directory = Join-Path ([System.IO.Path]::GetTempPath()) 'GT7-Turbo'
    return @{
        Directory = $directory
        Run       = Join-Path $directory "$safeSerial-compile-run.json"
        Stop      = Join-Path $directory "$safeSerial-compile-stop.json"
    }
}

function Write-CompileRunControl {
    param(
        [hashtable]$Paths,
        [PSCustomObject]$DeviceInfo,
        [string]$RunId
    )

    New-Item -ItemType Directory -Path $Paths.Directory -Force | Out-Null
    $payload = [ordered]@{
        RunId        = $RunId
        ProcessId    = $PID
        StartedAt    = (Get-Date).ToString('o')
        DeviceSerial = $DeviceInfo.Serial
    }
    Set-Content -LiteralPath $Paths.Run -Value (ConvertTo-Json -InputObject $payload) -Encoding UTF8
}

function Remove-CompileRunControl {
    param([hashtable]$Paths)

    foreach ($path in @($Paths.Run, $Paths.Stop)) {
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            Remove-Item -LiteralPath $path -Force
        }
    }
}

function Test-CompileStopRequested {
    param(
        [hashtable]$Paths,
        [string]$RunId
    )

    if (-not (Test-Path -LiteralPath $Paths.Stop -PathType Leaf)) {
        return $false
    }
    try {
        $request = Get-Content -Raw -LiteralPath $Paths.Stop | ConvertFrom-Json
        return $request.RunId -eq $RunId
    } catch {
        return $false
    }
}

function Request-CompileStop {
    $deviceInfo = Assert-TargetDevice
    $paths = Get-CompileControlPaths -DeviceInfo $deviceInfo
    if (-not (Test-Path -LiteralPath $paths.Run -PathType Leaf)) {
        Write-Host 'No active GT7 compilation was found for this device.'
        return
    }

    $run = Get-Content -Raw -LiteralPath $paths.Run | ConvertFrom-Json
    $process = Get-Process -Id ([int]$run.ProcessId) -ErrorAction SilentlyContinue
    if (-not $process -or $run.DeviceSerial -ne $deviceInfo.Serial) {
        Remove-CompileRunControl -Paths $paths
        Write-Host 'Only a stale compilation control file was found; it has been cleaned up.'
        return
    }

    $request = [ordered]@{
        RunId       = $run.RunId
        RequestedAt = (Get-Date).ToString('o')
    }
    Set-Content -LiteralPath $paths.Stop -Value (ConvertTo-Json -InputObject $request) -Encoding UTF8
    Write-Host "Stop requested for compilation run $($run.RunId)."
    Write-Host 'The current ADB package operation will finish; remaining packages will be marked NotRun and a report will be saved.'
}

function Assert-NoActiveDeviceCompilation {
    $processes = Get-AdbText -AdbArguments @('shell', 'ps', '-ef')
    $active = @($processes -split "`n" | Where-Object {
        $_ -match '(?i)(^|\s)cmd package compile(\s|$)'
    })
    if ($active.Count -gt 0) {
        throw "Another package compilation is already active on the device: $($active[0].Trim())"
    }
}

function Get-BatteryTemperatureC {
    $battery = Get-AdbText -AdbArguments @('shell', 'dumpsys', 'battery')
    $match = [regex]::Match($battery, '(?m)^\s*temperature:\s*(-?\d+)\s*$')
    if (-not $match.Success) {
        throw 'Unable to read the Android battery temperature; compilation is stopped rather than running without temperature protection.'
    }
    return [double]$match.Groups[1].Value / 10.0
}

function Wait-CompileTemperatureGate {
    param(
        [hashtable]$Paths,
        [string]$RunId,
        [double]$PauseTemperature,
        [double]$AbortTemperature,
        [int]$MaxPauseSeconds
    )

    $temperature = Get-BatteryTemperatureC
    $maxTemperature = $temperature
    $pauseTimer = [System.Diagnostics.Stopwatch]::new()

    while ($temperature -ge $PauseTemperature) {
        if (Test-CompileStopRequested -Paths $Paths -RunId $RunId) {
            return [PSCustomObject]@{
                Status = 'Cancelled'; Reason = 'Stop requested by StopCompile during a cooling pause.'
                TemperatureC = $temperature; MaxTemperatureC = $maxTemperature
                PausedSeconds = [math]::Round($pauseTimer.Elapsed.TotalSeconds, 2)
            }
        }
        if ($temperature -ge $AbortTemperature) {
            return [PSCustomObject]@{
                Status = 'ThermalStopped'
                Reason = "Battery temperature ${temperature} degC reached the abort threshold ${AbortTemperature} degC."
                TemperatureC = $temperature; MaxTemperatureC = $maxTemperature
                PausedSeconds = [math]::Round($pauseTimer.Elapsed.TotalSeconds, 2)
            }
        }
        if (-not $pauseTimer.IsRunning) {
            $pauseTimer.Start()
        }
        if ($pauseTimer.Elapsed.TotalSeconds -ge $MaxPauseSeconds) {
            return [PSCustomObject]@{
                Status = 'ThermalStopped'
                Reason = "Battery temperature stayed at or above ${PauseTemperature} degC for $MaxPauseSeconds seconds."
                TemperatureC = $temperature; MaxTemperatureC = $maxTemperature
                PausedSeconds = [math]::Round($pauseTimer.Elapsed.TotalSeconds, 2)
            }
        }

        $remaining = $MaxPauseSeconds - $pauseTimer.Elapsed.TotalSeconds
        $sleepSeconds = [math]::Min(8, [math]::Max(1, [math]::Ceiling($remaining)))
        Write-Host "  [THERMAL] Battery ${temperature} degC >= ${PauseTemperature} degC; pausing for $sleepSeconds second(s)."
        Start-Sleep -Seconds $sleepSeconds
        $temperature = Get-BatteryTemperatureC
        if ($temperature -gt $maxTemperature) {
            $maxTemperature = $temperature
        }
    }

    return [PSCustomObject]@{
        Status = 'Ready'; Reason = $null; TemperatureC = $temperature; MaxTemperatureC = $maxTemperature
        PausedSeconds = [math]::Round($pauseTimer.Elapsed.TotalSeconds, 2)
    }
}

function Invoke-AllPackageCompilation {
    param(
        [PSCustomObject]$DeviceInfo,
        [string]$ReportPrefix = 'compile-all',
        [double]$PauseTemperature,
        [double]$AbortTemperature,
        [int]$MaxPauseSeconds
    )

    if ($AbortTemperature -le $PauseTemperature) {
        throw 'CompileAbortTemperature must be greater than CompilePauseTemperature.'
    }

    $mutex = [System.Threading.Mutex]::new($false, 'Local\GT7-Turbo-CompileAll')
    $mutexHeld = $false
    $controlPaths = $null
    $runId = $null
    try {
        try {
            $mutexHeld = $mutex.WaitOne(0)
        } catch [System.Threading.AbandonedMutexException] {
            $mutexHeld = $true
        }
        if (-not $mutexHeld) {
            throw 'Another GT7 compilation is already running in this Windows session. Use -Mode StopCompile to stop it safely.'
        }

        Assert-NoActiveDeviceCompilation
        $controlPaths = Get-CompileControlPaths -DeviceInfo $DeviceInfo
        $runId = [guid]::NewGuid().ToString('N')
        Write-CompileRunControl -Paths $controlPaths -DeviceInfo $DeviceInfo -RunId $runId
        Write-Host "Compilation run ID: $runId"
        Write-Host "Temperature protection: pause at ${PauseTemperature} degC, stop at ${AbortTemperature} degC; maximum continuous pause $MaxPauseSeconds seconds."

        $packageList = Get-AdbText -AdbArguments @('shell', 'pm', 'list', 'packages', '--user', '0')
    $packageNames = @([regex]::Matches($packageList, '(?m)^package:([^\r\n]+)$') |
        ForEach-Object { $_.Groups[1].Value.Trim() } |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } |
        Select-Object -Unique)
    if ($packageNames.Count -eq 0) {
        throw 'Package Manager returned no installed packages for user 0.'
    }

    Write-Host "Compiling $($packageNames.Count) installed packages individually with speed-profile..."
    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    $results = New-Object 'System.Collections.Generic.List[object]'
    $completionStatus = 'Completed'
    $stopReason = $null
    $nextPackageIndex = $packageNames.Count
    $pausedSeconds = 0.0
    $maxTemperatureC = $null

    for ($index = 0; $index -lt $packageNames.Count; $index++) {
        $package = $packageNames[$index]
        if (Test-CompileStopRequested -Paths $controlPaths -RunId $runId) {
            $completionStatus = 'Cancelled'
            $stopReason = 'Stop requested by StopCompile.'
            $nextPackageIndex = $index
            break
        }

        $gate = Wait-CompileTemperatureGate -Paths $controlPaths -RunId $runId -PauseTemperature $PauseTemperature -AbortTemperature $AbortTemperature -MaxPauseSeconds $MaxPauseSeconds
        $pausedSeconds += $gate.PausedSeconds
        if ($null -eq $maxTemperatureC -or $gate.MaxTemperatureC -gt $maxTemperatureC) {
            $maxTemperatureC = $gate.MaxTemperatureC
        }
        if ($gate.Status -ne 'Ready') {
            $completionStatus = $gate.Status
            $stopReason = $gate.Reason
            $nextPackageIndex = $index
            break
        }
        $temperatureC = $gate.TemperatureC

        $packageTimer = [System.Diagnostics.Stopwatch]::StartNew()
        $status = 'Failed'
        $detail = ''
        $compile = $null

        $pathResult = Invoke-AdbCapture -AdbArguments @('shell', 'pm', 'path', $package)
        if ($pathResult.ExitCode -ne 0 -and $pathResult.Text -match '(?i)(device .*(offline|unauthorized)|no devices|daemon|connection|closed|transport)') {
            throw "ADB failed while checking ${package}: $($pathResult.Text)"
        }

        if ([string]::IsNullOrWhiteSpace($pathResult.Text) -or
            ($pathResult.ExitCode -ne 0 -and $pathResult.Text -match '(?i)(unable to get package|unknown package|not found|does not exist)')) {
            $status = 'Skipped'
            $detail = if ([string]::IsNullOrWhiteSpace($pathResult.Text)) {
                'No APK path is currently available for user 0.'
            } else {
                $pathResult.Text
            }
        } elseif ($pathResult.ExitCode -ne 0) {
            throw "pm path failed for ${package}: $($pathResult.Text)"
        } else {
            $compile = Invoke-AdbCapture -AdbArguments @('shell', 'cmd', 'package', 'compile', '-m', 'speed-profile', $package)
            $successPattern = '(?m)^\[' + [regex]::Escape($package) + '\]\s+Success\s*$'
            $bareSuccess = $compile.Text -match '(?m)^Success\s*$'
            if ($compile.ExitCode -eq 0 -and ($compile.Text -match $successPattern -or $bareSuccess)) {
                $status = 'Success'
                $detail = $compile.Text
            } else {
                $detail = if ([string]::IsNullOrWhiteSpace($compile.Text)) {
                    "Compiler exited with code $($compile.ExitCode) and no output."
                } else {
                    $compile.Text
                }

                if ($compile.Text -match '(?i)(unable to get package|unknown package|not found|does not exist)') {
                    $recheck = Invoke-AdbCapture -AdbArguments @('shell', 'pm', 'path', $package)
                    if ($recheck.Text -match '(?i)(device .*(offline|unauthorized)|no devices|daemon|connection|closed|transport)') {
                        throw "ADB failed while rechecking ${package}: $($recheck.Text)"
                    }
                    if ([string]::IsNullOrWhiteSpace($recheck.Text) -or $recheck.ExitCode -ne 0) {
                        $status = 'Skipped'
                        $detail = "Package disappeared or no longer has an APK path. Compiler: $detail"
                    }
                } elseif ($compile.Text -match '(?i)(device .*(offline|unauthorized)|no devices|daemon|connection|closed|transport)') {
                    throw "ADB failed while compiling ${package}: $($compile.Text)"
                }
            }
        }

        $packageTimer.Stop()
        $result = [PSCustomObject]@{
            Package = $package
            Status  = $status
            Detail  = $detail
            PathExitCode = $pathResult.ExitCode
            CompilerExitCode = if ($compile) { $compile.ExitCode } else { $null }
            BatteryTemperatureC = $temperatureC
            Seconds = [math]::Round($packageTimer.Elapsed.TotalSeconds, 2)
        }
        $results.Add($result) | Out-Null
        $label = switch ($status) {
            'Success' { 'OK' }
            'Skipped' { 'SKIP' }
            default   { 'FAIL' }
        }
        Write-Host "  [$label] [$($index + 1)/$($packageNames.Count)] $package ($($result.Seconds) s)"
        if ($status -eq 'Failed') {
            Write-Warning "$package compilation failed: $detail"
        }
    }

    if ($nextPackageIndex -lt $packageNames.Count) {
        for ($index = $nextPackageIndex; $index -lt $packageNames.Count; $index++) {
            $results.Add([PSCustomObject]@{
                Package = $packageNames[$index]
                Status = 'NotRun'
                Detail = $stopReason
                PathExitCode = $null
                CompilerExitCode = $null
                BatteryTemperatureC = $null
                Seconds = 0
            }) | Out-Null
        }
    }

    $timer.Stop()
    $resultArray = @($results.ToArray())
    $failedPackages = @($resultArray | Where-Object { $_.Status -eq 'Failed' } | ForEach-Object { $_.Package })
    $skippedPackages = @($resultArray | Where-Object { $_.Status -eq 'Skipped' } | ForEach-Object { $_.Package })
    $notRunPackages = @($resultArray | Where-Object { $_.Status -eq 'NotRun' } | ForEach-Object { $_.Package })
    $report = [ordered]@{
        Format          = 2
        CreatedAt       = (Get-Date).ToString('o')
        RunId           = $runId
        Status          = $completionStatus
        StopReason      = $stopReason
        Device          = $DeviceInfo
        CompilerFilter  = 'speed-profile'
        PackageCount    = $packageNames.Count
        ProcessedCount  = $packageNames.Count - $notRunPackages.Count
        SuccessCount    = @($resultArray | Where-Object { $_.Status -eq 'Success' }).Count
        SkippedCount    = $skippedPackages.Count
        FailureCount    = $failedPackages.Count
        NotRunCount     = $notRunPackages.Count
        FailedPackages  = $failedPackages
        SkippedPackages = $skippedPackages
        NotRunPackages  = $notRunPackages
        TemperatureProtection = [ordered]@{
            PauseTemperatureC = $PauseTemperature
            AbortTemperatureC = $AbortTemperature
            MaxPauseSeconds   = $MaxPauseSeconds
            PausedSeconds     = [math]::Round($pausedSeconds, 2)
            MaxTemperatureC   = $maxTemperatureC
        }
        ElapsedSeconds  = [math]::Round($timer.Elapsed.TotalSeconds, 2)
        Results         = $resultArray
    }

    $reportDirectory = Join-Path $PSScriptRoot 'reports'
    New-Item -ItemType Directory -Path $reportDirectory -Force | Out-Null
    $reportPath = Join-Path $reportDirectory ('{0}-{1}.json' -f $ReportPrefix, (Get-Date -Format 'yyyyMMdd-HHmmss'))
    Set-Content -LiteralPath $reportPath -Value (ConvertTo-Json -InputObject $report -Depth 8) -Encoding UTF8
    Write-Host "Compilation report: $reportPath"
    Write-Host "Compilation status: $completionStatus$(if ($stopReason) { " - $stopReason" })"
    Write-Host "Compilation totals: $($report.SuccessCount) succeeded, $($report.SkippedCount) skipped, $($report.FailureCount) failed, $($report.NotRunCount) not run."

    return [PSCustomObject]@{
        ReportPath      = (Resolve-Path -LiteralPath $reportPath).Path
        RunId           = $runId
        Status          = $completionStatus
        StopReason      = $stopReason
        PackageCount    = $report.PackageCount
        ProcessedCount  = $report.ProcessedCount
        SuccessCount    = $report.SuccessCount
        SkippedCount    = $report.SkippedCount
        FailureCount    = $report.FailureCount
        NotRunCount     = $report.NotRunCount
        FailedPackages  = $report.FailedPackages
        SkippedPackages = $report.SkippedPackages
        NotRunPackages  = $report.NotRunPackages
        ElapsedSeconds  = $report.ElapsedSeconds
    }
    } finally {
        if ($controlPaths) {
            Remove-CompileRunControl -Paths $controlPaths
        }
        if ($mutexHeld) {
            $mutex.ReleaseMutex()
        }
        $mutex.Dispose()
    }
}

function Run-CompileAll {
    $deviceInfo = Assert-TargetDevice
    Write-DeviceSummary -Device $deviceInfo
    Write-Host "`nRunning standalone all-package maintenance. No settings or package states are changed."
    $compile = Invoke-AllPackageCompilation -DeviceInfo $deviceInfo -ReportPrefix 'compile-all' -PauseTemperature $CompilePauseTemperature -AbortTemperature $CompileAbortTemperature -MaxPauseSeconds $CompileMaxPauseSeconds
    if ($compile.FailureCount -gt 0) {
        throw "Compilation finished with $($compile.FailureCount) failed package(s): $($compile.FailedPackages -join ', '). See $($compile.ReportPath)"
    }
    if ($compile.Status -ne 'Completed') {
        Write-Warning "Compilation stopped before all packages were processed: $($compile.StopReason) Report: $($compile.ReportPath)"
        return
    }
    Write-Host 'All-package compilation finished without package failures.'
}

function Run-FullOptimization {
    $deviceInfo = Assert-TargetDevice
    Write-DeviceSummary -Device $deviceInfo
    $timer = [System.Diagnostics.Stopwatch]::StartNew()
    $backupFile = New-FullBackup -RequestedPath $BackupPath
    $backup = Get-Content -Raw -LiteralPath $backupFile | ConvertFrom-Json
    Write-Host "Full backup saved to: $backupFile"
    $changedPackages = @()

    try {
        Write-Host "`n[1/4] Applying dynamic 144Hz, animation and background scanning settings..."
        Set-Setting -Namespace 'system' -Key 'min_refresh_rate' -Value 'null'
        Set-Setting -Namespace 'system' -Key 'peak_refresh_rate' -Value '144.0'
        foreach ($key in @('window_animation_scale', 'transition_animation_scale', 'animator_duration_scale')) {
            Set-Setting -Namespace 'global' -Key $key -Value '0.5'
        }
        foreach ($key in @('wifi_scan_always_enabled', 'network_recommendations_enabled', 'wifi_wakeup_enabled')) {
            Set-Setting -Namespace 'global' -Key $key -Value '0'
        }
        $bleScanResult = Set-BleScanPreference
        Set-AppOpMode -Package 'com.heytap.htms' -Operation 'POST_NOTIFICATION' -ModeValue 'ignore'

        Write-Host "`n[2/4] Disabling only the restorable lockscreen magazine and user manual for user 0..."
        foreach ($package in @(Get-FullPackageNames)) {
            $state = Get-PackageState -Package $package
            if (-not $state.Installed) {
                Write-Host "  [SKIP] $package is not installed for user 0."
                continue
            }
            if ($state.Enabled -ne 0 -or $state.Suspended) {
                Write-Host "  [SKIP] $package has a non-default enabled or suspended state; respecting the existing state."
                continue
            }

            $uninstalled = $false
            try {
                $result = Get-AdbText -AdbArguments @('shell', 'pm', 'uninstall', '-k', '--user', '0', $package)
                if ($result -match 'Success' -and -not (Get-PackageState -Package $package).Installed) {
                    $uninstalled = $true
                }
            } catch {
                Write-Host "  [INFO] ColorOS blocked user-0 uninstall for $package; trying disable/suspend instead."
            }
            if ($uninstalled) {
                $changedPackages += $package
                Write-Host "  [OK] $package removed for user 0; data and system image retained."
                continue
            }

            try {
                Invoke-Adb -AdbArguments @('shell', 'pm', 'disable-user', '--user', '0', $package) | Out-Null
            } catch {
                Write-Host "  [INFO] disable-user was not permitted for $package."
            }
            try {
                Invoke-Adb -AdbArguments @('shell', 'pm', 'suspend', '--user', '0', $package) | Out-Null
            } catch {
                Write-Host "  [INFO] suspend was not permitted for $package."
            }

            $restrictedState = Get-PackageState -Package $package
            if ($restrictedState.Installed -and $restrictedState.Enabled -eq 0 -and -not $restrictedState.Suspended) {
                Write-Warning "$package could not be disabled or suspended on this build; leaving it unchanged."
                continue
            }
            $changedPackages += $package
            Write-Host "  [OK] $package restricted for user 0 (enabled=$($restrictedState.Enabled), suspended=$($restrictedState.Suspended))."
        }
    } catch {
        Write-Warning 'A reversible step failed. Rolling back settings, AppOps and packages from the full backup.'
        Restore-FullBackupData -Backup $backup
        throw 'Full optimization was rolled back. ' + $_.Exception.Message
    }

    $maintenanceErrors = @()
    $trimResult = 'Not run'
    $compileResult = 'Not run'
    Write-Host "`n[3/4] Running storage TRIM..."
    try {
        $trimOutput = Get-AdbText -AdbArguments @('shell', 'sm', 'fstrim')
        $trimResult = if ([string]::IsNullOrWhiteSpace($trimOutput)) { 'Success (exit code 0)' } else { $trimOutput }
        Write-Host "  [OK] $trimResult"
    } catch {
        $trimResult = $_.Exception.Message
        $maintenanceErrors += "TRIM: $trimResult"
        Write-Warning "TRIM failed: $trimResult"
    }

    Write-Host "`n[4/4] Compiling all installed packages with speed-profile. This can take several minutes..."
    $compileReport = $null
    try {
        $compileReport = Invoke-AllPackageCompilation -DeviceInfo $deviceInfo -ReportPrefix 'full-optimize-compile' -PauseTemperature $CompilePauseTemperature -AbortTemperature $CompileAbortTemperature -MaxPauseSeconds $CompileMaxPauseSeconds
        $compileResult = "$($compileReport.SuccessCount) succeeded, $($compileReport.SkippedCount) skipped, $($compileReport.FailureCount) failed, $($compileReport.NotRunCount) not run in $($compileReport.ElapsedSeconds) seconds; status=$($compileReport.Status)"
        if ($compileReport.FailureCount -gt 0) {
            $maintenanceErrors += "Compile failures: $($compileReport.FailedPackages -join ', ')"
        }
        if ($compileReport.Status -ne 'Completed') {
            $maintenanceErrors += "Compile $($compileReport.Status): $($compileReport.StopReason)"
        }
        Write-Host "  [INFO] $compileResult"
    } catch {
        $compileResult = $_.Exception.Message
        $maintenanceErrors += "Compile: $compileResult"
        Write-Warning "Full compilation failed: $compileResult"
    }

    $reportDirectory = Join-Path $PSScriptRoot 'reports'
    New-Item -ItemType Directory -Path $reportDirectory -Force | Out-Null
    $reportPath = Join-Path $reportDirectory ('full-optimize-{0}.json' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $timer.Stop()
    $report = [ordered]@{
        CreatedAt       = (Get-Date).ToString('o')
        Device          = $deviceInfo
        BackupPath      = $backupFile
        ChangedPackages = $changedPackages
        Settings        = @(Get-FullSettings)
        HtmsBucket      = Get-AdbText -AdbArguments @('shell', 'am', 'get-standby-bucket', 'com.heytap.htms')
        HtmsPostNotification = Get-AppOpMode -Package 'com.heytap.htms' -Operation 'POST_NOTIFICATION'
        BleScanPersistence = $bleScanResult
        Trim            = $trimResult
        Compile         = $compileResult
        CompileReportPath = if ($compileReport) { $compileReport.ReportPath } else { $null }
        CompileStatus   = if ($compileReport) { $compileReport.Status } else { 'Failed' }
        CompileNotRunCount = if ($compileReport) { $compileReport.NotRunCount } else { $null }
        Errors          = $maintenanceErrors
        ElapsedSeconds  = [math]::Round($timer.Elapsed.TotalSeconds, 2)
    }
    Set-Content -LiteralPath $reportPath -Value (ConvertTo-Json -InputObject $report -Depth 6) -Encoding UTF8
    Write-Host "`nFull optimization report: $reportPath"
    Write-DisplaySummary -State (Get-DisplayState)
    if ($maintenanceErrors.Count -gt 0) {
        throw 'Reversible optimization was applied, but maintenance reported errors. See the report and backup paths above.'
    }
    Write-Host 'Full optimization completed and verified. HTMS bucket was not changed.'
}

function Run-FullRestoration {
    $deviceInfo = Assert-TargetDevice
    $backupFile = Resolve-FullBackupFile -Device $deviceInfo -RequestedPath $BackupPath
    $backup = Get-Content -Raw -LiteralPath $backupFile | ConvertFrom-Json
    if ($backup.Format -ne 2) {
        throw "Unsupported full backup format in '$backupFile'."
    }
    if ($backup.Device.Serial -ne $deviceInfo.Serial -or $backup.Device.Model -ne $deviceInfo.Model) {
        throw 'The full backup belongs to a different device. Refusing to restore it.'
    }

    Restore-FullBackupData -Backup $backup
    Write-Host "Full reversible state restored and verified from: $backupFile"
    Write-Host 'Storage TRIM and AOT compilation artifacts are maintenance operations and are not undone.'
}

switch ($Mode) {
    'Audit'       { Run-Audit }
    'PowerAudit'  { Run-PowerAudit }
    'Backup'      { $path = New-GT7Backup -RequestedPath $BackupPath; Write-Host "Backup saved to: $path" }
    'Optimize'    { Run-Optimize }
    'CompileAll'  { Run-CompileAll }
    'StopCompile' { Request-CompileStop }
    'TestRefresh' { Run-RefreshTest }
    'LockRefresh' { Run-RefreshLock }
    'Restore'     { Run-Restore }
    'FullOptimize' { Run-FullOptimization }
    'FullRestore'  { Run-FullRestoration }
}
