$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.ServiceProcess
$helper = Join-Path (Split-Path -Parent $PSScriptRoot) 'ExysClean.Settings.ps1'
. $helper
$script:RealSetExysSetting = (Get-Command Set-ExysSetting -CommandType Function).ScriptBlock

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

function Ensure-ExysStateDirectory {
    param([string]$Path)
    $directory = Split-Path -Parent $Path
    if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
        [void][IO.Directory]::CreateDirectory($directory)
    }
}

function Get-ExysCurrentSid {
    return $script:MockCurrentSid
}

function Get-ExysSysMainSnapshot {
    return (ConvertTo-ExysPlainData $script:MockSettings['SysMain'])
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
    $script:MockSettings["Copilot$Hive"] = ConvertTo-ExysPlainData $Snapshot
}

function Set-ExysServiceStartType {
    param([int]$StartValue)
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
        $script:MockSettings['SysMain'].Running = $true
        return
    }
    if ($script:MockStartFailure -eq $Name) {
        throw 'Mock update service start failure.'
    }
    $script:MockUpdateServices[$Name].Status = [System.ServiceProcess.ServiceControllerStatus]::Running
}

function Stop-Service {
    param([string]$Name, [string]$ErrorAction)
    if ($Name -eq 'SysMain') {
        $script:MockSettings['SysMain'].Running = $false
        return
    }
    if ($script:MockStopFailure -eq $Name) {
        throw 'Mock update service stop failure.'
    }
    $script:MockUpdateServices[$Name].Status = [System.ServiceProcess.ServiceControllerStatus]::Stopped
}

function Get-Service {
    param([string]$Name, [string]$ErrorAction)
    if (-not $script:MockUpdateServices.ContainsKey($Name)) {
        return $null
    }
    $service = $script:MockUpdateServices[$Name]
    return [pscustomobject]@{
        Name = $Name
        Status = $service.Status
        DependentServices = @($service.DependentServices)
    }
}

function Set-ExysSetting {
    param(
        [string]$Name,
        [System.Collections.IDictionary]$Entry,
        [System.Collections.IDictionary]$State,
        [string]$Path
    )
    if ($script:MockApplyFailure -eq $Name) {
        throw 'Mock application failure.'
    }
    if ($Name -eq 'PowerPlan') {
        & $script:RealSetExysSetting @PSBoundParameters
        return
    }
    $script:MockSettings[$Name] = ConvertTo-ExysPlainData $Entry.Expected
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
    $code = Invoke-ExysApply -Names @('SysMain')
    Assert-Equal $code 0 'SysMain apply mock did not succeed.'
    $code = Invoke-ExysRestore
    Assert-Equal $code 0 'SysMain restore did not succeed.'
    Assert-Equal $script:MockSettings.SysMain.StartValue 3 'Original manual startup type was not restored.'
    Assert-True (-not $script:MockSettings.SysMain.Running) 'Originally stopped SysMain was started.'
    Assert-Equal $script:MockStartCalls 0 'Start-Service was called for an originally stopped service.'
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
