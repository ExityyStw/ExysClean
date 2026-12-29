param(
    [string]$Action,
    [switch]$SysMain,
    [switch]$PowerPlan,
    [switch]$Copilot
)

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'
$script:ExysTestStatePath = $null

function Get-ExysStatePath {
    if ($script:ExysTestStatePath) {
        return $script:ExysTestStatePath
    }

    if (-not $env:ProgramData) {
        throw 'ProgramData is not defined.'
    }
    return (Join-Path (Join-Path $env:ProgramData 'ExysClean') 'settings-state.json')
}

function Get-ExysCurrentSid {
    return [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
}

function ConvertTo-ExysPlainData {
    param([AllowNull()]$Value)

    if ($null -eq $Value) {
        return $null
    }
    if ($Value -is [System.Collections.IDictionary]) {
        $copy = @{}
        foreach ($key in $Value.Keys) {
            $copy[$key] = ConvertTo-ExysPlainData $Value[$key]
        }
        return $copy
    }
    if ($Value -is [System.Management.Automation.PSCustomObject]) {
        $copy = @{}
        foreach ($property in $Value.PSObject.Properties) {
            $copy[$property.Name] = ConvertTo-ExysPlainData $property.Value
        }
        return $copy
    }
    if ($Value -is [Array]) {
        $copy = @()
        foreach ($item in $Value) {
            $copy += ,(ConvertTo-ExysPlainData $item)
        }
        return ,$copy
    }
    return $Value
}

function Test-ExysRequiredFields {
    param(
        [System.Collections.IDictionary]$Object,
        [string[]]$Fields
    )

    foreach ($field in $Fields) {
        if (-not $Object.Contains($field)) {
            return $false
        }
    }
    return $true
}

function Test-ExysRegistryValueData {
    param(
        [string]$Kind,
        [AllowNull()]$Data
    )

    switch ($Kind) {
        'String' { return ($Data -is [string]) }
        'ExpandString' { return ($Data -is [string]) }
        'DWord' {
            return (($Data -is [int] -or $Data -is [long]) -and
                [long]$Data -ge [int]::MinValue -and [long]$Data -le [int]::MaxValue)
        }
        'QWord' { return ($Data -is [int] -or $Data -is [long]) }
        'Binary' {
            if ($Data -isnot [Array]) { return $false }
            foreach ($byte in $Data) {
                if (($byte -isnot [byte] -and $byte -isnot [int] -and $byte -isnot [long]) -or
                    [long]$byte -lt 0 -or [long]$byte -gt 255) {
                    return $false
                }
            }
            return $true
        }
        'None' {
            if ($Data -isnot [Array]) { return $false }
            foreach ($byte in $Data) {
                if (($byte -isnot [byte] -and $byte -isnot [int] -and $byte -isnot [long]) -or
                    [long]$byte -lt 0 -or [long]$byte -gt 255) {
                    return $false
                }
            }
            return $true
        }
        'MultiString' {
            if ($Data -isnot [Array]) { return $false }
            foreach ($value in $Data) {
                if ($value -isnot [string]) { return $false }
            }
            return $true
        }
        default { return $false }
    }
}

function Test-ExysStateStructure {
    param([System.Collections.IDictionary]$State)

    if (-not (Test-ExysRequiredFields $State @('SchemaVersion', 'OwnerSid', 'CreatedUtc', 'Items'))) {
        return $false
    }
    if ($State.SchemaVersion -ne 1 -or $State.OwnerSid -notmatch '^S-\d-(\d+-)+\d+$' -or
        $State.CreatedUtc -isnot [string]) {
        return $false
    }
    try {
        [void][Security.Principal.SecurityIdentifier]::new([string]$State.OwnerSid)
        $createdUtc = [DateTime]::MinValue
        if (-not [DateTime]::TryParse(
            [string]$State.CreatedUtc,
            [Globalization.CultureInfo]::InvariantCulture,
            [Globalization.DateTimeStyles]::RoundtripKind,
            [ref]$createdUtc
        )) {
            return $false
        }
    }
    catch {
        return $false
    }
    if ($State.Items -isnot [System.Collections.IDictionary]) {
        return $false
    }

    $allowedItems = @('SysMain', 'PowerPlan', 'CopilotHKCU', 'CopilotHKLM')
    foreach ($name in $State.Items.Keys) {
        if ($name -notin $allowedItems) {
            return $false
        }
        $entry = $State.Items[$name]
        if ($entry -isnot [System.Collections.IDictionary] -or
            -not (Test-ExysRequiredFields $entry @('Original', 'Expected', 'Status'))) {
            return $false
        }
        if ($entry.Status -notin @('Pending', 'Applied', 'Partial')) {
            return $false
        }

        if ($name -eq 'SysMain') {
            foreach ($snapshot in @($entry.Original, $entry.Expected)) {
                if ($snapshot -isnot [System.Collections.IDictionary] -or
                    -not (Test-ExysRequiredFields $snapshot @('StartValue', 'StartKind', 'DelayedAutoStart', 'Running'))) {
                    return $false
                }
                if ($snapshot.StartValue -notin @(0, 1, 2, 3, 4) -or
                    $snapshot.StartKind -notin @('DWord', 'QWord') -or
                    $snapshot.Running -isnot [bool] -or
                    $snapshot.DelayedAutoStart -isnot [System.Collections.IDictionary] -or
                    -not (Test-ExysRequiredFields $snapshot.DelayedAutoStart @('Exists', 'Kind', 'Data')) -or
                    $snapshot.DelayedAutoStart.Exists -isnot [bool]) {
                    return $false
                }
                if ($snapshot.DelayedAutoStart.Exists) {
                    $delayed = $snapshot.DelayedAutoStart
                    if (-not (Test-ExysRegistryValueData -Kind ([string]$delayed.Kind) -Data $delayed.Data)) {
                        return $false
                    }
                }
                elseif ($snapshot.DelayedAutoStart.Kind -ne '' -or $null -ne $snapshot.DelayedAutoStart.Data) {
                    return $false
                }
            }
        }
        elseif ($name -eq 'PowerPlan') {
            $guidPattern = '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$'
            if ($entry.Original -notmatch $guidPattern -or
                $entry.Expected -notmatch $guidPattern -or
                -not (Test-ExysRequiredFields $entry @('CreatedGuid'))) {
                return $false
            }
            if ($entry.CreatedGuid -and
                ($entry.CreatedGuid -notmatch $guidPattern -or $entry.CreatedGuid -ne $entry.Expected)) {
                return $false
            }
        }
        else {
            foreach ($snapshot in @($entry.Original, $entry.Expected)) {
                if ($snapshot -isnot [System.Collections.IDictionary] -or
                    -not (Test-ExysRequiredFields $snapshot @('KeyExists', 'ValueExists', 'Kind', 'Data')) -or
                    $snapshot.KeyExists -isnot [bool] -or
                    $snapshot.ValueExists -isnot [bool]) {
                    return $false
                }
                if ($snapshot.ValueExists -and $snapshot.Kind -notin @('String', 'ExpandString', 'Binary', 'DWord', 'MultiString', 'QWord', 'None')) {
                    return $false
                }
                if ($snapshot.ValueExists -and
                    (-not $snapshot.KeyExists -or
                        -not (Test-ExysRegistryValueData -Kind ([string]$snapshot.Kind) -Data $snapshot.Data))) {
                    return $false
                }
                if (-not $snapshot.ValueExists -and
                    ($snapshot.Kind -ne '' -or $null -ne $snapshot.Data)) {
                    return $false
                }
            }
        }
    }
    return $true
}

function New-ExysStateDirectoryAcl {
    param([string]$Path)

    $systemSid = New-Object Security.Principal.SecurityIdentifier('S-1-5-18')
    $adminsSid = New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')
    $inheritance = [Security.AccessControl.InheritanceFlags]::ContainerInherit -bor
        [Security.AccessControl.InheritanceFlags]::ObjectInherit
    $acl = New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true, $false)
    $acl.SetOwner($adminsSid)
    foreach ($sid in @($systemSid, $adminsSid)) {
        $rule = [Security.AccessControl.FileSystemAccessRule]::new(
            $sid,
            [Security.AccessControl.FileSystemRights]::FullControl,
            $inheritance,
            [Security.AccessControl.PropagationFlags]::None,
            [Security.AccessControl.AccessControlType]::Allow
        )
        [void]$acl.AddAccessRule($rule)
    }
    return $acl
}

