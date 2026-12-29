param(
    [string]$Action,
    [switch]$SysMain,
    [switch]$PowerPlan,
    [switch]$Copilot
)

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'
$script:ExysTestStatePath = $null
$script:ExysServiceTimeoutSeconds = 30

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

function Test-ExysItemSnapshotStructure {
    param(
        [string]$Name,
        $Snapshot
    )

    if ($Name -eq 'PowerPlan') {
        return ($Snapshot -is [string] -and
            $Snapshot -match '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$')
    }
    if ($Snapshot -isnot [System.Collections.IDictionary]) {
        return $false
    }
    if ($Name -eq 'SysMain') {
        if (-not (Test-ExysRequiredFields $Snapshot @('StartValue', 'StartKind', 'DelayedAutoStart', 'Running')) -or
            $Snapshot.StartValue -notin @(0, 1, 2, 3, 4) -or
            $Snapshot.StartKind -notin @('DWord', 'QWord') -or
            $Snapshot.Running -isnot [bool] -or
            $Snapshot.DelayedAutoStart -isnot [System.Collections.IDictionary] -or
            -not (Test-ExysRequiredFields $Snapshot.DelayedAutoStart @('Exists', 'Kind', 'Data')) -or
            $Snapshot.DelayedAutoStart.Exists -isnot [bool]) {
            return $false
        }
        if ($Snapshot.Contains('ServiceStatus') -and
            ($Snapshot.ServiceStatus -notin @('Stopped', 'StartPending', 'StopPending', 'Running', 'ContinuePending', 'PausePending', 'Paused') -or
                $Snapshot.Running -ne ($Snapshot.ServiceStatus -eq 'Running'))) {
            return $false
        }
        if ($Snapshot.DelayedAutoStart.Exists) {
            return (Test-ExysRegistryValueData -Kind ([string]$Snapshot.DelayedAutoStart.Kind) -Data $Snapshot.DelayedAutoStart.Data)
        }
        return ($Snapshot.DelayedAutoStart.Kind -eq '' -and $null -eq $Snapshot.DelayedAutoStart.Data)
    }
    if (-not (Test-ExysRequiredFields $Snapshot @('KeyExists', 'ValueExists', 'Kind', 'Data')) -or
        $Snapshot.KeyExists -isnot [bool] -or $Snapshot.ValueExists -isnot [bool]) {
        return $false
    }
    if ($Snapshot.ValueExists) {
        return ($Snapshot.KeyExists -and
            (Test-ExysRegistryValueData -Kind ([string]$Snapshot.Kind) -Data $Snapshot.Data))
    }
    return ($Snapshot.Kind -eq '' -and $null -eq $Snapshot.Data)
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
        if ($entry.Status -notin @('Pending', 'Applying', 'Applied', 'Partial')) {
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
                if ($snapshot.Contains('ServiceStatus')) {
                    if ($snapshot.ServiceStatus -notin @('Stopped', 'StartPending', 'StopPending', 'Running', 'ContinuePending', 'PausePending', 'Paused') -or
                        $snapshot.Running -ne ($snapshot.ServiceStatus -eq 'Running')) {
                        return $false
                    }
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
            if ($entry.Contains('CreatedConfirmed') -and $entry.CreatedConfirmed -isnot [bool]) {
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
        if ($entry.Contains('Progress')) {
            if ($entry.Progress -isnot [Array]) {
                return $false
            }
            foreach ($snapshot in $entry.Progress) {
                if ($name -eq 'PowerPlan') {
                    if ($snapshot -isnot [string] -or $snapshot -notmatch '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$') {
                        return $false
                    }
                }
                elseif ($name -eq 'SysMain') {
                    if ($snapshot -isnot [System.Collections.IDictionary] -or
                        -not (Test-ExysRequiredFields $snapshot @('StartValue', 'StartKind', 'DelayedAutoStart', 'Running')) -or
                        $snapshot.StartValue -notin @(0, 1, 2, 3, 4) -or
                        $snapshot.StartKind -notin @('DWord', 'QWord') -or
                        $snapshot.Running -isnot [bool]) {
                        return $false
                    }
                    if ($snapshot.Contains('ServiceStatus') -and
                        ($snapshot.ServiceStatus -notin @('Stopped', 'StartPending', 'StopPending', 'Running', 'ContinuePending', 'PausePending', 'Paused') -or
                            $snapshot.Running -ne ($snapshot.ServiceStatus -eq 'Running'))) {
                        return $false
                    }
                }
                else {
                    if ($snapshot -isnot [System.Collections.IDictionary] -or
                        -not (Test-ExysRequiredFields $snapshot @('KeyExists', 'ValueExists', 'Kind', 'Data')) -or
                        $snapshot.KeyExists -isnot [bool] -or $snapshot.ValueExists -isnot [bool]) {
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
        if ($entry.Contains('InFlight') -and $null -ne $entry.InFlight) {
            if ($entry.InFlight -isnot [System.Collections.IDictionary] -or
                -not (Test-ExysRequiredFields $entry.InFlight @('Action'))) {
                return $false
            }
            if ($entry.InFlight.Action -in @('CreatePlan', 'DeletePlan')) {
                if ($name -ne 'PowerPlan' -or
                    -not (Test-ExysRequiredFields $entry.InFlight @('Guid')) -or
                    $entry.InFlight.Guid -notmatch '^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$' -or
                    $entry.InFlight.Guid -ne $entry.CreatedGuid) {
                    return $false
                }
            }
            else {
                if ($entry.InFlight.Action -notin @(
                    'StopService', 'SetStartType', 'SetActivePlan', 'SetPolicy',
                    'RestoreStartType', 'RestoreRunningState', 'RestoreStoppedState',
                    'TemporarilyEnableService', 'RestoreActivePlan', 'RestorePolicy'
                ) -or
                    -not (Test-ExysRequiredFields $entry.InFlight @('Before', 'After')) -or
                    -not (Test-ExysItemSnapshotStructure $name $entry.InFlight.Before) -or
                    -not (Test-ExysItemSnapshotStructure $name $entry.InFlight.After)) {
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

function New-ExysStateFileAcl {
    $systemSid = New-Object Security.Principal.SecurityIdentifier('S-1-5-18')
    $adminsSid = New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')
    $acl = New-Object Security.AccessControl.FileSecurity
    $acl.SetAccessRuleProtection($true, $false)
    $acl.SetOwner($adminsSid)
    foreach ($sid in @($systemSid, $adminsSid)) {
        $rule = [Security.AccessControl.FileSystemAccessRule]::new(
            $sid,
            [Security.AccessControl.FileSystemRights]::FullControl,
            [Security.AccessControl.AccessControlType]::Allow
        )
        [void]$acl.AddAccessRule($rule)
    }
    return $acl
}

function Get-ExysPathAttributes {
    param([string]$Path)

    try {
        return [IO.File]::GetAttributes($Path)
    }
    catch [IO.FileNotFoundException] {
        return $null
    }
    catch [IO.DirectoryNotFoundException] {
        return $null
    }
}

function Get-ExysAclSnapshot {
    param([string]$Path)

    $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    $rules = @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) | ForEach-Object {
        @{
            Sid = $_.IdentityReference.Value
            Rights = [long]$_.FileSystemRights
            Access = $_.AccessControlType.ToString()
            Inherited = [bool]$_.IsInherited
            Inheritance = [int]$_.InheritanceFlags
            Propagation = [int]$_.PropagationFlags
        }
    })
    return @{
        OwnerSid = $acl.GetOwner([Security.Principal.SecurityIdentifier]).Value
        Protected = [bool]$acl.AreAccessRulesProtected
        Rules = $rules
    }
}

function Assert-ExysRestrictedAcl {
    param(
        [string]$Path,
        [switch]$Directory
    )

    $acl = Get-ExysAclSnapshot $Path
    $adminSid = 'S-1-5-32-544'
    $systemSid = 'S-1-5-18'
    if ($acl.OwnerSid -notin @($adminSid, $systemSid)) {
        throw "The state path owner is not Administrators or SYSTEM: $Path"
    }
    if (-not $acl.Protected) {
        throw "The state path ACL inherits permissions and is not protected: $Path"
    }

    $expectedInheritance = if ($Directory) {
        [int]([Security.AccessControl.InheritanceFlags]::ContainerInherit -bor
            [Security.AccessControl.InheritanceFlags]::ObjectInherit)
    }
    else {
        [int][Security.AccessControl.InheritanceFlags]::None
    }
    $rules = @($acl.Rules)
    if ($rules.Count -ne 2) {
        throw "The state path ACL contains unexpected access rules: $Path"
    }
    $seen = @{}
    foreach ($rule in $rules) {
        if ($rule.Access -ne 'Allow' -or
            $rule.Sid -notin @($adminSid, $systemSid) -or
            $rule.Rights -ne [long][Security.AccessControl.FileSystemRights]::FullControl -or
            $rule.Inherited -or
            $rule.Inheritance -ne $expectedInheritance -or
            $rule.Propagation -ne [int][Security.AccessControl.PropagationFlags]::None -or
            $seen.ContainsKey($rule.Sid)) {
            throw "The state path ACL grants unexpected access: $Path"
        }
        $seen[$rule.Sid] = $true
    }
    if (-not $seen.ContainsKey($adminSid) -or -not $seen.ContainsKey($systemSid)) {
        throw "The state path ACL is missing Administrators or SYSTEM access: $Path"
    }
}

function New-ExysStateDirectory {
    param([string]$Path)

    $acl = New-ExysStateDirectoryAcl $Path
    [void][IO.Directory]::CreateDirectory($Path, $acl)
}

function Set-ExysStateFileAcl {
    param([string]$Path)

    [IO.File]::SetAccessControl($Path, (New-ExysStateFileAcl))
}

function Replace-ExysStateFile {
    param(
        [string]$Source,
        [string]$Destination,
        [string]$Backup
    )

    [IO.File]::Replace($Source, $Destination, $Backup)
}

function Move-ExysStateFile {
    param(
        [string]$Source,
        [string]$Destination
    )

    [IO.File]::Move($Source, $Destination)
}

function Delete-ExysStateFile {
    param([string]$Path)

    [IO.File]::Delete($Path)
}

function Ensure-ExysStateDirectory {
    param([string]$Path)

    $directory = Split-Path -Parent $Path
    $attributes = Get-ExysPathAttributes $directory
    if ($null -eq $attributes) {
        New-ExysStateDirectory $directory
        $attributes = Get-ExysPathAttributes $directory
    }
    if ($null -eq $attributes -or ($attributes -band [IO.FileAttributes]::Directory) -eq 0) {
        throw 'The state directory could not be found or is not a directory.'
    }
    if (($attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'The state directory is a reparse point.'
    }
    Assert-ExysRestrictedAcl -Path $directory -Directory
}

function Read-ExysState {
    param([string]$Path)

    Ensure-ExysStateDirectory $Path
    $attributes = Get-ExysPathAttributes $Path
    if ($null -eq $attributes) {
        return $null
    }
    if (($attributes -band [IO.FileAttributes]::Directory) -ne 0) {
        throw 'A directory exists at the saved-state file path.'
    }
    if (($attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'The state file is a reparse point.'
    }
    Assert-ExysRestrictedAcl -Path $Path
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
    $attributes = Get-ExysPathAttributes $Path
    $exists = $null -ne $attributes
    if ($exists -and ($attributes -band [IO.FileAttributes]::Directory) -ne 0) {
        throw 'A directory already exists at the saved-state file path.'
    }
    if ($exists -and ($attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'The saved-state file path is a reparse point.'
    }
    if ($exists) {
        Assert-ExysRestrictedAcl -Path $Path
        $existingState = Read-ExysState $Path
        if ($existingState.OwnerSid -ne $State.OwnerSid) {
            throw 'Refusing to replace state belonging to a different SID.'
        }
    }
    if ($CreateNew -and $exists) {
        throw 'A saved state already exists; it will not be overwritten.'
    }
    if (-not $CreateNew -and -not $exists) {
        throw 'The saved state disappeared before it could be updated.'
    }

    $temporaryPath = Join-Path (Split-Path -Parent $Path) ([IO.Path]::GetRandomFileName())
    $backupPath = Join-Path (Split-Path -Parent $Path) ([IO.Path]::GetRandomFileName())
    $stream = $null
    $temporaryCreated = $false
    $backupCreated = $false
    $preserveBackup = $false
    try {
        $json = ConvertTo-Json -InputObject $State -Depth 12
        $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes($json)
        $stream = New-Object IO.FileStream(
            $temporaryPath,
            [IO.FileMode]::CreateNew,
            [IO.FileAccess]::Write,
            [IO.FileShare]::None
        )
        $temporaryCreated = $true
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush($true)
        $stream.Dispose()
        $stream = $null
        Set-ExysStateFileAcl $temporaryPath
        Assert-ExysRestrictedAcl -Path $temporaryPath

        if ($exists) {
            Replace-ExysStateFile -Source $temporaryPath -Destination $Path -Backup $backupPath
            $backupCreated = $true
            try {
                Assert-ExysRestrictedAcl -Path $Path
            }
            catch {
                $aclFailure = $_.Exception.Message
                try {
                    Assert-ExysRestrictedAcl -Path $backupPath
                    Replace-ExysStateFile -Source $backupPath -Destination $Path -Backup $temporaryPath
                    $backupCreated = $false
                    $temporaryCreated = $true
                    Assert-ExysRestrictedAcl -Path $Path
                }
                catch {
                    $preserveBackup = [IO.File]::Exists($backupPath)
                    throw "The replacement state file has an unsafe ACL and the previous state could not be restored. Recovery data was preserved at '$backupPath'. $($_.Exception.Message)"
                }
                throw "The replacement state file had an unsafe ACL; the previous state was restored. $aclFailure"
            }
            Delete-ExysStateFile -Path $backupPath
            $backupCreated = $false
        }
        else {
            Move-ExysStateFile -Source $temporaryPath -Destination $Path
            $temporaryCreated = $false
            Assert-ExysRestrictedAcl -Path $Path
        }
    }
    finally {
        if ($stream) {
            $stream.Dispose()
        }
        if ($temporaryCreated -and [IO.File]::Exists($temporaryPath)) {
            try {
                Delete-ExysStateFile -Path $temporaryPath
            }
            catch {
                Write-Host "[FALHA] Arquivo temporario de estado nao removido: $temporaryPath. $($_.Exception.Message)"
            }
        }
        if ($backupCreated -and [IO.File]::Exists($backupPath) -and -not $preserveBackup) {
            try {
                Delete-ExysStateFile -Path $backupPath
            }
            catch {
                Write-Host "[FALHA] Backup atomico de estado nao removido: $backupPath. $($_.Exception.Message)"
            }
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
        ServiceStatus = $service.Status.ToString()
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

function ConvertTo-ExysComparableSnapshot {
    param(
        [string]$Name,
        $Snapshot
    )

    $copy = ConvertTo-ExysPlainData $Snapshot
    if ($Name -eq 'SysMain' -and -not $copy.Contains('ServiceStatus')) {
        $copy.ServiceStatus = if ($copy.Running) { 'Running' } else { 'Stopped' }
    }
    return $copy
}

function Test-ExysSettingSnapshotEqual {
    param(
        [string]$Name,
        $Left,
        $Right
    )

    if ($Name -eq 'PowerPlan') {
        return ([string]$Left -ieq [string]$Right)
    }
    return (Test-ExysDataEqual `
        (ConvertTo-ExysComparableSnapshot $Name $Left) `
        (ConvertTo-ExysComparableSnapshot $Name $Right))
}

function Get-ExysKnownTransactionStates {
    param(
        [string]$Name,
        [System.Collections.IDictionary]$Entry
    )

    $known = @()
    if ($Entry.Contains('Progress')) {
        $known += @($Entry.Progress)
    }
    if ($Entry.Status -eq 'Applied' -and -not $Entry.Contains('Progress')) {
        $known += ,$Entry.Expected
    }
    if ($Entry.Contains('InFlight') -and $null -ne $Entry.InFlight) {
        $known += ,$Entry.InFlight.After
    }
    return ,$known
}

function Add-ExysProgressSnapshot {
    param(
        [string]$Name,
        [System.Collections.IDictionary]$Entry,
        $Snapshot
    )

    if (-not $Entry.Contains('Progress')) {
        $Entry.Progress = @()
    }
    foreach ($known in $Entry.Progress) {
        if (Test-ExysSettingSnapshotEqual $Name $known $Snapshot) {
            return
        }
    }
    if ($Name -eq 'PowerPlan') {
        $Entry.Progress += [string]$Snapshot
    }
    else {
        $Entry.Progress += ,(ConvertTo-ExysPlainData $Snapshot)
    }
}

function Begin-ExysStateTransition {
    param(
        [string]$Name,
        [string]$Action,
        $Before,
        $After,
        [System.Collections.IDictionary]$Entry,
        [System.Collections.IDictionary]$State,
        [string]$Path
    )

    $current = Get-ExysSnapshot $Name
    if (-not (Test-ExysSettingSnapshotEqual $Name $current $Before)) {
        if ($Name -eq 'SysMain') {
            throw "$Name changed before the $Action operation (current start=$($current.StartValue), kind=$($current.StartKind), status=$($current.ServiceStatus); expected start=$($Before.StartValue), kind=$($Before.StartKind), status=$($Before.ServiceStatus)); it was left untouched."
        }
        throw "$Name changed before the $Action operation; it was left untouched."
    }
    $Entry.Status = 'Applying'
    $Entry.InFlight = @{
        Action = $Action
        Before = ConvertTo-ExysPlainData $Before
        After = ConvertTo-ExysPlainData $After
    }
    Write-ExysState -Path $Path -State $State
}

function Complete-ExysStateTransition {
    param(
        [string]$Name,
        $Expected,
        [System.Collections.IDictionary]$Entry,
        [System.Collections.IDictionary]$State,
        [string]$Path
    )

    $current = Get-ExysSnapshot $Name
    if (-not (Test-ExysSettingSnapshotEqual $Name $current $Expected)) {
        throw "$Name did not reach the expected state; the in-flight operation was preserved."
    }
    Add-ExysProgressSnapshot $Name $Entry $current
    $Entry.InFlight = $null
    Write-ExysState -Path $Path -State $State
}

function Wait-ExysServiceStatus {
    param(
        [string]$Name,
        [ValidateSet('Stopped', 'Running', 'Paused')][string]$Expected
    )

    $timeoutSeconds = 30
    if ($script:ExysServiceTimeoutSeconds -gt 0) {
        $timeoutSeconds = [double]$script:ExysServiceTimeoutSeconds
    }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $pending = @('StartPending', 'StopPending', 'ContinuePending', 'PausePending')
    do {
        $service = Get-Service -Name $Name -ErrorAction Stop
        $status = $service.Status.ToString()
        if ($status -eq $Expected) {
            return $service
        }
        if ($status -notin $pending) {
            throw "$Name reached unexpected service state '$status' while waiting for '$Expected'."
        }
        if ($timer.Elapsed.TotalSeconds -ge $timeoutSeconds) {
            throw "Timed out waiting for $Name to reach '$Expected'; its current state is '$status'."
        }
        Start-Sleep -Milliseconds 200
    } while ($true)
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
            $current = Get-ExysSysMainSnapshot
            if (-not (Test-ExysSettingSnapshotEqual 'SysMain' $current $Entry.Original)) {
                throw 'SysMain changed after the backup was created; it was left untouched.'
            }
            if ($current.ServiceStatus -notin @('Running', 'Stopped')) {
                throw "SysMain is in an intermediate state '$($current.ServiceStatus)'; it was left untouched."
            }
            if ($current.ServiceStatus -eq 'Running') {
                $service = Get-Service -Name 'SysMain' -ErrorAction Stop
                $activeDependents = @($service.DependentServices | Where-Object {
                    $_.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Stopped
                })
                if ($activeDependents.Count -gt 0) {
                    $names = ($activeDependents | ForEach-Object { $_.Name }) -join ', '
                    throw "SysMain has running dependent services ($names); it was not stopped."
                }
                $stoppedSnapshot = ConvertTo-ExysPlainData $current
                $stoppedSnapshot.Running = $false
                $stoppedSnapshot.ServiceStatus = 'Stopped'
                Begin-ExysStateTransition -Name $Name -Action 'StopService' -Before $current -After $stoppedSnapshot -Entry $Entry -State $State -Path $Path
                Stop-Service -Name 'SysMain' -ErrorAction Stop
                [void](Wait-ExysServiceStatus -Name 'SysMain' -Expected 'Stopped')
                Complete-ExysStateTransition -Name $Name -Expected $stoppedSnapshot -Entry $Entry -State $State -Path $Path
            }
            $current = Get-ExysSysMainSnapshot
            if ([int]$current.StartValue -ne 4) {
                $disabledSnapshot = ConvertTo-ExysPlainData $current
                $disabledSnapshot.StartValue = 4
                Begin-ExysStateTransition -Name $Name -Action 'SetStartType' -Before $current -After $disabledSnapshot -Entry $Entry -State $State -Path $Path
                Set-ExysServiceStartType 4
                Complete-ExysStateTransition -Name $Name -Expected $disabledSnapshot -Entry $Entry -State $State -Path $Path
            }
            $current = Get-ExysSysMainSnapshot
            if (-not (Test-ExysSettingSnapshotEqual $Name $current $Entry.Expected)) {
                throw 'The disabled SysMain state could not be confirmed.'
            }
        }
        'PowerPlan' {
            if ($Entry.CreatedGuid) {
                $Entry.Status = 'Applying'
                $Entry.InFlight = @{ Action = 'CreatePlan'; Guid = [string]$Entry.CreatedGuid }
                Write-ExysState -Path $Path -State $State
                New-ExysPowerPlan $Entry.CreatedGuid
                $Entry.CreatedConfirmed = $true
                $Entry.InFlight = $null
                Write-ExysState -Path $Path -State $State
            }
            Begin-ExysStateTransition -Name $Name -Action 'SetActivePlan' -Before $Entry.Original -After $Entry.Expected -Entry $Entry -State $State -Path $Path
            Set-ExysActivePowerPlan $Entry.Expected
            Complete-ExysStateTransition -Name $Name -Expected $Entry.Expected -Entry $Entry -State $State -Path $Path
        }
        { $_ -in @('CopilotHKCU', 'CopilotHKLM') } {
            $hive = if ($Name -eq 'CopilotHKCU') { 'HKCU' } else { 'HKLM' }
            Begin-ExysStateTransition -Name $Name -Action 'SetPolicy' -Before $Entry.Original -After $Entry.Expected -Entry $Entry -State $State -Path $Path
            Set-ExysRegistrySnapshot $hive @{
                KeyExists = $true
                ValueExists = $true
                Kind = 'DWord'
                Data = 1
            }
            Complete-ExysStateTransition -Name $Name -Expected $Entry.Expected -Entry $Entry -State $State -Path $Path
        }
    }
}

function Restore-ExysSetting {
    param(
        [string]$Name,
        [System.Collections.IDictionary]$Entry,
        [System.Collections.IDictionary]$State,
        [string]$Path
    )

    $current = Get-ExysSnapshot $Name
    if ($Name -eq 'SysMain' -and $current.ServiceStatus -in @('StartPending', 'StopPending', 'ContinuePending', 'PausePending')) {
        if (-not $Entry.Contains('InFlight') -or $null -eq $Entry.InFlight -or
            -not $Entry.InFlight.After.Contains('ServiceStatus') -or
            $Entry.InFlight.After.ServiceStatus -notin @('Running', 'Stopped')) {
            throw "SysMain is transitioning without a matching ExysClean operation; it was left untouched."
        }
        $current = Wait-ExysServiceStatus -Name 'SysMain' -Expected $Entry.InFlight.After.ServiceStatus
        $current = Get-ExysSysMainSnapshot
    }

    if ($Name -eq 'PowerPlan' -and $Entry.Contains('InFlight') -and
        $null -ne $Entry.InFlight -and $Entry.InFlight.Action -eq 'CreatePlan') {
        $plans = (Get-ExysPowerPlanList) -join "`n"
        if ($plans -match [regex]::Escape([string]$Entry.InFlight.Guid)) {
            $Entry.CreatedConfirmed = $true
        }
        $Entry.InFlight = $null
        Write-ExysState -Path $Path -State $State
    }
    if ($Name -eq 'PowerPlan' -and $Entry.Contains('InFlight') -and
        $null -ne $Entry.InFlight -and $Entry.InFlight.Action -eq 'DeletePlan') {
        $Entry.InFlight = $null
        Write-ExysState -Path $Path -State $State
    }
    if ($Name -eq 'PowerPlan' -and $Entry.CreatedGuid) {
        if (-not $Entry.Contains('CreatedConfirmed') -and $Entry.Status -eq 'Applied') {
            $Entry.CreatedConfirmed = $true
        }
        $plans = (Get-ExysPowerPlanList) -join "`n"
        if ($plans -match [regex]::Escape([string]$Entry.CreatedGuid) -and
            -not $Entry.CreatedConfirmed) {
            throw 'The saved state does not prove that this energy plan was created by the current operation; it was preserved.'
        }
    }

    if ($Entry.Contains('InFlight') -and $null -ne $Entry.InFlight) {
        if (-not $Entry.InFlight.Contains('Before') -or -not $Entry.InFlight.Contains('After')) {
            throw "$Name contains an unsupported in-flight operation; its backup was preserved."
        }
        if (Test-ExysSettingSnapshotEqual $Name $current $Entry.InFlight.After) {
            Add-ExysProgressSnapshot $Name $Entry $current
        }
        elseif (-not (Test-ExysSettingSnapshotEqual $Name $current $Entry.InFlight.Before)) {
            throw "$Name changed independently during an in-flight operation; it was left untouched."
        }
        $Entry.InFlight = $null
        Write-ExysState -Path $Path -State $State
        $current = Get-ExysSnapshot $Name
    }

    $knownStates = Get-ExysKnownTransactionStates $Name $Entry
    $isKnown = Test-ExysSettingSnapshotEqual $Name $current $Entry.Original
    foreach ($known in $knownStates) {
        if (Test-ExysSettingSnapshotEqual $Name $current $known) {
            $isKnown = $true
            break
        }
    }
    if (-not $isKnown) {
        throw "$Name changed independently after the backup was created; it was left untouched."
    }

    if ($Name -eq 'SysMain') {
        if (-not (Test-ExysDataEqual $current.DelayedAutoStart $Entry.Original.DelayedAutoStart)) {
            throw 'SysMain delayed-start data differs from the original and was not changed by ExysClean; it was left untouched.'
        }
        if (-not (Test-ExysSettingSnapshotEqual $Name $current $Entry.Original)) {
            $temporaryStartType = $Entry.Original.Running -and
                [int]$Entry.Original.StartValue -eq 4 -and
                $current.ServiceStatus -eq 'Stopped'
            if ($Entry.Original.Running -and -not $temporaryStartType -and
                [int]$current.StartValue -ne [int]$Entry.Original.StartValue) {
                $startupRestored = ConvertTo-ExysPlainData $current
                $startupRestored.StartValue = [int]$Entry.Original.StartValue
                $startupRestored.StartKind = [string]$Entry.Original.StartKind
                Begin-ExysStateTransition -Name $Name -Action 'RestoreStartType' -Before $current -After $startupRestored -Entry $Entry -State $State -Path $Path
                Set-ExysServiceStartType ([int]$Entry.Original.StartValue)
                Complete-ExysStateTransition -Name $Name -Expected $startupRestored -Entry $Entry -State $State -Path $Path
                $current = Get-ExysSysMainSnapshot
            }
            if ($Entry.Original.Running -and $current.ServiceStatus -ne 'Running') {
                if ($current.ServiceStatus -ne 'Stopped') {
                    throw "SysMain is not stable before restoration ('$($current.ServiceStatus)')."
                }
                if ($temporaryStartType) {
                    $manualStartSnapshot = ConvertTo-ExysPlainData $current
                    $manualStartSnapshot.StartValue = 3
                    Begin-ExysStateTransition -Name $Name -Action 'TemporarilyEnableService' -Before $current -After $manualStartSnapshot -Entry $Entry -State $State -Path $Path
                    Set-ExysServiceStartType 3
                    Complete-ExysStateTransition -Name $Name -Expected $manualStartSnapshot -Entry $Entry -State $State -Path $Path
                    $current = Get-ExysSysMainSnapshot
                }
                $runningSnapshot = ConvertTo-ExysPlainData $current
                $runningSnapshot.Running = $true
                $runningSnapshot.ServiceStatus = 'Running'
                Begin-ExysStateTransition -Name $Name -Action 'RestoreRunningState' -Before $current -After $runningSnapshot -Entry $Entry -State $State -Path $Path
                Start-Service -Name 'SysMain' -ErrorAction Stop
                [void](Wait-ExysServiceStatus -Name 'SysMain' -Expected 'Running')
                Complete-ExysStateTransition -Name $Name -Expected $runningSnapshot -Entry $Entry -State $State -Path $Path
                $current = Get-ExysSysMainSnapshot
                if ($temporaryStartType -and [int]$current.StartValue -ne [int]$Entry.Original.StartValue) {
                    $startupRestored = ConvertTo-ExysPlainData $current
                    $startupRestored.StartValue = [int]$Entry.Original.StartValue
                    $startupRestored.StartKind = [string]$Entry.Original.StartKind
                    Begin-ExysStateTransition -Name $Name -Action 'RestoreStartType' -Before $current -After $startupRestored -Entry $Entry -State $State -Path $Path
                    Set-ExysServiceStartType ([int]$Entry.Original.StartValue)
                    Complete-ExysStateTransition -Name $Name -Expected $startupRestored -Entry $Entry -State $State -Path $Path
                    $current = Get-ExysSysMainSnapshot
                }
            }
            elseif (-not $Entry.Original.Running -and $current.ServiceStatus -ne 'Stopped') {
                if ($current.ServiceStatus -ne 'Running') {
                    throw "SysMain is not stable before restoration ('$($current.ServiceStatus)')."
                }
                $stoppedSnapshot = ConvertTo-ExysPlainData $current
                $stoppedSnapshot.Running = $false
                $stoppedSnapshot.ServiceStatus = 'Stopped'
                Begin-ExysStateTransition -Name $Name -Action 'RestoreStoppedState' -Before $current -After $stoppedSnapshot -Entry $Entry -State $State -Path $Path
                Stop-Service -Name 'SysMain' -ErrorAction Stop
                [void](Wait-ExysServiceStatus -Name 'SysMain' -Expected 'Stopped')
                Complete-ExysStateTransition -Name $Name -Expected $stoppedSnapshot -Entry $Entry -State $State -Path $Path
                $current = Get-ExysSysMainSnapshot
            }
            if ([int]$current.StartValue -ne [int]$Entry.Original.StartValue) {
                $startupRestored = ConvertTo-ExysPlainData $current
                $startupRestored.StartValue = [int]$Entry.Original.StartValue
                $startupRestored.StartKind = [string]$Entry.Original.StartKind
                Begin-ExysStateTransition -Name $Name -Action 'RestoreStartType' -Before $current -After $startupRestored -Entry $Entry -State $State -Path $Path
                Set-ExysServiceStartType ([int]$Entry.Original.StartValue)
                Complete-ExysStateTransition -Name $Name -Expected $startupRestored -Entry $Entry -State $State -Path $Path
            }
        }
        if (-not (Test-ExysSettingSnapshotEqual $Name (Get-ExysSysMainSnapshot) $Entry.Original)) {
            throw 'The original SysMain configuration was not confirmed after restoration.'
        }
        return
    }

    if ($Name -eq 'PowerPlan') {
        if (-not (Test-ExysSettingSnapshotEqual $Name $current $Entry.Original)) {
            Begin-ExysStateTransition -Name $Name -Action 'RestoreActivePlan' -Before $current -After $Entry.Original -Entry $Entry -State $State -Path $Path
            Set-ExysActivePowerPlan $Entry.Original
            Complete-ExysStateTransition -Name $Name -Expected $Entry.Original -Entry $Entry -State $State -Path $Path
        }
        if ($Entry.CreatedGuid -and $Entry.CreatedConfirmed) {
            $nowActive = Get-ExysActivePowerPlan
            if ($nowActive -eq $Entry.CreatedGuid) {
                throw 'The ExysClean-created plan is still active and will not be deleted.'
            }
            $plans = (Get-ExysPowerPlanList) -join "`n"
            if ($plans -match [regex]::Escape($Entry.CreatedGuid)) {
                $Entry.Status = 'Applying'
                $Entry.InFlight = @{ Action = 'DeletePlan'; Guid = [string]$Entry.CreatedGuid }
                Write-ExysState -Path $Path -State $State
                Remove-ExysCreatedPowerPlan $Entry.CreatedGuid
            }
            $Entry.InFlight = $null
            Write-ExysState -Path $Path -State $State
        }
        return
    }

    if (-not (Test-ExysSettingSnapshotEqual $Name $current $Entry.Original)) {
        $hive = if ($Name -eq 'CopilotHKCU') { 'HKCU' } else { 'HKLM' }
        Begin-ExysStateTransition -Name $Name -Action 'RestorePolicy' -Before $current -After $Entry.Original -Entry $Entry -State $State -Path $Path
        Set-ExysRegistrySnapshot $hive $Entry.Original
        Complete-ExysStateTransition -Name $Name -Expected $Entry.Original -Entry $Entry -State $State -Path $Path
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
            $service = Get-Service -Name 'SysMain' -ErrorAction Stop
            $serviceStatus = $service.Status.ToString()
            if ($serviceStatus -in @('StartPending', 'ContinuePending', 'StopPending', 'PausePending')) {
                $stableStatus = if ($serviceStatus -in @('StartPending', 'ContinuePending')) {
                    'Running'
                }
                elseif ($serviceStatus -eq 'PausePending') {
                    'Paused'
                }
                else {
                    'Stopped'
                }
                [void](Wait-ExysServiceStatus -Name 'SysMain' -Expected $stableStatus)
            }
            $original = Get-ExysSysMainSnapshot
            $expected = @{
                StartValue = 4
                StartKind = $original.StartKind
                DelayedAutoStart = $original.DelayedAutoStart
                Running = $false
                ServiceStatus = 'Stopped'
            }
            return @{ Original = $original; Expected = $expected; Status = 'Pending'; Progress = @(); InFlight = $null }
        }
        'PowerPlan' {
            $original = Get-ExysActivePowerPlan
            $target = Find-ExysPowerPlanTarget
            return @{
                Original = $original
                Expected = $target.Guid
                CreatedGuid = $target.CreatedGuid
                CreatedConfirmed = $false
                Status = 'Pending'
                Progress = @()
                InFlight = $null
            }
        }
        'CopilotHKCU' {
            return @{
                Original = (Get-ExysRegistrySnapshot 'HKCU')
                Expected = @{ KeyExists = $true; ValueExists = $true; Kind = 'DWord'; Data = 1 }
                Status = 'Pending'
                Progress = @()
                InFlight = $null
            }
        }
        'CopilotHKLM' {
            return @{
                Original = (Get-ExysRegistrySnapshot 'HKLM')
                Expected = @{ KeyExists = $true; ValueExists = $true; Kind = 'DWord'; Data = 1 }
                Status = 'Pending'
                Progress = @()
                InFlight = $null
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
            $current = Get-ExysSnapshot $name
            if (-not (Test-ExysSettingSnapshotEqual $name $current $entry.Expected)) {
                throw "$name did not match its planned state after application."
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
        try {
            $state = Read-ExysState $path
            if (-not $state) {
                throw 'The saved state disappeared before rollback.'
            }
        }
        catch {
            Write-Host "[FALHA] O estado da operacao nao pode ser relido; o backup foi preservado para recuperacao. $($_.Exception.Message)"
            return 4
        }
        foreach ($name in @($selected)[($selected.Count - 1)..0]) {
            if (-not $state.Items.ContainsKey($name)) {
                continue
            }
            $entry = $state.Items[$name]
            try {
                Restore-ExysSetting -Name $name -Entry $entry -State $state -Path $path
                $state.Items.Remove($name)
                Write-ExysState -Path $path -State $state
                Write-Host "[OK] Rollback de $name confirmado."
            }
            catch {
                $rollbackFailed = $true
                $entry.Status = 'Partial'
                try {
                    Write-ExysState -Path $path -State $state
                }
                catch {
                    Write-Host "[FALHA] O progresso de rollback de $name nao pode ser salvo; o estado anterior permanece. $($_.Exception.Message)"
                }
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
        return 2
    }
    if ($state.OwnerSid -ne (Get-ExysCurrentSid)) {
        Write-Host '[FALHA] O backup pertence a outra conta do Windows; nenhuma configuracao foi restaurada.'
        return 4
    }

    $partial = $false
    foreach ($name in @($state.Items.Keys)) {
        try {
            Restore-ExysSetting -Name $name -Entry $state.Items[$name] -State $state -Path $path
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
        return 2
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

    $initialStates = @{}
    try {
        for ($index = 0; $index -lt $services.Count; $index++) {
            $service = $services[$index]
            $status = $service.Status.ToString()
            if ($status -in @('StartPending', 'ContinuePending', 'StopPending', 'PausePending')) {
                $expected = if ($status -in @('StartPending', 'ContinuePending')) {
                    'Running'
                }
                elseif ($status -eq 'PausePending') {
                    'Paused'
                }
                else {
                    'Stopped'
                }
                $service = Wait-ExysServiceStatus -Name $service.Name -Expected $expected
                $services[$index] = $service
                $status = $service.Status.ToString()
            }
            $initialStates[$service.Name] = $status
        }
    }
    catch {
        Write-Host "[FALHA] O estado inicial de um servico do Windows Update nao foi confirmado; o cache nao foi alterado. $($_.Exception.Message)"
        return 2
    }

    $unsafeDependents = @()
    foreach ($service in $services) {
        $active = @($service.DependentServices | Where-Object {
            $_.Status -ne [System.ServiceProcess.ServiceControllerStatus]::Stopped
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

    $stopAttempted = @()
    $operationFailed = $false
    foreach ($name in $serviceNames) {
        if (-not $initialStates.ContainsKey($name) -or $initialStates[$name] -ne 'Running') {
            continue
        }
        try {
            $stopAttempted += $name
            Stop-Service -Name $name -ErrorAction Stop
            [void](Wait-ExysServiceStatus -Name $name -Expected 'Stopped')
        }
        catch {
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
    if ($stopAttempted.Count -gt 0) {
        foreach ($name in @($stopAttempted)[($stopAttempted.Count - 1)..0]) {
            try {
                $current = Get-Service -Name $name -ErrorAction Stop
                $status = $current.Status.ToString()
                if ($status -in @('StartPending', 'ContinuePending')) {
                    [void](Wait-ExysServiceStatus -Name $name -Expected 'Running')
                }
                elseif ($status -eq 'StopPending') {
                    try {
                        [void](Wait-ExysServiceStatus -Name $name -Expected 'Stopped')
                    }
                    catch {
                        $operationFailed = $true
                        Write-Host "[FALHA] A transicao de parada de $name excedeu o tempo; sera tentada a restauracao do estado ativo. $($_.Exception.Message)"
                    }
                    $current = Get-Service -Name $name -ErrorAction Stop
                    if ($current.Status.ToString() -ne 'Running') {
                        if ($current.Status.ToString() -notin @('Stopped', 'StopPending')) {
                            throw "The service is in unexpected state '$($current.Status)'."
                        }
                        Start-Service -Name $name -ErrorAction Stop
                    }
                    [void](Wait-ExysServiceStatus -Name $name -Expected 'Running')
                }
                elseif ($status -eq 'Stopped') {
                    Start-Service -Name $name -ErrorAction Stop
                    [void](Wait-ExysServiceStatus -Name $name -Expected 'Running')
                }
                elseif ($status -ne 'Running') {
                    throw "The service is in unexpected state '$status'."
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
