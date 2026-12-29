$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.ServiceProcess
$helper = Join-Path (Split-Path -Parent $PSScriptRoot) 'ExysClean.Settings.ps1'
. $helper

$script:TestRoot = Join-Path $env:TEMP ('ExysClean Tests & [3.2]-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($script:TestRoot)
$script:ExysTestStatePath = Join-Path $script:TestRoot 'settings-state.json'
$script:MockCurrentSid = 'S-1-5-21-100-200-300-1001'
$script:MockSettings = @{}
$script:MockApplyFailure = ''
$script:MockRollbackFailure = $false
$script:MockPowerPlans = @()
$script:MockPowerFailure = ''
$script:MockStartCalls = 0
$script:MockUpdateServices = @{}
$script:MockCacheItems = @()
$script:MockStopFailure = ''
$script:MockStartFailure = ''
$script:MockCacheReadFailure = $false
$script:MockRecycleAvailable = $true
$script:MockRecycleDrives = @()
$script:MockRecycleCalls = @()
$script:MockRecycleEmpty = @{}
$script:MockRecycleFailure = ''
$script:MockInsecureDirectoryAcl = $false
$script:MockInsecureFileAcl = $false
$script:MockUnexpectedAclOwner = $false
$script:MockStateReplaceFailure = $false
$script:MockPostReplaceAclFailure = $false
$script:MockUnsafeAclPath = ''
$script:MockAtomicBackupPath = ''
$script:MockExternalCopilotBeforeApply = $false
$script:MockExternalSysMainDuringRollback = $false
$script:MockSysMainDependents = @()
$script:MockServiceTransitions = @{}
$script:MockStopTransitions = @{}
$script:MockStartTransitions = @{}
$script:MockNeverCompleteUpdateServices = @()
$script:MockNeverCompleteSysMainStop = $false
$script:ExysServiceTimeoutSeconds = 30

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) {
        throw $Message
    }
}

function Assert-Equal {
    param($Actual, $Expected, [string]$Message)
    if (-not (Test-ExysDataEqual $Actual $Expected)) {
        throw "$Message (actual: $Actual; expected: $Expected)"
    }
}

function Invoke-Test {
    param([string]$Name, [scriptblock]$Body)
    try {
        & $Body
        Write-Host "PASS $Name"
    }
    catch {
        $script:TestFailures++
        Write-Host "FAIL $Name - $($_.Exception.Message)"
    }
}

function Get-ExysAclSnapshot {
    param([string]$Path)
    $isDirectory = [IO.Directory]::Exists($Path)
    $ownerSid = if ($script:MockUnexpectedAclOwner) { 'S-1-1-0' } else { 'S-1-5-32-544' }
    if (($isDirectory -and $script:MockInsecureDirectoryAcl) -or
        (-not $isDirectory -and ($script:MockInsecureFileAcl -or $Path -eq $script:MockUnsafeAclPath))) {
        return @{
            OwnerSid = $ownerSid
            Protected = $true
            Rules = @()
        }
    }
    $inheritance = if ($isDirectory) {
        [int]([Security.AccessControl.InheritanceFlags]::ContainerInherit -bor
            [Security.AccessControl.InheritanceFlags]::ObjectInherit)
    }
    else {
        [int][Security.AccessControl.InheritanceFlags]::None
    }
    return @{
        OwnerSid = $ownerSid
        Protected = $true
        Rules = @(
            @{
                Sid = 'S-1-5-18'
                Rights = [long][Security.AccessControl.FileSystemRights]::FullControl
                Access = 'Allow'
                Inherited = $false
                Inheritance = $inheritance
                Propagation = [int][Security.AccessControl.PropagationFlags]::None
            },
            @{
                Sid = 'S-1-5-32-544'
                Rights = [long][Security.AccessControl.FileSystemRights]::FullControl
                Access = 'Allow'
                Inherited = $false
                Inheritance = $inheritance
                Propagation = [int][Security.AccessControl.PropagationFlags]::None
            }
        )
    }
}

function Set-ExysStateFileAcl {
    param([string]$Path)
}

function Replace-ExysStateFile {
    param([string]$Source, [string]$Destination, [string]$Backup)
    if ($script:MockStateReplaceFailure) {
        $script:MockStateReplaceFailure = $false
        throw 'Mock atomic replace failure.'
    }
    if ($Source -eq $script:MockAtomicBackupPath -and $script:MockAtomicBackupPath) {
        $script:MockUnsafeAclPath = ''
        $script:MockAtomicBackupPath = ''
    }
    [IO.File]::Replace($Source, $Destination, $Backup)
    if ($script:MockPostReplaceAclFailure) {
        $script:MockPostReplaceAclFailure = $false
        $script:MockUnsafeAclPath = $Destination
        $script:MockAtomicBackupPath = $Backup
    }
}

function Get-ExysCurrentSid {
    return $script:MockCurrentSid
}

function Get-ExysSysMainSnapshot {
    $snapshot = ConvertTo-ExysPlainData $script:MockSettings['SysMain']
    if (-not $snapshot.Contains('ServiceStatus')) {
        $snapshot.ServiceStatus = if ($snapshot.Running) { 'Running' } else { 'Stopped' }
    }
    return $snapshot
}

function Get-ExysActivePowerPlan {
    return [string]$script:MockSettings['PowerPlan']
}

function Get-ExysPowerPlanList {
    return $script:MockPowerPlans
}

function New-ExysPowerPlan {
    param([string]$Guid)
    if ($script:MockPowerFailure -eq 'Create') {
        throw 'Mock plan creation failure.'
    }
    $script:MockPowerPlans += $Guid
}

function Set-ExysActivePowerPlan {
    param([string]$Guid)
    if ($script:MockPowerFailure -eq 'Activate') {
        throw 'Mock plan activation failure.'
    }
    $script:MockSettings['PowerPlan'] = $Guid
}

function Remove-ExysCreatedPowerPlan {
    param([string]$Guid)
    if ($script:MockPowerFailure -eq 'Delete') {
        throw 'Mock plan deletion failure.'
    }
    $script:MockPowerPlans = @($script:MockPowerPlans | Where-Object { $_ -ne $Guid })
}