function Ensure-ExysStateDirectory {
    param([string]$Path)

    $directory = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
        $acl = New-ExysStateDirectoryAcl $directory
        [void][IO.Directory]::CreateDirectory($directory, $acl)
    }

    $attributes = [IO.File]::GetAttributes($directory)
    if (($attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'The state directory is a reparse point.'
    }

    $acl = Get-Acl -LiteralPath $directory
    if (-not $acl.AreAccessRulesProtected) {
        throw 'The state directory inherits permissions and is not protected.'
    }
    $adminSid = 'S-1-5-32-544'
    $systemSid = 'S-1-5-18'
    $seen = @{}
    foreach ($rule in $acl.GetAccessRules($true, $false, [Security.Principal.SecurityIdentifier])) {
        $sid = $rule.IdentityReference.Value
        if ($rule.AccessControlType -ne [Security.AccessControl.AccessControlType]::Allow -or
            $sid -notin @($adminSid, $systemSid) -or
            $rule.FileSystemRights -ne [Security.AccessControl.FileSystemRights]::FullControl) {
            throw 'The state directory permissions do not match the required restricted ACL.'
        }
        $seen[$sid] = $true
    }
    if (-not $seen.ContainsKey($adminSid) -or -not $seen.ContainsKey($systemSid)) {
        throw 'The state directory is missing a required administrator or SYSTEM access rule.'
    }
}

function Read-ExysState {
    param([string]$Path)

    Ensure-ExysStateDirectory $Path
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return $null
    }
    $attributes = [IO.File]::GetAttributes($Path)
    if (($attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'The state file is a reparse point.'
    }
    $json = [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8)
    $state = ConvertTo-ExysPlainData (ConvertFrom-Json -InputObject $json -ErrorAction Stop)
    if (-not (Test-ExysStateStructure $state)) {
        throw 'The saved state has an invalid structure or unsupported version.'
    }
    return $state
}

function Write-ExysState {
    param(
        [string]$Path,
        [System.Collections.IDictionary]$State,
        [switch]$CreateNew
    )

    if (-not (Test-ExysStateStructure $State)) {
        throw 'Refusing to write an invalid state structure.'
    }
    Ensure-ExysStateDirectory $Path
    $exists = Test-Path -LiteralPath $Path -PathType Leaf
    if ($CreateNew -and $exists) {
        throw 'A saved state already exists; it will not be overwritten.'
    }
    if (-not $CreateNew -and -not $exists) {
        throw 'The saved state disappeared before it could be updated.'
    }

    $temporaryPath = Join-Path (Split-Path -Parent $Path) ([IO.Path]::GetRandomFileName())
    $backupPath = Join-Path (Split-Path -Parent $Path) ([IO.Path]::GetRandomFileName())
    $stream = $null
    try {
        $json = ConvertTo-Json -InputObject $State -Depth 12
        $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes($json)
        $stream = New-Object IO.FileStream(
            $temporaryPath,
            [IO.FileMode]::CreateNew,
            [IO.FileAccess]::Write,
            [IO.FileShare]::None
        )
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush($true)
        $stream.Dispose()
        $stream = $null

        if ($exists) {
            [IO.File]::Replace($temporaryPath, $Path, $backupPath)
            [IO.File]::Delete($backupPath)
        }
        else {
            [IO.File]::Move($temporaryPath, $Path)
        }
    }
    finally {
        if ($stream) {
            $stream.Dispose()
        }
        if (Test-Path -LiteralPath $temporaryPath) {
            Remove-Item -LiteralPath $temporaryPath -ErrorAction SilentlyContinue
        }
        if (Test-Path -LiteralPath $backupPath) {
            Remove-Item -LiteralPath $backupPath -ErrorAction SilentlyContinue
        }
    }
}

function Remove-ExysState {
    param([string]$Path)

    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        Remove-Item -LiteralPath $Path -ErrorAction Stop
    }
}

function Get-ExysRegistryView {
    if ([Environment]::Is64BitOperatingSystem) {
        return [Microsoft.Win32.RegistryView]::Registry64
    }
    return [Microsoft.Win32.RegistryView]::Default
}

function Get-ExysRegistrySnapshot {
    param([ValidateSet('HKCU', 'HKLM')][string]$Hive)

    $hiveEnum = if ($Hive -eq 'HKCU') {
        [Microsoft.Win32.RegistryHive]::CurrentUser
    }
    else {
        [Microsoft.Win32.RegistryHive]::LocalMachine
    }
    $subKeyPath = 'Software\Policies\Microsoft\Windows\WindowsCopilot'
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey($hiveEnum, (Get-ExysRegistryView))
    try {
        $key = $base.OpenSubKey($subKeyPath, $false)
        if (-not $key) {
            return @{ KeyExists = $false; ValueExists = $false; Kind = ''; Data = $null }
        }
        try {
            $valueName = 'TurnOffWindowsCopilot'
            if ($key.GetValueNames() -notcontains $valueName) {
                return @{ KeyExists = $true; ValueExists = $false; Kind = ''; Data = $null }
            }
            $kind = $key.GetValueKind($valueName).ToString()
            $data = $key.GetValue(
                $valueName,
                $null,
                [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames
            )
            return @{ KeyExists = $true; ValueExists = $true; Kind = $kind; Data = $data }
        }
        finally {
            $key.Dispose()
        }
    }
    finally {
        $base.Dispose()
    }
}

function ConvertTo-ExysRegistryData {
    param(
        [string]$Kind,
        [AllowNull()]$Data
    )

    switch ($Kind) {
        'Binary' { return ,([byte[]]@($Data | ForEach-Object { [byte]$_ })) }
        'None' { return ,([byte[]]@($Data | ForEach-Object { [byte]$_ })) }
        'DWord' { return [int]$Data }
        'QWord' { return [long]$Data }
        'MultiString' { return ,([string[]]@($Data | ForEach-Object { [string]$_ })) }
        'ExpandString' { return [string]$Data }
        'String' { return [string]$Data }
        default { throw "Unsupported registry value kind: $Kind" }
    }
}

function Set-ExysRegistrySnapshot {
    param(
        [ValidateSet('HKCU', 'HKLM')][string]$Hive,
        [System.Collections.IDictionary]$Snapshot
    )

    $hiveEnum = if ($Hive -eq 'HKCU') {
        [Microsoft.Win32.RegistryHive]::CurrentUser
    }
    else {
        [Microsoft.Win32.RegistryHive]::LocalMachine
    }
    $subKeyPath = 'Software\Policies\Microsoft\Windows\WindowsCopilot'
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey($hiveEnum, (Get-ExysRegistryView))
    try {
        $key = $base.OpenSubKey($subKeyPath, $true)
        if ($Snapshot.ValueExists) {
            if (-not $key) {
                $key = $base.CreateSubKey($subKeyPath)
            }
            try {
                $kind = [Enum]::Parse(
                    [Microsoft.Win32.RegistryValueKind],
                    [string]$Snapshot.Kind
                )
                $data = ConvertTo-ExysRegistryData ([string]$Snapshot.Kind) $Snapshot.Data
                $key.SetValue('TurnOffWindowsCopilot', $data, $kind)
            }
            finally {
                $key.Dispose()
            }
        }
        elseif ($key) {
            try {
                $key.DeleteValue('TurnOffWindowsCopilot', $false)
            }
            finally {
                $key.Dispose()
            }
        }

        if (-not $Snapshot.KeyExists) {
            $emptyKey = $base.OpenSubKey($subKeyPath, $false)
            if ($emptyKey) {
                try {
                    if ($emptyKey.ValueCount -eq 0 -and $emptyKey.SubKeyCount -eq 0) {
                        $base.DeleteSubKey($subKeyPath, $false)
                    }
                }
                finally {
                    $emptyKey.Dispose()
                }
            }
        }
    }
    finally {
        $base.Dispose()
    }
}

function Get-ExysSysMainSnapshot {
    $service = Get-Service -Name 'SysMain' -ErrorAction Stop
    $serviceKey = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey(
        'SYSTEM\CurrentControlSet\Services\SysMain',
        $false
    )
    if (-not $serviceKey) {
        throw 'SysMain service configuration was not found.'
    }
    try {
        $startKind = $serviceKey.GetValueKind('Start').ToString()
        $startValue = [int]$serviceKey.GetValue('Start')
        $delayedExists = $serviceKey.GetValueNames() -contains 'DelayedAutoStart'
        if ($delayedExists) {
            $delayedKind = $serviceKey.GetValueKind('DelayedAutoStart').ToString()
            $delayedData = $serviceKey.GetValue('DelayedAutoStart')
        }
        else {
            $delayedKind = ''
            $delayedData = $null
        }
    }
    finally {
        $serviceKey.Dispose()
    }
    return @{
        StartValue = $startValue
        StartKind = $startKind
        DelayedAutoStart = @{
            Exists = [bool]$delayedExists
            Kind = $delayedKind
            Data = $delayedData
        }
        Running = ($service.Status -eq [System.ServiceProcess.ServiceControllerStatus]::Running)
    }
}

function Get-ExysPowerCommand {
    $path = Join-Path $env:SystemRoot 'System32\powercfg.exe'
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw 'powercfg.exe is not available.'
    }
    return $path
}