function Get-ExysRegistrySnapshot {
    param([string]$Hive)
    return (ConvertTo-ExysPlainData $script:MockSettings["Copilot$Hive"])
}

function Set-ExysRegistrySnapshot {
    param([string]$Hive, [System.Collections.IDictionary]$Snapshot)
    if ($script:MockApplyFailure -eq "Copilot$Hive" -and
        $Snapshot.ValueExists -and $Snapshot.Kind -eq 'DWord' -and [int]$Snapshot.Data -eq 1) {
        if ($script:MockExternalSysMainDuringRollback) {
            $script:MockSettings.SysMain.StartValue = 3
        }
        throw 'Mock application failure.'
    }
    $script:MockSettings["Copilot$Hive"] = ConvertTo-ExysPlainData $Snapshot
}

function Set-ExysServiceStartType {
    param([int]$StartValue)
    if ($script:MockApplyFailure -eq 'SysMain' -and $StartValue -eq 4) {
        throw 'Mock SysMain application failure.'
    }
    $script:MockSettings['SysMain'].StartValue = $StartValue
}

function Set-ExysDelayedStart {
    param([System.Collections.IDictionary]$Snapshot)
    $script:MockSettings['SysMain'].DelayedAutoStart = ConvertTo-ExysPlainData $Snapshot
}

function Start-Service {
    param([string]$Name, [string]$ErrorAction)
    if ($Name -eq 'SysMain') {
        $script:MockStartCalls++
        if ($script:MockRollbackFailure) {
            throw 'Mock service start failure.'
        }
        if ($script:MockSettings.SysMain.StartValue -eq 4) {
            throw 'Mock cannot start a disabled service.'
        }
        if ($script:MockStartTransitions.ContainsKey($Name)) {
            $script:MockSettings['SysMain'].ServiceStatus = 'StartPending'
            $script:MockServiceTransitions[$Name] = @($script:MockStartTransitions[$Name])
            $script:MockStartTransitions.Remove($Name)
        }
        else {
            $script:MockSettings['SysMain'].Running = $true
            $script:MockSettings['SysMain'].ServiceStatus = 'Running'
        }
        return
    }
    if ($script:MockStartFailure -eq $Name) {
        throw 'Mock update service start failure.'
    }
    if ($script:MockStartTransitions.ContainsKey($Name)) {
        $script:MockUpdateServices[$Name].Status = [System.ServiceProcess.ServiceControllerStatus]::StartPending
        $script:MockServiceTransitions[$Name] = @($script:MockStartTransitions[$Name])
        $script:MockStartTransitions.Remove($Name)
    }
    else {
        $script:MockUpdateServices[$Name].Status = [System.ServiceProcess.ServiceControllerStatus]::Running
    }
}

function Stop-Service {
    param([string]$Name, [string]$ErrorAction)
    if ($Name -eq 'SysMain') {
        if ($script:MockExternalCopilotBeforeApply) {
            $script:MockSettings.CopilotHKCU = @{
                KeyExists = $true
                ValueExists = $true
                Kind = 'DWord'
                Data = 7
            }
        }
        if ($script:MockNeverCompleteSysMainStop -or $script:MockStopTransitions.ContainsKey($Name)) {
            $script:MockSettings['SysMain'].ServiceStatus = 'StopPending'
            $script:MockSettings['SysMain'].Running = $false
            if ($script:MockStopTransitions.ContainsKey($Name)) {
                $script:MockServiceTransitions[$Name] = @($script:MockStopTransitions[$Name])
                $script:MockStopTransitions.Remove($Name)
            }
        }
        else {
            $script:MockSettings['SysMain'].Running = $false
            $script:MockSettings['SysMain'].ServiceStatus = 'Stopped'
        }
        return
    }
    if ($script:MockStopFailure -eq $Name) {
        throw 'Mock update service stop failure.'
    }
    if ($script:MockNeverCompleteUpdateServices -contains $Name) {
        $script:MockUpdateServices[$Name].Status = [System.ServiceProcess.ServiceControllerStatus]::StopPending
    }
    elseif ($script:MockStopTransitions.ContainsKey($Name)) {
        $script:MockUpdateServices[$Name].Status = [System.ServiceProcess.ServiceControllerStatus]::StopPending
        $script:MockServiceTransitions[$Name] = @($script:MockStopTransitions[$Name])
        $script:MockStopTransitions.Remove($Name)
    }
    else {
        $script:MockUpdateServices[$Name].Status = [System.ServiceProcess.ServiceControllerStatus]::Stopped
    }
}

function Get-Service {
    param([string]$Name, [string]$ErrorAction)
    if ($Name -eq 'SysMain') {
        $statusName = $script:MockSettings.SysMain.ServiceStatus
        if ($script:MockNeverCompleteSysMainStop -and $statusName -eq 'StopPending') {
            $statusName = 'StopPending'
        }
        elseif ($script:MockServiceTransitions.ContainsKey($Name) -and
            $script:MockServiceTransitions[$Name].Count -gt 0) {
            $statusName = [string]$script:MockServiceTransitions[$Name][0]
            $script:MockServiceTransitions[$Name] = @($script:MockServiceTransitions[$Name] | Select-Object -Skip 1)
            $script:MockSettings.SysMain.ServiceStatus = $statusName
            $script:MockSettings.SysMain.Running = ($statusName -eq 'Running')
        }
        return [pscustomobject]@{
            Name = $Name
            Status = [System.ServiceProcess.ServiceControllerStatus]::Parse(
                [System.ServiceProcess.ServiceControllerStatus],
                $statusName
            )
            DependentServices = @($script:MockSysMainDependents)
        }
    }
    if (-not $script:MockUpdateServices.ContainsKey($Name)) {
        return $null
    }
    $service = $script:MockUpdateServices[$Name]
    if ($script:MockNeverCompleteUpdateServices -contains $Name -and
        $service.Status -eq [System.ServiceProcess.ServiceControllerStatus]::StopPending) {
        $service.Status = [System.ServiceProcess.ServiceControllerStatus]::StopPending
    }
    elseif ($script:MockServiceTransitions.ContainsKey($Name) -and
        $script:MockServiceTransitions[$Name].Count -gt 0) {
        $nextStatus = [string]$script:MockServiceTransitions[$Name][0]
        $script:MockServiceTransitions[$Name] = @($script:MockServiceTransitions[$Name] | Select-Object -Skip 1)
        $service.Status = [System.ServiceProcess.ServiceControllerStatus]::Parse(
            [System.ServiceProcess.ServiceControllerStatus],
            $nextStatus
        )
    }
    return [pscustomobject]@{
        Name = $Name
        Status = $service.Status
        DependentServices = @($service.DependentServices)
    }
}