function Get-ExysPowerPlanList {
    $output = & (Get-ExysPowerCommand) -list 2>&1
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        throw "powercfg -list failed with exit code $code."
    }
    return @($output)
}

function Get-ExysActivePowerPlan {
    $output = & (Get-ExysPowerCommand) -getactivescheme 2>&1
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        throw "powercfg -getactivescheme failed with exit code $code."
    }
    $match = [regex]::Match(($output -join "`n"), '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')
    if (-not $match.Success) {
        throw 'The active power plan GUID could not be parsed.'
    }
    return $match.Value.ToLowerInvariant()
}

function Find-ExysPowerPlanTarget {
    $lines = Get-ExysPowerPlanList
    $knownGuid = 'e9a42b02-d5df-448d-aa00-03f14749eb61'
    foreach ($line in $lines) {
        if ($line -match [regex]::Escape($knownGuid)) {
            return @{ Guid = $knownGuid; CreatedGuid = '' }
        }
    }
    foreach ($line in $lines) {
        if ($line -match '(?i)Ultimate Performance|Desempenho Máximo|Desempenho Maximo') {
            $match = [regex]::Match($line, '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')
            if ($match.Success) {
                return @{ Guid = $match.Value.ToLowerInvariant(); CreatedGuid = '' }
            }
        }
    }
    $createdGuid = ([guid]::NewGuid()).ToString()
    return @{ Guid = $createdGuid; CreatedGuid = $createdGuid }
}

function New-ExysPowerPlan {
    param([string]$Guid)

    $powerPath = Get-ExysPowerCommand
    & $powerPath -duplicatescheme 'e9a42b02-d5df-448d-aa00-03f14749eb61' $Guid 2>&1 | Out-Null
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        throw "powercfg could not create the energy plan ($code)."
    }
    $knownPlans = (Get-ExysPowerPlanList) -join "`n"
    if ($knownPlans -notmatch [regex]::Escape($Guid)) {
        throw 'The newly created energy plan could not be verified.'
    }
}

function Set-ExysActivePowerPlan {
    param([string]$Guid)

    $powerPath = Get-ExysPowerCommand
    & $powerPath -setactive $Guid 2>&1 | Out-Null
    $code = $LASTEXITCODE
    if ($code -ne 0 -or (Get-ExysActivePowerPlan) -ne $Guid) {
        throw 'The requested energy plan could not be confirmed as active.'
    }
}

function Remove-ExysCreatedPowerPlan {
    param([string]$Guid)

    $powerPath = Get-ExysPowerCommand
    & $powerPath -delete $Guid 2>&1 | Out-Null
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        throw 'The ExysClean-created plan could not be removed after restoring the original.'
    }
    $plans = (Get-ExysPowerPlanList) -join "`n"
    if ($plans -match [regex]::Escape($Guid)) {
        throw 'The ExysClean-created plan still exists after the delete request.'
    }
}

function Get-ExysSnapshot {
    param([string]$Name)

    switch ($Name) {
        'SysMain' { return (Get-ExysSysMainSnapshot) }
        'PowerPlan' { return (Get-ExysActivePowerPlan) }
        'CopilotHKCU' { return (Get-ExysRegistrySnapshot 'HKCU') }
        'CopilotHKLM' { return (Get-ExysRegistrySnapshot 'HKLM') }
        default { throw "Unknown setting: $Name" }
    }
}

function Test-ExysDataEqual {
    param($Left, $Right)

    if ($null -eq $Left -or $null -eq $Right) {
        return ($null -eq $Left -and $null -eq $Right)
    }
    if ($Left -is [System.Collections.IDictionary] -and $Right -is [System.Collections.IDictionary]) {
        if ($Left.Count -ne $Right.Count) {
            return $false
        }
        foreach ($key in $Left.Keys) {
            if (-not $Right.Contains($key) -or -not (Test-ExysDataEqual $Left[$key] $Right[$key])) {
                return $false
            }
        }
        return $true
    }
    if ($Left -is [Array] -and $Right -is [Array]) {
        if ($Left.Length -ne $Right.Length) {
            return $false
        }
        for ($index = 0; $index -lt $Left.Length; $index++) {
            if (-not (Test-ExysDataEqual $Left[$index] $Right[$index])) {
                return $false
            }
        }
        return $true
    }
    return ([string]$Left -ceq [string]$Right)
}

function Set-ExysServiceStartType {
    param([int]$StartValue)

    $startTypes = @{ 0 = 'boot'; 1 = 'system'; 2 = 'auto'; 3 = 'demand'; 4 = 'disabled' }
    if (-not $startTypes.ContainsKey($StartValue)) {
        throw "Unsupported SysMain start type: $StartValue"
    }
    $scPath = Join-Path $env:SystemRoot 'System32\sc.exe'
    & $scPath config SysMain start= $startTypes[$StartValue] 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "sc.exe could not set the SysMain start type ($LASTEXITCODE)."
    }
}

function Set-ExysDelayedStart {
    param([System.Collections.IDictionary]$Snapshot)

    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey(
        'SYSTEM\CurrentControlSet\Services\SysMain',
        $true
    )
    if (-not $key) {
        throw 'SysMain service configuration could not be opened for writing.'
    }
    try {
        if ($Snapshot.Exists) {
            $kind = [Enum]::Parse(
                [Microsoft.Win32.RegistryValueKind],
                [string]$Snapshot.Kind
            )
            $data = ConvertTo-ExysRegistryData ([string]$Snapshot.Kind) $Snapshot.Data
            $key.SetValue('DelayedAutoStart', $data, $kind)
        }
        else {
            $key.DeleteValue('DelayedAutoStart', $false)
        }
    }
    finally {
        $key.Dispose()
    }
}

function Set-ExysSetting {
    param(
        [string]$Name,
        [System.Collections.IDictionary]$Entry,
        [System.Collections.IDictionary]$State,
        [string]$Path
    )

    switch ($Name) {
        'SysMain' {
            $service = Get-Service -Name 'SysMain' -ErrorAction Stop
            if ($service.Status -eq [System.ServiceProcess.ServiceControllerStatus]::Running) {
                $activeDependents = @($service.DependentServices | Where-Object {
                    $_.Status -eq [System.ServiceProcess.ServiceControllerStatus]::Running
                })
                if ($activeDependents.Count -gt 0) {
                    $names = ($activeDependents | ForEach-Object { $_.Name }) -join ', '
                    throw "SysMain has running dependent services ($names); it was not stopped."
                }
                Stop-Service -Name 'SysMain' -ErrorAction Stop
                $service = Get-Service -Name 'SysMain' -ErrorAction Stop
                if ($service.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Stopped) {
                    throw 'SysMain did not reach the stopped state.'
                }
            }
            Set-ExysServiceStartType 4
            $current = Get-ExysSysMainSnapshot
            if ($current.StartValue -ne 4 -or $current.Running) {
                throw 'The disabled SysMain state could not be confirmed.'
            }
        }
        'PowerPlan' {
            if ($Entry.CreatedGuid) {
                New-ExysPowerPlan $Entry.CreatedGuid
            }
            Set-ExysActivePowerPlan $Entry.Expected
        }
        { $_ -in @('CopilotHKCU', 'CopilotHKLM') } {
            $hive = if ($Name -eq 'CopilotHKCU') { 'HKCU' } else { 'HKLM' }
            Set-ExysRegistrySnapshot $hive @{
                KeyExists = $true
                ValueExists = $true
                Kind = 'DWord'
                Data = 1
            }
            $current = Get-ExysRegistrySnapshot $hive
            if (-not $current.ValueExists -or $current.Kind -ne 'DWord' -or [int]$current.Data -ne 1) {
                throw "$hive Copilot policy could not be confirmed."
            }
        }
    }
}

function Restore-ExysSetting {
    param(
        [string]$Name,
        [System.Collections.IDictionary]$Entry,
        [switch]$Rollback
    )

    $current = Get-ExysSnapshot $Name
    if ($Name -eq 'SysMain') {
        foreach ($field in @('StartValue', 'StartKind', 'DelayedAutoStart', 'Running')) {
            $matchesOriginal = Test-ExysDataEqual $current[$field] $Entry.Original[$field]
            $matchesExpected = Test-ExysDataEqual $current[$field] $Entry.Expected[$field]
            $isRestoreIntermediate = (
                $field -eq 'StartValue' -and
                $Entry.Original.Running -and
                [int]$Entry.Original.StartValue -eq 4 -and
                [int]$current.StartValue -eq 3
            )
            if (-not $Rollback -and -not $matchesOriginal -and -not $matchesExpected -and -not $isRestoreIntermediate) {
                throw "SysMain $field changed independently; it was left untouched."
            }
        }
        if (Test-ExysDataEqual $current $Entry.Original) {
            return
        }

        if ($Entry.Original.Running -and -not $current.Running) {
            if (-not (Test-ExysDataEqual $current.DelayedAutoStart $Entry.Original.DelayedAutoStart)) {
                Set-ExysDelayedStart $Entry.Original.DelayedAutoStart
            }
            if ([int]$Entry.Original.StartValue -eq 4) {
                if ([int]$current.StartValue -ne 3) {
                    Set-ExysServiceStartType 3
                }
                Start-Service -Name 'SysMain' -ErrorAction Stop
                Set-ExysServiceStartType 4
            }
            else {
                if ($current.StartValue -ne $Entry.Original.StartValue) {
                    Set-ExysServiceStartType ([int]$Entry.Original.StartValue)
                }
                Start-Service -Name 'SysMain' -ErrorAction Stop
            }
        }
        elseif (-not $Entry.Original.Running -and $current.Running) {
            Stop-Service -Name 'SysMain' -ErrorAction Stop
            if ($current.StartValue -ne $Entry.Original.StartValue) {
                Set-ExysServiceStartType ([int]$Entry.Original.StartValue)
            }
            if (-not (Test-ExysDataEqual $current.DelayedAutoStart $Entry.Original.DelayedAutoStart)) {
                Set-ExysDelayedStart $Entry.Original.DelayedAutoStart
            }
        }
        else {
            if ($current.StartValue -ne $Entry.Original.StartValue) {
                Set-ExysServiceStartType ([int]$Entry.Original.StartValue)
            }
            if (-not (Test-ExysDataEqual $current.DelayedAutoStart $Entry.Original.DelayedAutoStart)) {
                Set-ExysDelayedStart $Entry.Original.DelayedAutoStart
            }
        }
        if (-not (Test-ExysDataEqual (Get-ExysSysMainSnapshot) $Entry.Original)) {
            throw 'The original SysMain configuration was not confirmed after restoration.'
        }
        return
    }

    if ($Name -eq 'PowerPlan') {
        if ($current -ne $Entry.Original -and -not $Rollback -and $current -ne $Entry.Expected) {
            throw 'The active energy plan changed independently; it was left untouched.'
        }
        if ($Entry.Original -and $current -ne $Entry.Original) {
            Set-ExysActivePowerPlan $Entry.Original
        }
        if ($Entry.CreatedGuid) {
            $nowActive = Get-ExysActivePowerPlan
            if ($nowActive -eq $Entry.CreatedGuid) {
                throw 'The ExysClean-created plan is still active and will not be deleted.'
            }
            $plans = (Get-ExysPowerPlanList) -join "`n"
            if ($plans -match [regex]::Escape($Entry.CreatedGuid)) {
                Remove-ExysCreatedPowerPlan $Entry.CreatedGuid
            }
        }
        return
    }

    if (Test-ExysDataEqual $current $Entry.Original) {
        return
    }
    if (-not $Rollback -and -not (Test-ExysDataEqual $current $Entry.Expected)) {
        throw 'The setting changed independently after ExysClean applied it; it was left untouched.'
    }

    switch ($Name) {
        { $_ -in @('CopilotHKCU', 'CopilotHKLM') } {
            $hive = if ($Name -eq 'CopilotHKCU') { 'HKCU' } else { 'HKLM' }
            Set-ExysRegistrySnapshot $hive $Entry.Original
            if (-not (Test-ExysDataEqual (Get-ExysRegistrySnapshot $hive) $Entry.Original)) {
                throw "The original $hive Copilot policy was not confirmed."
            }
        }
    }
}