function Test-ExysUpdateCacheDirectory {
    param([string]$Path)
    return $true
}

function Get-ExysUpdateCacheItems {
    param([string]$Path)
    if ($script:MockCacheReadFailure) {
        throw 'Mock cache read failure.'
    }
    return @($script:MockCacheItems)
}

function Remove-ExysUpdateCacheItem {
    param([string]$Path)
    if ($script:MockCacheReadFailure) {
        throw 'Mock cache delete failure.'
    }
    $script:MockCacheItems = @()
}

function Test-ExysRecycleBinCommand {
    return $script:MockRecycleAvailable
}

function Get-ExysRecycleBinDrives {
    return $script:MockRecycleDrives
}

function Clear-ExysRecycleBinDrive {
    param([string]$DriveLetter)
    $script:MockRecycleCalls += $DriveLetter
    if ($script:MockRecycleFailure -eq $DriveLetter) {
        throw 'Mock recycle-bin failure.'
    }
}

function Test-ExysRecycleBinEmpty {
    param($Drive, [string]$Sid)
    return [bool]$script:MockRecycleEmpty[$Drive.Name.Substring(0, 1)]
}

function Reset-TestState {
    $previousStatePath = $script:ExysTestStatePath
    if (Test-Path -LiteralPath $previousStatePath -PathType Leaf) {
        [IO.File]::Delete($previousStatePath)
    }
    $script:ExysTestStatePath = Join-Path $script:TestRoot 'settings-state.json'
    $script:MockCurrentSid = 'S-1-5-21-100-200-300-1001'
    $script:MockSettings = @{
        SysMain = @{
            StartValue = 2
            StartKind = 'DWord'
            DelayedAutoStart = @{ Exists = $true; Kind = 'DWord'; Data = 1 }
            Running = $true
            ServiceStatus = 'Running'
        }
        PowerPlan = '11111111-1111-1111-1111-111111111111'
        CopilotHKCU = @{ KeyExists = $false; ValueExists = $false; Kind = ''; Data = $null }
        CopilotHKLM = @{ KeyExists = $true; ValueExists = $true; Kind = 'DWord'; Data = 0 }
    }
    $script:MockApplyFailure = ''
    $script:MockRollbackFailure = $false
    $script:MockPowerPlans = @()
    $script:MockPowerFailure = ''
    $script:MockStartCalls = 0
    $script:MockUpdateServices = @{}
    $script:MockCacheItems = @()
    $script:MockStopFailure = ''
    $script:MockStartFailure = ''
    $script:MockCacheReadFailure = $false
    $script:MockRecycleAvailable = $true
    $script:MockRecycleDrives = @()
    $script:MockRecycleCalls = @()
    $script:MockRecycleEmpty = @{}
    $script:MockRecycleFailure = ''
    $script:MockInsecureDirectoryAcl = $false
    $script:MockInsecureFileAcl = $false
    $script:MockUnexpectedAclOwner = $false
    $script:MockStateReplaceFailure = $false
    $script:MockPostReplaceAclFailure = $false
    $script:MockUnsafeAclPath = ''
    $script:MockAtomicBackupPath = ''
    $script:MockExternalCopilotBeforeApply = $false
    $script:MockExternalSysMainDuringRollback = $false
    $script:MockSysMainDependents = @()
    $script:MockServiceTransitions = @{}
    $script:MockStopTransitions = @{}
    $script:MockStartTransitions = @{}
    $script:MockNeverCompleteUpdateServices = @()
    $script:MockNeverCompleteSysMainStop = $false
    $script:ExysServiceTimeoutSeconds = 30
}

function New-MockUpdateService {
    param(
        [string]$Name,
        [System.ServiceProcess.ServiceControllerStatus]$Status,
        [object[]]$Dependents = @()
    )
    $script:MockUpdateServices[$Name] = @{
        Status = $Status
        DependentServices = $Dependents
    }
}

$script:TestFailures = 0

Invoke-Test 'valid state round-trips through JSON' {
    Reset-TestState
    $state = New-ExysState $script:MockCurrentSid
    $state.Items['CopilotHKCU'] = @{
        Original = @{ KeyExists = $true; ValueExists = $true; Kind = 'ExpandString'; Data = '%TEMP%' }
        Expected = @{ KeyExists = $true; ValueExists = $true; Kind = 'DWord'; Data = 1 }
        Status = 'Pending'
    }
    Write-ExysState -Path $script:ExysTestStatePath -State $state -CreateNew
    $read = Read-ExysState $script:ExysTestStatePath
    Assert-True (Test-ExysStateStructure $read) 'Read state failed structural validation.'
    Assert-Equal $read.Items.CopilotHKCU.Original.Data '%TEMP%' 'Registry data did not round-trip.'
}

Invoke-Test 'existing backup cannot be overwritten as new' {
    Reset-TestState
    $state = New-ExysState $script:MockCurrentSid
    Write-ExysState -Path $script:ExysTestStatePath -State $state -CreateNew
    $thrown = $false
    try {
        Write-ExysState -Path $script:ExysTestStatePath -State $state -CreateNew
    }
    catch {
        $thrown = $true
    }
    Assert-True $thrown 'CreateNew accepted an existing state file.'
}