function New-ExysState {
    param([string]$Sid)

    return @{
        SchemaVersion = 1
        OwnerSid = $Sid
        CreatedUtc = [DateTime]::UtcNow.ToString('o')
        Items = @{}
    }
}

function Get-ExysNewEntry {
    param([string]$Name)

    switch ($Name) {
        'SysMain' {
            $original = Get-ExysSysMainSnapshot
            $expected = @{
                StartValue = 4
                StartKind = $original.StartKind
                DelayedAutoStart = $original.DelayedAutoStart
                Running = $false
            }
            return @{ Original = $original; Expected = $expected; Status = 'Pending' }
        }
        'PowerPlan' {
            $original = Get-ExysActivePowerPlan
            $target = Find-ExysPowerPlanTarget
            return @{
                Original = $original
                Expected = $target.Guid
                CreatedGuid = $target.CreatedGuid
                Status = 'Pending'
            }
        }
        'CopilotHKCU' {
            return @{
                Original = (Get-ExysRegistrySnapshot 'HKCU')
                Expected = @{ KeyExists = $true; ValueExists = $true; Kind = 'DWord'; Data = 1 }
                Status = 'Pending'
            }
        }
        'CopilotHKLM' {
            return @{
                Original = (Get-ExysRegistrySnapshot 'HKLM')
                Expected = @{ KeyExists = $true; ValueExists = $true; Kind = 'DWord'; Data = 1 }
                Status = 'Pending'
            }
        }
        default { throw "Unknown setting: $Name" }
    }
}

function Invoke-ExysApply {
    param([string[]]$Names)

    $selected = @($Names | Select-Object -Unique)
    if ($selected.Count -eq 0) {
        Write-Host '[IGNORADO] Nenhuma configuracao foi selecionada.'
        return 0
    }
    foreach ($name in $selected) {
        if ($name -notin @('SysMain', 'PowerPlan', 'CopilotHKCU', 'CopilotHKLM')) {
            Write-Host "[FALHA] Configuracao desconhecida: $name."
            return 4
        }
    }

    $path = Get-ExysStatePath
    $sid = Get-ExysCurrentSid
    try {
        $state = Read-ExysState $path
        if ($state -and $state.OwnerSid -ne $sid) {
            Write-Host '[FALHA] O backup pertence a outra conta do Windows.'
            return 4
        }
        if (-not $state) {
            $state = New-ExysState $sid
        }
        foreach ($name in $selected) {
            if ($state.Items.ContainsKey($name)) {
                Write-Host "[IGNORADO] $name ja possui um backup pendente; restaure-o antes de aplicar novamente."
                return 2
            }
        }
        foreach ($name in $selected) {
            $state.Items[$name] = Get-ExysNewEntry $name
        }
        Write-ExysState -Path $path -State $state -CreateNew:(-not (Test-Path -LiteralPath $path -PathType Leaf))
    }
    catch {
        Write-Host "[FALHA] O backup seguro nao foi criado; nenhuma configuracao foi alterada. $($_.Exception.Message)"
        return 4
    }

    try {
        foreach ($name in $selected) {
            $entry = $state.Items[$name]
            Set-ExysSetting -Name $name -Entry $entry -State $state -Path $path
            if ($name -eq 'PowerPlan') {
                $activePlan = Get-ExysActivePowerPlan
                $entry.Expected = $activePlan
            }
            else {
                $entry.Expected = Get-ExysSnapshot $name
            }
            $entry.Status = 'Applied'
            Write-ExysState -Path $path -State $state
            Write-Host "[OK] $name aplicado e confirmado."
        }
        return 0
    }
    catch {
        $reason = $_.Exception.Message
        Write-Host "[FALHA] A aplicacao foi interrompida: $reason"
        $rollbackFailed = $false
        foreach ($name in @($selected)[($selected.Count - 1)..0]) {
            if (-not $state.Items.ContainsKey($name)) {
                continue
            }
            $entry = $state.Items[$name]
            try {
                $current = Get-ExysSnapshot $name
                if ($name -eq 'PowerPlan') {
                    $entry.Expected = [string]$current
                }
                else {
                    $entry.Expected = $current
                }
                $entry.Status = 'Partial'
                Write-ExysState -Path $path -State $state
                Restore-ExysSetting -Name $name -Entry $entry -Rollback
                $state.Items.Remove($name)
                Write-ExysState -Path $path -State $state
                Write-Host "[OK] Rollback de $name confirmado."
            }
            catch {
                $rollbackFailed = $true
                Write-Host "[PARCIAL] Rollback de $name falhou; o backup foi preservado. $($_.Exception.Message)"
            }
        }
        if ($state.Items.Count -eq 0) {
            try {
                Remove-ExysState $path
            }
            catch {
                $rollbackFailed = $true
                Write-Host '[FALHA] Nao foi possivel remover um backup sem alteracoes.'
            }
        }
        elseif ($rollbackFailed) {
            try {
                Write-ExysState -Path $path -State $state
            }
            catch {
                Write-Host '[FALHA] O estado de rollback nao pode ser atualizado; o backup anterior permanece.'
            }
        }
        if ($rollbackFailed) {
            return 3
        }
        return 2
    }
}