Invoke-Test 'backup write failure prevents settings mutation' {
    Reset-TestState
    $blockedPath = Join-Path $script:TestRoot 'state-is-a-directory'
    [void][IO.Directory]::CreateDirectory($blockedPath)
    $script:ExysTestStatePath = $blockedPath
    Assert-Equal (Invoke-ExysApply -Names @('SysMain')) 4 'Backup write failure returned the wrong result.'
    Assert-Equal $script:MockSettings.SysMain.StartValue 2 'SysMain changed without a durable backup.'
    Assert-True $script:MockSettings.SysMain.Running 'SysMain was stopped without a durable backup.'
}

Invoke-Test 'insecure state directory ACL prevents backup and settings changes' {
    Reset-TestState
    $script:MockInsecureDirectoryAcl = $true
    Assert-Equal (Invoke-ExysApply -Names @('SysMain')) 4 'Unsafe directory ACL was not rejected.'
    Assert-Equal $script:MockSettings.SysMain.StartValue 2 'SysMain changed despite an unsafe state-directory ACL.'
    Assert-True $script:MockSettings.SysMain.Running 'SysMain was stopped despite an unsafe state-directory ACL.'
    Assert-True (-not (Test-Path -LiteralPath $script:ExysTestStatePath)) 'State was created in a directory with an unsafe ACL.'
}

Invoke-Test 'unexpected state-directory owner is rejected' {
    Reset-TestState
    $script:MockUnexpectedAclOwner = $true
    Assert-Equal (Invoke-ExysApply -Names @('SysMain')) 4 'Unexpected directory owner was not rejected.'
    Assert-True $script:MockSettings.SysMain.Running 'Unexpected directory owner allowed SysMain to be changed.'
    Assert-True (-not (Test-Path -LiteralPath $script:ExysTestStatePath)) 'State was created under an unexpected owner.'
}

Invoke-Test 'preexisting state file with an insecure ACL is rejected without repair' {
    Reset-TestState
    $state = New-ExysState $script:MockCurrentSid
    Write-ExysState -Path $script:ExysTestStatePath -State $state -CreateNew
    $originalContent = [IO.File]::ReadAllText($script:ExysTestStatePath)
    $script:MockInsecureFileAcl = $true
    Assert-Equal (Invoke-ExysRestore) 4 'Preexisting insecure state-file ACL was not rejected.'
    Assert-Equal ([IO.File]::ReadAllText($script:ExysTestStatePath)) $originalContent 'Unsafe preexisting state file was modified.'
    Assert-Equal $script:MockSettings.SysMain.StartValue 2 'Unsafe state-file ACL allowed a settings change.'
}

Invoke-Test 'failed atomic replacement retains the prior recoverable state' {
    Reset-TestState
    $state = New-ExysState $script:MockCurrentSid
    Write-ExysState -Path $script:ExysTestStatePath -State $state -CreateNew
    $originalContent = [IO.File]::ReadAllText($script:ExysTestStatePath)
    $script:MockStateReplaceFailure = $true
    Assert-Equal (Invoke-ExysApply -Names @('SysMain')) 4 'Atomic replacement failure returned the wrong result.'
    Assert-Equal ([IO.File]::ReadAllText($script:ExysTestStatePath)) $originalContent 'Atomic failure replaced the previous state.'
    Assert-Equal (Read-ExysState $script:ExysTestStatePath).Items.Count 0 'Previous state could not be read after atomic failure.'
    Assert-Equal $script:MockSettings.SysMain.StartValue 2 'Atomic failure changed SysMain.'
}

Invoke-Test 'unsafe replacement ACL restores the previous state file' {
    Reset-TestState
    $state = New-ExysState $script:MockCurrentSid
    Write-ExysState -Path $script:ExysTestStatePath -State $state -CreateNew
    $originalContent = [IO.File]::ReadAllText($script:ExysTestStatePath)
    $script:MockPostReplaceAclFailure = $true
    Assert-Equal (Invoke-ExysApply -Names @('SysMain')) 4 'Unsafe post-replacement ACL was not reported.'
    Assert-Equal ([IO.File]::ReadAllText($script:ExysTestStatePath)) $originalContent 'Previous state was not restored after post-replacement ACL failure.'
    Assert-Equal (Read-ExysState $script:ExysTestStatePath).Items.Count 0 'Restored previous state is not readable.'
    Assert-Equal $script:MockSettings.SysMain.StartValue 2 'ACL failure changed SysMain.'
}

Invoke-Test 'missing backup is reported as ignored rather than an internal error' {
    Reset-TestState
    Assert-Equal (Invoke-ExysDescribeState) 2 'Missing backup description did not return the ignored code.'
    Assert-Equal (Invoke-ExysRestore) 2 'Missing backup restore did not return the ignored code.'
}

Invoke-Test 'corrupt state is rejected without system changes' {
    Reset-TestState
    [IO.File]::WriteAllText($script:ExysTestStatePath, '{ invalid json')
    $code = Invoke-ExysRestore
    Assert-Equal $code 4 'Corrupt state returned the wrong result.'
    Assert-Equal $script:MockSettings.SysMain.StartValue 2 'Corrupt state changed SysMain.'
}

Invoke-Test 'SysMain restore recovers delayed automatic start and running state' {
    Reset-TestState
    $code = Invoke-ExysApply -Names @('SysMain')
    Assert-Equal $code 0 'SysMain apply mock did not succeed.'
    $saved = Read-ExysState $script:ExysTestStatePath
    Assert-Equal $saved.Items.SysMain.Original.DelayedAutoStart.Data 1 'Delayed-auto-start baseline was not saved.'
    $code = Invoke-ExysRestore
    Assert-Equal $code 0 'SysMain restore did not succeed.'
    Assert-Equal $script:MockSettings.SysMain.StartValue 2 'Original startup type was not restored.'
    Assert-Equal $script:MockSettings.SysMain.DelayedAutoStart.Data 1 'Delayed-auto-start value was not restored.'
    Assert-True $script:MockSettings.SysMain.Running 'Originally running SysMain was not restarted.'
    Assert-True (-not (Test-Path -LiteralPath $script:ExysTestStatePath)) 'Restored state file was not removed.'
}

Invoke-Test 'SysMain originally stopped remains stopped' {
    Reset-TestState
    $script:MockSettings.SysMain.StartValue = 3
    $script:MockSettings.SysMain.Running = $false
    $script:MockSettings.SysMain.ServiceStatus = 'Stopped'
    $code = Invoke-ExysApply -Names @('SysMain')
    Assert-Equal $code 0 'SysMain apply mock did not succeed.'
    $code = Invoke-ExysRestore
    Assert-Equal $code 0 'SysMain restore did not succeed.'
    Assert-Equal $script:MockSettings.SysMain.StartValue 3 'Original manual startup type was not restored.'
    Assert-True (-not $script:MockSettings.SysMain.Running) 'Originally stopped SysMain was started.'
    Assert-Equal $script:MockStartCalls 0 'Start-Service was called for an originally stopped service.'
}

Invoke-Test 'SysMain waits for a delayed StopPending transition' {
    Reset-TestState
    $script:MockStopTransitions.SysMain = @('StopPending', 'StopPending', 'Stopped')
    Assert-Equal (Invoke-ExysApply -Names @('SysMain')) 0 'Slow SysMain stop did not finish successfully.'
    Assert-Equal $script:MockSettings.SysMain.ServiceStatus 'Stopped' 'SysMain was not confirmed stopped after the pending transition.'
    $script:MockStartTransitions.SysMain = @('StartPending', 'Running')
    Assert-Equal (Invoke-ExysRestore) 0 'SysMain did not restore after a delayed transition.'
    Assert-True $script:MockSettings.SysMain.Running 'SysMain was not returned to its original running state.'
}

Invoke-Test 'SysMain waits for an initially pending service before creating its backup' {
    Reset-TestState
    $script:MockSettings.SysMain.Running = $false
    $script:MockSettings.SysMain.ServiceStatus = 'StartPending'
    $script:MockServiceTransitions.SysMain = @('StartPending', 'Running')
    Assert-Equal (Invoke-ExysApply -Names @('SysMain')) 0 'SysMain initial pending state was not resolved.'
    Assert-True (Read-ExysState $script:ExysTestStatePath).Items.SysMain.Original.Running 'Backup did not capture the confirmed original running state.'
    Assert-Equal (Invoke-ExysRestore) 0 'SysMain did not restore after resolving its initial pending state.'
}

Invoke-Test 'SysMain stop timeout retains recovery state without accepting a pending state' {
    Reset-TestState
    $script:ExysServiceTimeoutSeconds = 0.05
    $script:MockNeverCompleteSysMainStop = $true
    Assert-Equal (Invoke-ExysApply -Names @('SysMain')) 3 'SysMain stop timeout was not reported as partial.'
    Assert-True (Test-Path -LiteralPath $script:ExysTestStatePath -PathType Leaf) 'Timeout discarded SysMain recovery data.'
    Assert-Equal $script:MockSettings.SysMain.ServiceStatus 'StopPending' 'Mock did not preserve the pending state.'
    $script:MockNeverCompleteSysMainStop = $false
    $script:MockSettings.SysMain.ServiceStatus = 'Stopped'
    $script:MockSettings.SysMain.Running = $false
    Assert-Equal (Invoke-ExysRestore) 0 'SysMain could not recover after its transition completed.'
    Assert-True $script:MockSettings.SysMain.Running 'SysMain remained stopped after later recovery.'
}

Invoke-Test 'originally running disabled SysMain is restored without starting it disabled' {
    Reset-TestState
    $script:MockSettings.SysMain.StartValue = 4
    Assert-Equal (Invoke-ExysApply -Names @('SysMain')) 0 'SysMain apply mock did not succeed.'
    Assert-Equal (Invoke-ExysRestore) 0 'SysMain restore did not succeed.'
    Assert-Equal $script:MockSettings.SysMain.StartValue 4 'Disabled startup type was not restored.'
    Assert-True $script:MockSettings.SysMain.Running 'Originally running disabled SysMain was not restarted.'
    Assert-Equal $script:MockStartCalls 1 'SysMain did not use exactly one safe restart.'
}

Invoke-Test 'existing Ultimate Performance plan is reused and retained' {
    Reset-TestState
    $script:MockPowerPlans = @('e9a42b02-d5df-448d-aa00-03f14749eb61')
    Assert-Equal (Invoke-ExysApply -Names @('PowerPlan')) 0 'Power plan apply failed.'
    $saved = Read-ExysState $script:ExysTestStatePath
    Assert-Equal $saved.Items.PowerPlan.CreatedGuid '' 'An existing plan was incorrectly marked as ExysClean-created.'
    Assert-Equal (Invoke-ExysRestore) 0 'Power plan restore failed.'
    Assert-Equal $script:MockSettings.PowerPlan '11111111-1111-1111-1111-111111111111' 'Original active plan was not restored.'
    Assert-Equal $script:MockPowerPlans.Count 1 'A preexisting plan was removed or duplicated.'
}

Invoke-Test 'created energy plan is deleted only after restoring the original' {
    Reset-TestState
    $script:MockPowerPlans = @('22222222-2222-2222-2222-222222222222')
    Assert-Equal (Invoke-ExysApply -Names @('PowerPlan')) 0 'Power plan apply failed.'
    $saved = Read-ExysState $script:ExysTestStatePath
    $createdGuid = $saved.Items.PowerPlan.CreatedGuid
    Assert-True ($createdGuid -match '^[0-9a-fA-F-]{36}$') 'Created plan GUID was not saved.'
    Assert-True ($script:MockPowerPlans -contains $createdGuid) 'Created plan was not recorded in the mock.'
    Assert-Equal (Invoke-ExysRestore) 0 'Power plan restore failed.'
    Assert-Equal $script:MockSettings.PowerPlan '11111111-1111-1111-1111-111111111111' 'Original plan was not made active before cleanup.'
    Assert-True ($script:MockPowerPlans -notcontains $createdGuid) 'ExysClean-created plan was not removed.'
    Assert-True ($script:MockPowerPlans -contains '22222222-2222-2222-2222-222222222222') 'A preexisting plan was removed.'
}