function Invoke-ExysRestore {
    $path = Get-ExysStatePath
    try {
        $state = Read-ExysState $path
    }
    catch {
        Write-Host "[FALHA] O backup esta invalido ou inacessivel; nenhuma configuracao foi restaurada. $($_.Exception.Message)"
        return 4
    }
    if (-not $state) {
        Write-Host '[IGNORADO] Nenhum backup de configuracoes foi encontrado.'
        return 4
    }
    if ($state.OwnerSid -ne (Get-ExysCurrentSid)) {
        Write-Host '[FALHA] O backup pertence a outra conta do Windows; nenhuma configuracao foi restaurada.'
        return 4
    }

    $partial = $false
    foreach ($name in @($state.Items.Keys)) {
        try {
            Restore-ExysSetting -Name $name -Entry $state.Items[$name]
        }
        catch {
            $partial = $true
            $state.Items[$name].Status = 'Partial'
            Write-Host "[PARCIAL] $name nao foi restaurado; o backup foi mantido. $($_.Exception.Message)"
            continue
        }
        $state.Items.Remove($name)
        try {
            Write-ExysState -Path $path -State $state
            Write-Host "[OK] $name restaurado e confirmado."
        }
        catch {
            Write-Host "[FALHA] $name foi restaurado, mas o backup nao pode ser atualizado; o arquivo anterior foi mantido."
            return 4
        }
    }

    if ($state.Items.Count -eq 0) {
        try {
            Remove-ExysState $path
            Write-Host '[OK] Todas as configuracoes registradas foram restauradas; o backup foi removido.'
            return 0
        }
        catch {
            Write-Host '[FALHA] As configuracoes foram restauradas, mas o backup nao pode ser removido.'
            return 4
        }
    }
    try {
        Write-ExysState -Path $path -State $state
    }
    catch {
        Write-Host '[FALHA] O backup com itens pendentes nao pode ser atualizado.'
        return 4
    }
    return 3
}

function Invoke-ExysDescribeState {
    $path = Get-ExysStatePath
    try {
        $state = Read-ExysState $path
    }
    catch {
        Write-Host "[FALHA] O backup esta invalido ou inacessivel. $($_.Exception.Message)"
        return 4
    }
    if (-not $state) {
        Write-Host '[IGNORADO] Nenhum backup de configuracoes foi encontrado.'
        return 4
    }
    if ($state.OwnerSid -ne (Get-ExysCurrentSid)) {
        Write-Host '[FALHA] O backup pertence a outra conta do Windows.'
        return 4
    }
    Write-Host 'Configuracoes registradas para restauracao:'
    foreach ($name in $state.Items.Keys) {
        Write-Host " - $name ($($state.Items[$name].Status))"
    }
    return 0
}

function Invoke-ExysClearRecycleBin {
    if (-not (Test-ExysRecycleBinCommand)) {
        Write-Host '[FALHA] Clear-RecycleBin nao esta disponivel; nenhuma pasta foi removida como alternativa.'
        return 2
    }
    $drives = @(Get-ExysRecycleBinDrives)
    if ($drives.Count -eq 0) {
        Write-Host '[IGNORADO] Nenhuma unidade local pronta foi encontrada.'
        return 2
    }

    $sid = Get-ExysCurrentSid
    $failures = 0
    foreach ($drive in $drives) {
        $letter = $drive.Name.Substring(0, 1)
        try {
            Clear-ExysRecycleBinDrive $letter
            if (-not (Test-ExysRecycleBinEmpty $drive $sid)) {
                $failures++
                Write-Host "[PARCIAL] A Lixeira da unidade $letter`: ainda contem itens."
                continue
            }
            Write-Host "[OK] Lixeira da unidade $letter`: esvaziada para a conta atual."
        }
        catch {
            $failures++
            Write-Host "[FALHA] A Lixeira da unidade $letter`: nao foi confirmada. $($_.Exception.Message)"
        }
    }
    if ($failures -gt 0) {
        return 3
    }
    return 0
}

function Test-ExysRecycleBinCommand {
    return [bool](Get-Command -Name 'Clear-RecycleBin' -ErrorAction SilentlyContinue)
}

function Get-ExysRecycleBinDrives {
    return @([IO.DriveInfo]::GetDrives() | Where-Object {
        $_.IsReady -and $_.DriveType -in @([IO.DriveType]::Fixed, [IO.DriveType]::Removable)
    })
}

function Clear-ExysRecycleBinDrive {
    param([string]$DriveLetter)

    Clear-RecycleBin -DriveLetter $DriveLetter -Force -ErrorAction Stop
}

function Test-ExysRecycleBinEmpty {
    param(
        $Drive,
        [string]$Sid
    )

    $bin = Join-Path (Join-Path $Drive.Name '$Recycle.Bin') $Sid
    if (-not (Test-Path -LiteralPath $bin -PathType Container)) {
        return $true
    }
    return (@(Get-ChildItem -LiteralPath $bin -Force -ErrorAction Stop).Count -eq 0)
}