Invoke-Test 'failed created-plan deletion preserves state for safe retry' {
    Reset-TestState
    $script:MockPowerFailure = 'Delete'
    Assert-Equal (Invoke-ExysApply -Names @('PowerPlan')) 0 'Power plan apply failed.'
    $saved = Read-ExysState $script:ExysTestStatePath
    $createdGuid = $saved.Items.PowerPlan.CreatedGuid
    Assert-Equal (Invoke-ExysRestore) 3 'Failed created-plan deletion was not classified as partial.'
    Assert-True (Test-Path -LiteralPath $script:ExysTestStatePath -PathType Leaf) 'Backup was discarded after plan deletion failure.'
    Assert-Equal $script:MockSettings.PowerPlan '11111111-1111-1111-1111-111111111111' 'Original plan was not restored before deletion failed.'
    $script:MockPowerFailure = ''
    Assert-Equal (Invoke-ExysRestore) 0 'Created plan could not be removed on retry.'
    Assert-True ($script:MockPowerPlans -notcontains $createdGuid) 'Created plan remained after successful retry.'
}

Invoke-Test 'Copilot absent value restores absence and removes only an empty new key' {
    Reset-TestState
    $code = Invoke-ExysApply -Names @('CopilotHKCU')
    Assert-Equal $code 0 'Copilot apply mock did not succeed.'
    $code = Invoke-ExysRestore
    Assert-Equal $code 0 'Copilot restore did not succeed.'
    Assert-True (-not $script:MockSettings.CopilotHKCU.KeyExists) 'An originally absent key was not removed in the mock.'
    Assert-True (-not $script:MockSettings.CopilotHKCU.ValueExists) 'An originally absent value was not removed.'
}

Invoke-Test 'Copilot existing value restores original kind and data' {
    Reset-TestState
    $script:MockSettings.CopilotHKCU = @{
        KeyExists = $true
        ValueExists = $true
        Kind = 'ExpandString'
        Data = '%SystemRoot%'
    }
    $code = Invoke-ExysApply -Names @('CopilotHKCU')
    Assert-Equal $code 0 'Copilot apply mock did not succeed.'
    $code = Invoke-ExysRestore
    Assert-Equal $code 0 'Copilot restore did not succeed.'
    Assert-Equal $script:MockSettings.CopilotHKCU.Kind 'ExpandString' 'Registry kind was not preserved.'
    Assert-Equal $script:MockSettings.CopilotHKCU.Data '%SystemRoot%' 'Registry data was not preserved exactly.'
}

Invoke-Test 'Copilot HKLM restores an existing binary value and an empty existing key' {
    Reset-TestState
    $script:MockSettings.CopilotHKLM = @{
        KeyExists = $true
        ValueExists = $true
        Kind = 'Binary'
        Data = [byte[]]@(1, 7, 255)
    }
    Assert-Equal (Invoke-ExysApply -Names @('CopilotHKLM')) 0 'HKLM Copilot apply did not succeed.'
    Assert-Equal (Invoke-ExysRestore) 0 'HKLM Copilot restore did not succeed.'
    Assert-True $script:MockSettings.CopilotHKLM.KeyExists 'An originally existing HKLM key was removed.'
    Assert-Equal $script:MockSettings.CopilotHKLM.Kind 'Binary' 'HKLM REG_BINARY kind was not restored.'
    Assert-Equal ($script:MockSettings.CopilotHKLM.Data -join ',') '1,7,255' 'HKLM REG_BINARY bytes were not restored.'

    $script:MockSettings.CopilotHKLM = @{
        KeyExists = $true
        ValueExists = $false
        Kind = ''
        Data = $null
    }
    Assert-Equal (Invoke-ExysApply -Names @('CopilotHKLM')) 0 'HKLM missing-value apply did not succeed.'
    Assert-Equal (Invoke-ExysRestore) 0 'HKLM missing-value restore did not succeed.'
    Assert-True $script:MockSettings.CopilotHKLM.KeyExists 'An originally existing empty HKLM key was removed.'
    Assert-True (-not $script:MockSettings.CopilotHKLM.ValueExists) 'A nonexistent HKLM value was created during restore.'
}

Invoke-Test 'registry binary and multi-string values retain their CLR array types' {
    Reset-TestState
    $binary = ConvertTo-ExysRegistryData 'Binary' @(1, 2, 255)
    $multiString = ConvertTo-ExysRegistryData 'MultiString' @('first', 'second')
    Assert-True ($binary -is [byte[]]) 'REG_BINARY data was not returned as a byte array.'
    Assert-True ($multiString -is [string[]]) 'REG_MULTI_SZ data was not returned as a string array.'
    Assert-Equal ($binary -join ',') '1,2,255' 'REG_BINARY data changed during conversion.'
    Assert-Equal ($multiString -join ',') 'first,second' 'REG_MULTI_SZ data changed during conversion.'
}

Invoke-Test 'independent Copilot edit is preserved and backup retained' {
    Reset-TestState
    $code = Invoke-ExysApply -Names @('CopilotHKCU')
    Assert-Equal $code 0 'Copilot apply mock did not succeed.'
    $script:MockSettings.CopilotHKCU.Data = 7
    $code = Invoke-ExysRestore
    Assert-Equal $code 3 'Conflicting restore was not classified as partial.'
    Assert-Equal $script:MockSettings.CopilotHKCU.Data 7 'Independent registry edit was overwritten.'
    Assert-True (Test-Path -LiteralPath $script:ExysTestStatePath -PathType Leaf) 'Backup was not retained after a conflict.'
}

Invoke-Test 'external edit after backup but before item application is not rolled back' {
    Reset-TestState
    $script:MockExternalCopilotBeforeApply = $true
    $code = Invoke-ExysApply -Names @('SysMain', 'CopilotHKCU')
    Assert-Equal $code 3 'External edit during the multi-item apply was not reported as partial.'
    Assert-Equal $script:MockSettings.CopilotHKCU.Data 7 'External Copilot edit was overwritten by rollback.'
    Assert-Equal $script:MockSettings.SysMain.StartValue 2 'Unrelated successfully applied SysMain item was not rolled back.'
    Assert-True $script:MockSettings.SysMain.Running 'SysMain was not restored after the external edit.'
    $saved = Read-ExysState $script:ExysTestStatePath
    Assert-True $saved.Items.ContainsKey('CopilotHKCU') 'Recovery backup for the conflicting item was lost.'
    Assert-True (-not $saved.Items.ContainsKey('SysMain')) 'Successfully rolled-back SysMain remained pending.'
}

Invoke-Test 'external edit during rollback is preserved and later recovery is possible' {
    Reset-TestState
    $script:MockApplyFailure = 'CopilotHKCU'
    $script:MockExternalSysMainDuringRollback = $true
    $code = Invoke-ExysApply -Names @('SysMain', 'CopilotHKCU')
    Assert-Equal $code 3 'External edit during rollback was not reported as partial.'
    Assert-Equal $script:MockSettings.SysMain.StartValue 3 'Rollback overwrote an independent SysMain edit.'
    $saved = Read-ExysState $script:ExysTestStatePath
    Assert-True $saved.Items.ContainsKey('SysMain') 'Pending SysMain recovery data was discarded.'
    $script:MockSettings.SysMain.StartValue = 4
    $script:MockApplyFailure = ''
    $script:MockExternalSysMainDuringRollback = $false
    Assert-Equal (Invoke-ExysRestore) 0 'A later restore could not recover from the known ExysClean state.'
    Assert-Equal $script:MockSettings.SysMain.StartValue 2 'Later recovery did not restore the original startup type.'
    Assert-True $script:MockSettings.SysMain.Running 'Later recovery did not restore the original running state.'
}

Invoke-Test 'backup for one item is preserved when another item is added' {
    Reset-TestState
    Assert-Equal (Invoke-ExysApply -Names @('SysMain')) 0 'Initial apply failed.'
    Assert-Equal (Invoke-ExysApply -Names @('CopilotHKCU')) 0 'Second item apply failed.'
    $saved = Read-ExysState $script:ExysTestStatePath
    Assert-Equal $saved.Items.SysMain.Original.StartValue 2 'The first baseline was overwritten.'
    Assert-True $saved.Items.ContainsKey('CopilotHKCU') 'The second backup item was not added.'
}

Invoke-Test 'reapplying an item with a pending backup is refused' {
    Reset-TestState
    Assert-Equal (Invoke-ExysApply -Names @('SysMain')) 0 'Initial apply failed.'
    Assert-Equal (Invoke-ExysApply -Names @('SysMain')) 2 'Repeated apply was not refused.'
    $saved = Read-ExysState $script:ExysTestStatePath
    Assert-Equal $saved.Items.SysMain.Original.StartValue 2 'Repeated apply changed the saved baseline.'
}

Invoke-Test 'partial apply rolls back already changed items' {
    Reset-TestState
    $script:MockApplyFailure = 'CopilotHKCU'
    $code = Invoke-ExysApply -Names @('SysMain', 'CopilotHKCU')
    Assert-Equal $code 2 'Rolled-back apply returned the wrong code.'
    Assert-Equal $script:MockSettings.SysMain.StartValue 2 'SysMain rollback did not restore the original startup type.'
    Assert-True $script:MockSettings.SysMain.Running 'SysMain rollback did not restore the original running state.'
    Assert-True (-not (Test-Path -LiteralPath $script:ExysTestStatePath)) 'Successful rollback left a pending backup.'
}

Invoke-Test 'SysMain partial apply is rolled back using journaled progress' {
    Reset-TestState
    $script:MockApplyFailure = 'SysMain'
    Assert-Equal (Invoke-ExysApply -Names @('SysMain')) 2 'Partial SysMain application was not classified as rolled back.'
    Assert-Equal $script:MockSettings.SysMain.StartValue 2 'Partial SysMain apply did not restore startup type.'
    Assert-True $script:MockSettings.SysMain.Running 'Partial SysMain apply did not restore its running state.'
    Assert-True (-not (Test-Path -LiteralPath $script:ExysTestStatePath)) 'Successful SysMain rollback retained a backup.'
}

Invoke-Test 'failed rollback preserves state for later recovery' {
    Reset-TestState
    $script:MockApplyFailure = 'CopilotHKCU'
    $script:MockRollbackFailure = $true
    $code = Invoke-ExysApply -Names @('SysMain', 'CopilotHKCU')
    Assert-Equal $code 3 'Failed rollback was not classified as partial.'
    Assert-True (Test-Path -LiteralPath $script:ExysTestStatePath -PathType Leaf) 'Failed rollback did not preserve the backup.'
    $saved = Read-ExysState $script:ExysTestStatePath
    Assert-True $saved.Items.ContainsKey('SysMain') 'Recovery state for SysMain is missing.'
    $script:MockApplyFailure = ''
    $script:MockRollbackFailure = $false
    Assert-Equal (Invoke-ExysRestore) 0 'Preserved state could not recover after the mock failure cleared.'
}

Invoke-Test 'backup belonging to another SID is never applied' {
    Reset-TestState
    Assert-Equal (Invoke-ExysApply -Names @('SysMain')) 0 'Initial apply failed.'
    $script:MockCurrentSid = 'S-1-5-21-400-500-600-1002'
    Assert-Equal (Invoke-ExysRestore) 4 'Wrong-user state was not rejected.'
    Assert-Equal $script:MockSettings.SysMain.StartValue 4 'Wrong-user restore changed SysMain.'
    Assert-True (Test-Path -LiteralPath $script:ExysTestStatePath -PathType Leaf) 'Wrong-user backup was removed.'
}