function Get-ExysUpdateCachePath {
    if (-not $env:WINDIR) {
        throw 'WINDIR is not defined.'
    }
    return (Join-Path $env:WINDIR 'SoftwareDistribution\Download')
}

function Get-ExysUpdateCacheItems {
    param([string]$Path)

    return @(Get-ChildItem -LiteralPath $Path -Force -ErrorAction Stop)
}

function Test-ExysUpdateCacheDirectory {
    param([string]$Path)

    return [bool](Test-Path -LiteralPath $Path -PathType Container)
}

function Remove-ExysUpdateCacheItem {
    param([string]$Path)

    Remove-Item -LiteralPath $Path -Recurse -ErrorAction Stop
}

function Invoke-ExysClearUpdateCache {
    $serviceNames = @('wuauserv', 'bits', 'dosvc')
    $services = @()
    foreach ($name in $serviceNames) {
        $service = Get-Service -Name $name -ErrorAction SilentlyContinue
        if ($service) {
            $services += $service
        }
    }
    if ($services.Count -eq 0) {
        Write-Host '[IGNORADO] Nenhum servico do Windows Update foi encontrado.'
        return 2
    }

    $targetNames = @($services | ForEach-Object { $_.Name })
    $unsafeDependents = @()
    foreach ($service in $services) {
        $active = @($service.DependentServices | Where-Object {
            $_.Status -eq [System.ServiceProcess.ServiceControllerStatus]::Running
        })
        foreach ($dependent in $active) {
            $unsafeDependents += $dependent.Name
        }
    }
    if ($unsafeDependents.Count -gt 0) {
        $names = ($unsafeDependents | Sort-Object -Unique) -join ', '
        Write-Host "[IGNORADO] O cache nao foi limpo porque ha servicos dependentes ativos: $names. Nenhum servico foi interrompido."
        return 3
    }

    $initialStates = @{}
    foreach ($service in $services) {
        $initialStates[$service.Name] = ($service.Status -eq [System.ServiceProcess.ServiceControllerStatus]::Running)
    }
    $stopped = @()
    $operationFailed = $false
    foreach ($name in $serviceNames) {
        if (-not $initialStates.ContainsKey($name) -or -not $initialStates[$name]) {
            continue
        }
        try {
            Stop-Service -Name $name -ErrorAction Stop
            $current = Get-Service -Name $name -ErrorAction Stop
            if ($current.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Stopped) {
                throw 'The service did not reach the stopped state.'
            }
            $stopped += $name
        }
        catch {
            $current = Get-Service -Name $name -ErrorAction SilentlyContinue
            if ($current -and $current.Status -eq [System.ServiceProcess.ServiceControllerStatus]::Stopped) {
                $stopped += $name
            }
            $operationFailed = $true
            Write-Host "[FALHA] $name nao foi interrompido com seguranca. $($_.Exception.Message)"
            break
        }
    }

    try {
        $cachePath = Get-ExysUpdateCachePath
        if (-not $operationFailed) {
            if (-not (Test-ExysUpdateCacheDirectory $cachePath)) {
                Write-Host '[IGNORADO] O diretorio de cache do Windows Update nao existe.'
                $operationFailed = $true
            }
            else {
                $items = @(Get-ExysUpdateCacheItems $cachePath)
                foreach ($item in $items) {
                    try {
                        Remove-ExysUpdateCacheItem $item.FullName
                    }
                    catch {
                        $operationFailed = $true
                        Write-Host "[PARCIAL] Nao foi possivel remover $($item.Name). $($_.Exception.Message)"
                    }
                }
                $remaining = @(Get-ExysUpdateCacheItems $cachePath)
                if ($remaining.Count -gt 0) {
                    $operationFailed = $true
                    Write-Host "[PARCIAL] Permanecem $($remaining.Count) item(ns) no cache do Windows Update."
                }
                elseif (-not $operationFailed) {
                    Write-Host '[OK] O cache de downloads do Windows Update foi limpo e verificado.'
                }
            }
        }
    }
    catch {
        $operationFailed = $true
        Write-Host "[FALHA] O cache do Windows Update nao pode ser limpo ou verificado. $($_.Exception.Message)"
    }

    $restoreFailed = $false
    if ($stopped.Count -gt 0) {
        foreach ($name in @($stopped)[($stopped.Count - 1)..0]) {
            if (-not $initialStates[$name]) {
                continue
            }
            try {
                Start-Service -Name $name -ErrorAction Stop
                $current = Get-Service -Name $name -ErrorAction Stop
                if ($current.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Running) {
                    throw 'The service did not return to the running state.'
                }
                Write-Host "[OK] Estado ativo de $name restaurado."
            }
            catch {
                $restoreFailed = $true
                Write-Host "[FALHA] $name estava ativo e nao pode ser restaurado. $($_.Exception.Message)"
            }
        }
    }
    if ($restoreFailed) {
        return 3
    }
    if ($operationFailed) {
        return 2
    }
    return 0
}

if ($Action) {
    try {
        switch ($Action) {
            'Apply' {
                $names = @()
                if ($SysMain) { $names += 'SysMain' }
                if ($PowerPlan) { $names += 'PowerPlan' }
                if ($Copilot) { $names += 'CopilotHKCU'; $names += 'CopilotHKLM' }
                $result = Invoke-ExysApply -Names $names
            }
            'Restore' { $result = Invoke-ExysRestore }
            'Describe' { $result = Invoke-ExysDescribeState }
            'ClearRecycleBin' { $result = Invoke-ExysClearRecycleBin }
            'ClearUpdateCache' { $result = Invoke-ExysClearUpdateCache }
            default {
                Write-Host '[FALHA] Acao desconhecida.'
                $result = 4
            }
        }
        exit [int]$result
    }
    catch {
        Write-Host "[FALHA] Erro interno do helper: $($_.Exception.Message)"
        exit 4
    }
}