Invoke-Test 'Recycle Bin uses current-user drive calls and reports partial results' {
    Reset-TestState
    $script:MockRecycleDrives = @(
        [pscustomobject]@{ Name = 'C:\' },
        [pscustomobject]@{ Name = 'D:\' }
    )
    $script:MockRecycleEmpty = @{ C = $true; D = $false }
    $code = Invoke-ExysClearRecycleBin
    Assert-Equal $code 3 'Residual Recycle Bin items were not classified as partial.'
    Assert-Equal ($script:MockRecycleCalls -join ',') 'C,D' 'Not all available drives were passed to the per-user operation.'
}

Invoke-Test 'missing Clear-RecycleBin fails without a destructive fallback' {
    Reset-TestState
    $script:MockRecycleAvailable = $false
    $script:MockRecycleDrives = @([pscustomobject]@{ Name = 'C:\' })
    Assert-Equal (Invoke-ExysClearRecycleBin) 2 'Unavailable PowerShell cmdlet was not reported as failure.'
    Assert-Equal $script:MockRecycleCalls.Count 0 'Fallback operation ran without Clear-RecycleBin.'
}

Invoke-Test 'cache cleanup restores only originally running services' {
    Reset-TestState
    New-MockUpdateService 'wuauserv' ([System.ServiceProcess.ServiceControllerStatus]::Running)
    New-MockUpdateService 'bits' ([System.ServiceProcess.ServiceControllerStatus]::Stopped)
    New-MockUpdateService 'dosvc' ([System.ServiceProcess.ServiceControllerStatus]::Running)
    $script:MockCacheItems = @([pscustomobject]@{ Name = 'cache-entry'; FullName = 'mock\cache-entry' })
    $code = Invoke-ExysClearUpdateCache
    Assert-Equal $code 0 'Mock cache operation did not succeed.'
    Assert-Equal $script:MockUpdateServices.wuauserv.Status ([System.ServiceProcess.ServiceControllerStatus]::Running) 'wuauserv was not restored.'
    Assert-Equal $script:MockUpdateServices.bits.Status ([System.ServiceProcess.ServiceControllerStatus]::Stopped) 'Originally stopped BITS was started.'
    Assert-Equal $script:MockUpdateServices.dosvc.Status ([System.ServiceProcess.ServiceControllerStatus]::Running) 'DoSvc was not restored.'
}

Invoke-Test 'Windows Update service waits for a delayed stop transition' {
    Reset-TestState
    New-MockUpdateService 'wuauserv' ([System.ServiceProcess.ServiceControllerStatus]::Running)
    $script:MockStopTransitions.wuauserv = @('StopPending', 'StopPending', 'Stopped')
    $script:MockStartTransitions.wuauserv = @('StartPending', 'Running')
    Assert-Equal (Invoke-ExysClearUpdateCache) 0 'Delayed Windows Update service stop did not complete.'
    Assert-Equal $script:MockUpdateServices.wuauserv.Status ([System.ServiceProcess.ServiceControllerStatus]::Running) 'Originally active service was not restored after a delayed stop.'
}

Invoke-Test 'Windows Update service waits for an initially pending state' {
    Reset-TestState
    New-MockUpdateService 'wuauserv' ([System.ServiceProcess.ServiceControllerStatus]::StartPending)
    $script:MockServiceTransitions.wuauserv = @('StartPending', 'Running')
    Assert-Equal (Invoke-ExysClearUpdateCache) 0 'Initial Windows Update service pending state was not resolved.'
    Assert-Equal $script:MockUpdateServices.wuauserv.Status ([System.ServiceProcess.ServiceControllerStatus]::Running) 'Originally active pending service was not restored.'
}

Invoke-Test 'Windows Update service timeout attempts restoration of originally active service' {
    Reset-TestState
    $script:ExysServiceTimeoutSeconds = 0.05
    New-MockUpdateService 'wuauserv' ([System.ServiceProcess.ServiceControllerStatus]::Running)
    $script:MockNeverCompleteUpdateServices = @('wuauserv')
    Assert-Equal (Invoke-ExysClearUpdateCache) 2 'Service timeout with successful state restoration returned the wrong code.'
    Assert-Equal $script:MockUpdateServices.wuauserv.Status ([System.ServiceProcess.ServiceControllerStatus]::Running) 'Timed-out stop did not attempt to restore the originally active service.'
}

Invoke-Test 'active dependent service prevents cache service interruption' {
    Reset-TestState
    $dependent = [pscustomobject]@{
        Name = 'ExternalDependent'
        Status = [System.ServiceProcess.ServiceControllerStatus]::Running
    }
    New-MockUpdateService 'wuauserv' ([System.ServiceProcess.ServiceControllerStatus]::Running) @($dependent)
    New-MockUpdateService 'bits' ([System.ServiceProcess.ServiceControllerStatus]::Stopped)
    $code = Invoke-ExysClearUpdateCache
    Assert-Equal $code 3 'Active dependent did not produce a partial/ignored result.'
    Assert-Equal $script:MockUpdateServices.wuauserv.Status ([System.ServiceProcess.ServiceControllerStatus]::Running) 'A service with active dependents was stopped.'
}

Invoke-Test 'cache read failure still restores services' {
    Reset-TestState
    New-MockUpdateService 'wuauserv' ([System.ServiceProcess.ServiceControllerStatus]::Running)
    $script:MockCacheReadFailure = $true
    $code = Invoke-ExysClearUpdateCache
    Assert-Equal $code 2 'Cache access failure returned the wrong code.'
    Assert-Equal $script:MockUpdateServices.wuauserv.Status ([System.ServiceProcess.ServiceControllerStatus]::Running) 'Service was left stopped after cache read failure.'
}

Invoke-Test 'service restore failure is classified partial' {
    Reset-TestState
    New-MockUpdateService 'wuauserv' ([System.ServiceProcess.ServiceControllerStatus]::Running)
    $script:MockStartFailure = 'wuauserv'
    $code = Invoke-ExysClearUpdateCache
    Assert-Equal $code 3 'Service restore failure was not classified as partial.'
    Assert-Equal $script:MockUpdateServices.wuauserv.Status ([System.ServiceProcess.ServiceControllerStatus]::Stopped) 'Mock did not preserve the failed restoration state.'
}

$failures = $script:TestFailures
[IO.Directory]::Delete($script:TestRoot, $true)
if ($failures -gt 0) {
    Write-Host "$failures test(s) failed."
    exit 1
}
Write-Host 'All ExysClean helper tests passed.'
exit 0
