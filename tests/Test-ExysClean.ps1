$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.ServiceProcess
$helper = Join-Path (Split-Path -Parent $PSScriptRoot) 'ExysClean.Settings.ps1'
. $helper

$script:ProductionRecycleSnapshot = (Get-Command Get-ExysRecycleBinSnapshot).ScriptBlock
$script:ProductionChkdskProcess = (Get-Command Invoke-ExysChkdskProcess).ScriptBlock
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
$script:MockRecycleSnapshots = @{}
$script:MockRecycleSnapshotIndexes = @{}
$script:MockRecycleSids = @()
$script:MockRecycleEnumerationFailurePath = ''
$script:MockRecycleFailure = ''
$script:MockChkdskProcessResult = $null
$script:MockChkdskDirtyStates = @()
$script:MockChkdskDirtyIndex = 0
$script:MockRebootSnapshot = $null
$script:MockRebootSnapshotFailure = $false
$script:MockTempRemoveFailurePath = ''
$script:MockTempRemoveFailure = $null
$script:MockTempEnumerationFailurePath = ''
$script:MockTempReparsePath = ''
$script:MockTempInjectedEntry = ''
$script:MockTempInjectedEntryUsed = $false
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
$script:MockChkdskStartOk = $true
$script:MockChkdskStdoutReadFailures = 0
$script:MockChkdskStderrReadFailures = 0
$script:MockChkdskStdinWriteFails = $false
$script:MockChkdskStdinFlushFails = $false
$script:MockChkdskWaitFailures = 0
$script:MockChkdskExitCodeFails = $false
$script:MockChkdskExitCode = 0
$script:MockChkdskEvents = @()
$script:MockChkdskProcessInstance = $null
$script:MockChkdskDisposed = $false
$script:MockChkdskUseRealProcess = $false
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

function Get-ExysRecycleBinSnapshot {
    param($Drive, [string]$Sid)
    $script:MockRecycleSids += $Sid
    $letter = $Drive.Name.Substring(0, 1)
    if (-not $script:MockRecycleSnapshots.ContainsKey($letter)) {
        return @{ State = 'Unknown'; Count = 0 }
    }
    $snapshots = @($script:MockRecycleSnapshots[$letter])
    $index = 0
    if ($script:MockRecycleSnapshotIndexes.ContainsKey($letter)) {
        $index = $script:MockRecycleSnapshotIndexes[$letter]
    }
    $script:MockRecycleSnapshotIndexes[$letter] = $index + 1
    if ($index -ge $snapshots.Count) {
        $index = $snapshots.Count - 1
    }
    if ($snapshots[$index] -is [Exception]) {
        throw $snapshots[$index]
    }
    return $snapshots[$index]
}

function Get-ExysRecycleBinEntries {
    param([string]$Path)
    if ($Path -eq $script:MockRecycleEnumerationFailurePath) {
        throw [UnauthorizedAccessException]::new('Recycle Bin enumeration denied.')
    }
    return [IO.Directory]::GetFileSystemEntries($Path)
}

function Get-ExysVolumeDirtyState {
    param([string]$Drive)
    if ($script:MockChkdskDirtyIndex -ge $script:MockChkdskDirtyStates.Count) {
        return $null
    }
    $result = $script:MockChkdskDirtyStates[$script:MockChkdskDirtyIndex]
    $script:MockChkdskDirtyIndex++
    return $result
}

function Invoke-ExysChkdskProcess {
    param([string]$Drive, [switch]$ScheduleOnReboot)
    return $script:MockChkdskProcessResult
}

function Get-ExysRebootPendingSnapshot {
    if ($script:MockRebootSnapshotFailure) {
        throw 'Mock registry query failure.'
    }
    return $script:MockRebootSnapshot
}

function Test-MockTempPathMatch {
    param([string]$Actual, [string]$Expected)
    if (-not $Expected) {
        return $false
    }
    return ([IO.Path]::GetFileName($Actual) -eq [IO.Path]::GetFileName($Expected) -and
        [IO.Path]::GetFileName([IO.Path]::GetDirectoryName($Actual)) -eq
        [IO.Path]::GetFileName([IO.Path]::GetDirectoryName($Expected)))
}

function Get-ExysTempPathAttributes {
    param([string]$Path)
    if (Test-MockTempPathMatch $Path $script:MockTempReparsePath) {
        return ([IO.FileAttributes]::Directory -bor [IO.FileAttributes]::ReparsePoint)
    }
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

function Get-ExysTempPathEntries {
    param([string]$Path)
    if (Test-MockTempPathMatch $Path $script:MockTempEnumerationFailurePath) {
        throw [UnauthorizedAccessException]::new('Enumeration access denied.')
    }
    $entries = @([IO.Directory]::GetFileSystemEntries($Path))
    if ($Path -eq $env:TEMP -and $script:MockTempInjectedEntry -and -not $script:MockTempInjectedEntryUsed) {
        $entries += $script:MockTempInjectedEntry
        $script:MockTempInjectedEntryUsed = $true
    }
    return $entries
}

function Remove-ExysTempFileEntry {
    param([string]$Path)
    if ((Test-MockTempPathMatch $Path $script:MockTempRemoveFailurePath) -and $script:MockTempRemoveFailure) {
        throw $script:MockTempRemoveFailure
    }
    [IO.File]::Delete($Path)
}

function Remove-ExysTempDirectoryEntry {
    param([string]$Path)
    if ((Test-MockTempPathMatch $Path $script:MockTempRemoveFailurePath) -and $script:MockTempRemoveFailure) {
        throw $script:MockTempRemoveFailure
    }
    [IO.Directory]::Delete($Path, $false)
}

function Clear-ExysRecycleBinDrive {
    param([string]$DriveLetter)
    $script:MockRecycleCalls += $DriveLetter
    if ($script:MockRecycleFailure -eq $DriveLetter) {
        throw 'Mock recycle-bin failure.'
    }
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
    $script:MockRecycleSnapshots = @{}
    $script:MockRecycleSnapshotIndexes = @{}
    $script:MockRecycleSids = @()
    $script:MockRecycleEnumerationFailurePath = ''
    $script:MockRecycleFailure = ''
    $script:MockChkdskProcessResult = $null
    $script:MockChkdskDirtyStates = @()
    $script:MockChkdskDirtyIndex = 0
    $script:MockRebootSnapshot = $null
    $script:MockRebootSnapshotFailure = $false
    $script:MockTempRemoveFailurePath = ''
    $script:MockTempRemoveFailure = $null
    $script:MockTempEnumerationFailurePath = ''
    $script:MockTempReparsePath = ''
    $script:MockTempInjectedEntry = ''
    $script:MockTempInjectedEntryUsed = $false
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
    $script:MockChkdskStartOk = $true
    $script:MockChkdskStdoutReadFailures = 0
    $script:MockChkdskStderrReadFailures = 0
    $script:MockChkdskStdinWriteFails = $false
    $script:MockChkdskStdinFlushFails = $false
    $script:MockChkdskWaitFailures = 0
    $script:MockChkdskExitCodeFails = $false
    $script:MockChkdskExitCode = 0
    $script:MockChkdskEvents = @()
    $script:MockChkdskProcessInstance = $null
    $script:MockChkdskDisposed = $false
    $script:MockChkdskUseRealProcess = $false
    $script:ExysServiceTimeoutSeconds = 30
}

function New-TestUserTempPath {
    $localAppData = Join-Path $script:TestRoot ('Local-' + [guid]::NewGuid().ToString('N'))
    $path = Join-Path $localAppData 'Temp'
    [void][IO.Directory]::CreateDirectory($path)
    $env:LOCALAPPDATA = $localAppData
    $env:TEMP = $path
    return $path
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

class ExysMockChkdskStdin {
    [bool]$Closed = $false
    [string]$LastLine = ''
    [int]$WriteCount = 0

    [void] WriteLine([string]$Text) {
        if ($script:MockChkdskStdinWriteFails) {
            throw 'Mock stdin write failure.'
        }
        $this.WriteCount++
        $this.LastLine = $Text
    }

    [void] Flush() {
        if ($script:MockChkdskStdinFlushFails) {
            throw 'Mock stdin flush failure.'
        }
    }

    [void] Close() {
        $this.Closed = $true
    }
}

class ExysMockChkdskStream {
    hidden [System.Collections.Queue]$Lines = [System.Collections.Queue]::new()
    hidden [System.Threading.Tasks.TaskCompletionSource[object]]$PendingRead = $null
    hidden [bool]$ExitSeen = $false
    hidden [string]$Kind = ''

    ExysMockChkdskStream([string]$StreamKind) {
        $this.Kind = $StreamKind
    }

    [System.Threading.Tasks.Task[object]] ReadLineAsync() {
        $failures = $script:MockChkdskStdoutReadFailures
        if ($this.Kind -eq 'Err') {
            $failures = $script:MockChkdskStderrReadFailures
        }
        if ($failures -gt 0) {
            $streamName = 'stdout'
            if ($this.Kind -eq 'Err') {
                $streamName = 'stderr'
                $script:MockChkdskStderrReadFailures--
            }
            else {
                $script:MockChkdskStdoutReadFailures--
            }
            throw ("Mock {0} read start failure." -f $streamName)
        }
        if ($this.Lines.Count -gt 0) {
            $ready = [System.Threading.Tasks.TaskCompletionSource[object]]::new()
            $ready.SetResult([string]$this.Lines.Dequeue())
            return $ready.Task
        }
        if ($this.ExitSeen) {
            $done = [System.Threading.Tasks.TaskCompletionSource[object]]::new()
            $done.SetResult($null)
            return $done.Task
        }
        if ($null -eq $this.PendingRead) {
            $this.PendingRead = [System.Threading.Tasks.TaskCompletionSource[object]]::new()
        }
        return $this.PendingRead.Task
    }

    [void] PushLine([string]$Text) {
        [void]$this.Lines.Enqueue($Text)
        if ($null -ne $this.PendingRead) {
            $pending = $this.PendingRead
            $this.PendingRead = $null
            $pending.SetResult([string]$this.Lines.Dequeue())
        }
    }

    [void] MarkExit() {
        $this.ExitSeen = $true
    }

    [void] FlushPending() {
        if ($null -eq $this.PendingRead) {
            return
        }
        $pending = $this.PendingRead
        $this.PendingRead = $null
        if ($this.Lines.Count -gt 0) {
            $pending.SetResult([string]$this.Lines.Dequeue())
        }
        else {
            $pending.SetResult($null)
        }
    }
}

class ExysMockChkdskProcess {
    [bool]$HasExited = $false
    [bool]$Disposed = $false
    [object]$ExitCode = $null
    [object]$StandardInput
    [ExysMockChkdskStream]$StandardOutput
    [ExysMockChkdskStream]$StandardError

    ExysMockChkdskProcess() {
        $this.StandardInput = [ExysMockChkdskStdin]::new()
        $this.StandardOutput = [ExysMockChkdskStream]::new('Out')
        $this.StandardError = [ExysMockChkdskStream]::new('Err')
    }

    [bool] Start() {
        if (-not $script:MockChkdskStartOk) {
            throw 'Mock process start failure.'
        }
        return $true
    }

    [void] WaitForExit() {
        $this.PumpEvents(-1)
    }

    [void] WaitForExit([int]$Milliseconds) {
        $this.PumpEvents($Milliseconds)
    }

    hidden [void] PumpEvents([int]$Milliseconds) {
        if ($Milliseconds -ge 0 -and $script:MockChkdskWaitFailures -gt 0) {
            $script:MockChkdskWaitFailures--
            throw 'Mock wait failure.'
        }
        while ($script:MockChkdskEvents.Count -gt 0) {
            $step = $script:MockChkdskEvents[0]
            $script:MockChkdskEvents = @($script:MockChkdskEvents | Select-Object -Skip 1)
            if ($step.Kind -eq 'Line') {
                if ($step.Stream -eq 'Err') {
                    $this.StandardError.PushLine([string]$step.Text)
                }
                else {
                    $this.StandardOutput.PushLine([string]$step.Text)
                }
            }
            elseif ($step.Kind -eq 'Exit') {
                $this.HasExited = $true
                if (-not $script:MockChkdskExitCodeFails) {
                    $this.ExitCode = [int]$step.Code
                }
                $this.StandardOutput.MarkExit()
                $this.StandardError.MarkExit()
            }
        }
        $this.StandardOutput.FlushPending()
        $this.StandardError.FlushPending()
        if (-not $this.HasExited -and $script:MockChkdskEvents.Count -eq 0) {
            $this.HasExited = $true
            if ($null -eq $this.ExitCode -and -not $script:MockChkdskExitCodeFails) {
                $this.ExitCode = [int]$script:MockChkdskExitCode
            }
            $this.StandardOutput.MarkExit()
            $this.StandardError.MarkExit()
            $this.StandardOutput.FlushPending()
            $this.StandardError.FlushPending()
        }
    }

    [void] Dispose() {
        $this.Disposed = $true
        $script:MockChkdskDisposed = $true
    }
}

function New-ExysChkdskProcess {
    param([Diagnostics.ProcessStartInfo]$StartInfo)

    if ($script:MockChkdskUseRealProcess) {
        $process = New-Object Diagnostics.Process
        $realInfo = New-Object Diagnostics.ProcessStartInfo
        $realInfo.FileName = (Join-Path $env:SystemRoot 'System32\cmd.exe')
        $realInfo.Arguments = '/c echo exys-benign-out&echo exys-benign-err 1>&2&exit /b 0'
        $realInfo.UseShellExecute = $false
        $realInfo.RedirectStandardInput = $true
        $realInfo.RedirectStandardOutput = $true
        $realInfo.RedirectStandardError = $true
        $process.StartInfo = $realInfo
        return $process
    }
    $script:MockChkdskProcessInstance = [ExysMockChkdskProcess]::new()
    return $script:MockChkdskProcessInstance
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

Invoke-Test 'advanced settings apply and restore together while preserving originals' {
    Reset-TestState
    $preexistingPlan = 'e9a42b02-d5df-448d-aa00-03f14749eb61'
    $script:MockPowerPlans = @($preexistingPlan)
    $originalHklmKind = $script:MockSettings.CopilotHKLM.Kind
    $originalHklmData = $script:MockSettings.CopilotHKLM.Data
    Assert-Equal (Invoke-ExysApply -Names @('PowerPlan', 'CopilotHKCU', 'CopilotHKLM')) 0 'Combined advanced apply failed.'
    $saved = Read-ExysState $script:ExysTestStatePath
    Assert-Equal $saved.Items.PowerPlan.Original '11111111-1111-1111-1111-111111111111' 'Original active plan was not saved.'
    Assert-Equal $saved.Items.CopilotHKLM.Original.Kind 'DWord' 'Original HKLM value type was not saved.'
    Assert-Equal $saved.Items.CopilotHKLM.Original.Data 0 'Original HKLM data was not saved.'
    Assert-Equal $script:MockSettings.PowerPlan $preexistingPlan 'Preexisting performance plan was not activated.'
    Assert-Equal (Invoke-ExysRestore) 0 'Combined advanced restore failed.'
    Assert-Equal $script:MockSettings.PowerPlan '11111111-1111-1111-1111-111111111111' 'Original active plan was not restored.'
    Assert-Equal $script:MockPowerPlans.Count 1 'Restore removed a preexisting power plan.'
    Assert-Equal $script:MockSettings.CopilotHKCU.ValueExists $false 'Absent HKCU value was not restored.'
    Assert-Equal $script:MockSettings.CopilotHKLM.Kind $originalHklmKind 'HKLM registry type was not restored.'
    Assert-Equal $script:MockSettings.CopilotHKLM.Data $originalHklmData 'HKLM registry data was not restored.'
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
    $script:MockRecycleSnapshots = @{
        C = @(@{ State = 'HasItems'; Count = 1 }, @{ State = 'Empty'; Count = 0 })
        D = @(@{ State = 'HasItems'; Count = 2 }, @{ State = 'HasItems'; Count = 2 })
    }
    $code = Invoke-ExysClearRecycleBin
    Assert-Equal $code 3 'Residual Recycle Bin items were not classified as partial.'
    Assert-Equal ($script:MockRecycleCalls -join ',') 'C,D' 'Not all available drives were passed to the per-user operation.'
    Assert-True ($script:MockRecycleSids -contains $script:MockCurrentSid) 'Recycle Bin state was not queried for the current account SID.'
}

Invoke-Test 'Recycle Bin already empty or structurally absent is benign' {
    Reset-TestState
    $script:MockRecycleDrives = @([pscustomobject]@{ Name = 'C:\' })
    $script:MockRecycleSnapshots = @{
        C = @(@{ State = 'Empty'; Count = 0 })
    }
    Assert-Equal (Invoke-ExysClearRecycleBin) 0 'An already-empty Recycle Bin was not accepted.'
    Assert-Equal $script:MockRecycleCalls.Count 0 'Clear-RecycleBin was called when the account bin was empty.'
    $script:MockRecycleSnapshots.C = @(@{ State = 'Missing'; Count = 0 })
    $script:MockRecycleSnapshotIndexes.C = 0
    Assert-Equal (Invoke-ExysClearRecycleBin) 0 'A missing account bin structure was not treated as benign.'
}

Invoke-Test 'Recycle Bin unavailable or inaccessible is a failure' {
    Reset-TestState
    $script:MockRecycleDrives = @([pscustomobject]@{ Name = 'C:\' })
    $script:MockRecycleSnapshots = @{ C = @(@{ State = 'Unavailable'; Count = 0 }) }
    Assert-Equal (Invoke-ExysClearRecycleBin) 2 'An unavailable drive was not reported as failure.'
    $script:MockRecycleSnapshotIndexes.C = 0
    $script:MockRecycleSnapshots.C = @([UnauthorizedAccessException]::new('Access denied.'))
    Assert-Equal (Invoke-ExysClearRecycleBin) 2 'Access denied was not reported as failure.'
}

Invoke-Test 'Recycle Bin cmdlet error is not hidden by residuals or empty confirmation' {
    Reset-TestState
    $script:MockRecycleDrives = @([pscustomobject]@{ Name = 'C:\' })
    $script:MockRecycleSnapshots = @{
        C = @(@{ State = 'HasItems'; Count = 1 }, @{ State = 'HasItems'; Count = 1 })
    }
    $script:MockRecycleFailure = 'C'
    Assert-Equal (Invoke-ExysClearRecycleBin) 2 'A cmdlet failure with residual items was not a failure.'
    $script:MockRecycleFailure = ''
    $script:MockRecycleSnapshotIndexes.C = 0
    $script:MockRecycleSnapshots.C = @(@{ State = 'HasItems'; Count = 1 }, @{ State = 'Empty'; Count = 0 })
    $script:MockRecycleFailure = 'C'
    Assert-Equal (Invoke-ExysClearRecycleBin) 3 'A cmdlet failure followed by an empty state was silently promoted to success.'
}

Invoke-Test 'Recycle Bin post-operation confirmation errors are not success' {
    Reset-TestState
    $script:MockRecycleDrives = @([pscustomobject]@{ Name = 'C:\' })
    $script:MockRecycleSnapshots = @{
        C = @(@{ State = 'HasItems'; Count = 1 }, [UnauthorizedAccessException]::new('Confirmation denied.'))
    }
    Assert-Equal (Invoke-ExysClearRecycleBin) 2 'A failed confirmation was not reported as failure.'
    $script:MockRecycleSnapshotIndexes.C = 0
    $script:MockRecycleSnapshots.C = @(@{ State = 'Unknown'; Count = 0 })
    Assert-Equal (Invoke-ExysClearRecycleBin) 2 'An indeterminate initial state was not reported as failure.'
}

Invoke-Test 'Recycle Bin snapshot classifies real test-directory structures safely' {
    Reset-TestState
    $drivePath = Join-Path $script:TestRoot ('Recycle-' + [guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($drivePath)
    $drive = [pscustomobject]@{ Name = $drivePath; IsReady = $true }
    $snapshot = & $script:ProductionRecycleSnapshot -Drive $drive -Sid $script:MockCurrentSid
    Assert-Equal $snapshot.State 'Missing' 'A missing Recycle Bin structure was not identified.'
    $recycleRoot = Join-Path $drivePath '$Recycle.Bin'
    [void][IO.Directory]::CreateDirectory($recycleRoot)
    $snapshot = & $script:ProductionRecycleSnapshot -Drive $drive -Sid $script:MockCurrentSid
    Assert-Equal $snapshot.State 'Missing' 'A missing current-user bin was not identified.'
    $userBin = Join-Path $recycleRoot $script:MockCurrentSid
    [void][IO.Directory]::CreateDirectory($userBin)
    $snapshot = & $script:ProductionRecycleSnapshot -Drive $drive -Sid $script:MockCurrentSid
    Assert-Equal $snapshot.State 'Empty' 'An empty current-user bin was not identified.'
    [IO.File]::WriteAllText((Join-Path $userBin 'test-entry'), 'test')
    $snapshot = & $script:ProductionRecycleSnapshot -Drive $drive -Sid $script:MockCurrentSid
    Assert-Equal $snapshot.State 'HasItems' 'Recycle Bin items were not detected.'
    Assert-Equal $snapshot.Count 1 'Recycle Bin item count was incorrect.'
    $drive.IsReady = $false
    $snapshot = & $script:ProductionRecycleSnapshot -Drive $drive -Sid $script:MockCurrentSid
    Assert-Equal $snapshot.State 'Unavailable' 'An unavailable drive was not detected.'
    $drive.IsReady = $true
    $script:MockRecycleEnumerationFailurePath = $recycleRoot
    $thrown = $false
    try {
        $null = & $script:ProductionRecycleSnapshot -Drive $drive -Sid $script:MockCurrentSid
    }
    catch {
        $thrown = $true
    }
    Assert-True $thrown 'An enumeration access error was treated as a missing structure.'
}

Invoke-Test 'missing Clear-RecycleBin fails without a destructive fallback' {
    Reset-TestState
    $script:MockRecycleAvailable = $false
    $script:MockRecycleDrives = @([pscustomobject]@{ Name = 'C:\' })
    Assert-Equal (Invoke-ExysClearRecycleBin) 2 'Unavailable PowerShell cmdlet was not reported as failure.'
    Assert-Equal $script:MockRecycleCalls.Count 0 'Fallback operation ran without Clear-RecycleBin.'
}

Invoke-Test 'CHKDSK distinguishes completion, scheduling, cancellation, failure and uncertainty' {
    $completed = Get-ExysChkdskOutcome -ProcessResult @{
        Started = $true; Output = @(); Response = ''; UnsupportedPrompt = $false; ExitCode = 0
    } -DirtyBefore $false -DirtyAfter $false
    Assert-Equal $completed.State 'Completed' 'Normal CHKDSK completion was not recognized.'
    foreach ($exitCode in @(1, 2)) {
        $completedWithWork = Get-ExysChkdskOutcome -ProcessResult @{
            Started = $true; Output = @(); Response = ''; UnsupportedPrompt = $false; ExitCode = $exitCode
        } -DirtyBefore $false -DirtyAfter $false
        Assert-Equal $completedWithWork.State 'Completed' "Successful CHKDSK exit code $exitCode was not recognized."
    }

    $portugueseSchedule = 'Este volume ser' + [char]0x00E1 + ' verificado da pr' + [char]0x00F3 + 'xima vez em que o sistema for reiniciado.'
    foreach ($message in @(
        $portugueseSchedule,
        'This volume will be checked the next time the system restarts.'
    )) {
        $scheduled = Get-ExysChkdskOutcome -ProcessResult @{
            Started = $true; Output = @($message); Response = 'Yes'; UnsupportedPrompt = $false; ExitCode = 3
        } -DirtyBefore $false -DirtyAfter $true
        Assert-Equal $scheduled.State 'Scheduled' "Scheduling confirmation was not recognized: $message"
        Assert-Equal $scheduled.ExitCode 3 'A confirmed schedule did not return the attention exit code.'
    }

    $cancelled = Get-ExysChkdskOutcome -ProcessResult @{
        Started = $true; Output = @(); Response = 'No'; UnsupportedPrompt = $false; ExitCode = 0
    } -DirtyBefore $false -DirtyAfter $false
    Assert-Equal $cancelled.State 'Cancelled' 'A declined schedule was not classified as cancelled.'
    $startFailure = Get-ExysChkdskOutcome -ProcessResult @{
        Started = $false; Output = @(); Response = ''; UnsupportedPrompt = $false; ExitCode = $null; Error = 'Cannot start.'
    } -DirtyBefore $false -DirtyAfter $false
    Assert-Equal $startFailure.State 'Failed' 'Failure to start CHKDSK was not classified as failure.'
    $exitFailure = Get-ExysChkdskOutcome -ProcessResult @{
        Started = $true; Output = @(); Response = ''; UnsupportedPrompt = $false; ExitCode = 5
    } -DirtyBefore $false -DirtyAfter $false
    Assert-Equal $exitFailure.State 'Failed' 'A nonzero CHKDSK error exit code was not classified as failure.'
    $declinedWithError = Get-ExysChkdskOutcome -ProcessResult @{
        Started = $true; Output = @(); Response = 'No'; UnsupportedPrompt = $false; ExitCode = 5
    } -DirtyBefore $false -DirtyAfter $false
    Assert-Equal $declinedWithError.State 'Failed' 'A real process error was hidden by a declined schedule.'
}

Invoke-Test 'CHKDSK prompt handling accepts only an explicit schedule consent' {
    $portuguesePrompt = 'Deseja agendar a verifica' + [char]0x00E7 + [char]0x00E3 + 'o deste volume para a pr' +
        [char]0x00F3 + 'xima vez em que o sistema for reiniciado? (S/N)'
    $ptAccepted = Get-ExysChkdskPromptDecision -Line $portuguesePrompt -PromptText $portuguesePrompt -ScheduleOnReboot
    Assert-Equal $ptAccepted.Answer 'S' 'Portuguese schedule consent was not mapped to its affirmative choice.'
    Assert-Equal $ptAccepted.Response 'Yes' 'Portuguese consent was not retained as affirmative evidence.'
    $enAccepted = Get-ExysChkdskPromptDecision `
        -Line 'Would you like to schedule this volume for the next restart? (Y/N)' `
        -PromptText 'Would you like to schedule this volume for the next restart? (Y/N)' `
        -ScheduleOnReboot
    Assert-Equal $enAccepted.Answer 'Y' 'English schedule consent was not mapped to its affirmative choice.'
    $declined = Get-ExysChkdskPromptDecision -Line $portuguesePrompt -PromptText $portuguesePrompt
    Assert-Equal $declined.Answer 'N' 'The default schedule response was not negative.'
    Assert-Equal $declined.Response 'No' 'A declined schedule was not retained.'
    $unsupported = Get-ExysChkdskPromptDecision `
        -Line 'Fix file system errors? (Y/N)' -PromptText 'Fix file system errors? (Y/N)' -ScheduleOnReboot
    Assert-Equal $unsupported.Answer 'N' 'An unsupported prompt was not answered conservatively.'
    Assert-True $unsupported.UnsupportedPrompt 'An unsupported CHKDSK question was not marked indeterminate.'
    $unsupportedOutcome = Get-ExysChkdskOutcome -ProcessResult @{
        Started = $true; Output = @(); Response = ''; UnsupportedPrompt = $true; ExitCode = 0
    } -DirtyBefore $false -DirtyAfter $false
    Assert-Equal $unsupportedOutcome.State 'Indeterminate' 'An unsupported interactive question was presented as success.'
}

Invoke-Test 'CHKDSK requires evidence and does not claim a preexisting schedule' {
    $absentMessage = Get-ExysChkdskOutcome -ProcessResult @{
        Started = $true; Output = @('Some output without a scheduling confirmation.'); Response = 'Yes'; UnsupportedPrompt = $false; ExitCode = 0
    } -DirtyBefore $false -DirtyAfter $false
    Assert-Equal $absentMessage.State 'Indeterminate' 'Scheduling without confirmation text was not indeterminate.'
    $contradictory = Get-ExysChkdskOutcome -ProcessResult @{
        Started = $true; Output = @('This volume will be checked the next time the system restarts.'); Response = 'No'; UnsupportedPrompt = $false; ExitCode = 0
    } -DirtyBefore $false -DirtyAfter $true
    Assert-Equal $contradictory.State 'Indeterminate' 'Contradictory refusal and scheduling evidence was not indeterminate.'
    $preexisting = Get-ExysChkdskOutcome -ProcessResult @{
        Started = $true; Output = @('This volume will be checked the next time the system restarts.'); Response = 'Yes'; UnsupportedPrompt = $false; ExitCode = 3
    } -DirtyBefore $true -DirtyAfter $true
    Assert-Equal $preexisting.State 'PreexistingVolumeState' 'A preexisting dirty state was incorrectly attributed to this operation.'
    $unknown = Get-ExysChkdskOutcome -ProcessResult @{
        Started = $true; Output = @('This volume will be checked the next time the system restarts.'); Response = 'Yes'; UnsupportedPrompt = $false; ExitCode = 3
    } -DirtyBefore $null -DirtyAfter $null
    Assert-Equal $unknown.State 'Indeterminate' 'An unverifiable volume state was promoted to scheduled.'
}

Invoke-Test 'CHKDSK helper preserves operation states in its exit codes' {
    Reset-TestState
    $script:MockChkdskProcessResult = @{
        Started = $true; Output = @(); Response = ''; UnsupportedPrompt = $false; ExitCode = 0
    }
    $script:MockChkdskDirtyStates = @($false, $false)
    Assert-Equal (Invoke-ExysChkdsk -Drive 'C:') 0 'Completed CHKDSK returned a non-success code.'

    $message = 'This volume will be checked the next time the system restarts.'
    $script:MockChkdskProcessResult = @{
        Started = $true; Output = @($message); Response = 'Yes'; UnsupportedPrompt = $false; ExitCode = 3
    }
    $script:MockChkdskDirtyIndex = 0
    $script:MockChkdskDirtyStates = @($false, $true)
    Assert-Equal (Invoke-ExysChkdsk -Drive 'C:' -ScheduleOnReboot) 3 'A confirmed schedule did not return the pending code.'

    $script:MockChkdskProcessResult = @{
        Started = $true; Output = @(); Response = 'No'; UnsupportedPrompt = $false; ExitCode = 0
    }
    $script:MockChkdskDirtyIndex = 0
    $script:MockChkdskDirtyStates = @($false, $false)
    Assert-Equal (Invoke-ExysChkdsk -Drive 'C:') 0 'A declined schedule did not remain a nonfailure.'

    $script:MockChkdskProcessResult = @{
        Started = $false; Output = @(); Response = ''; UnsupportedPrompt = $false; ExitCode = $null; Error = 'Cannot start.'
    }
    $script:MockChkdskDirtyIndex = 0
    $script:MockChkdskDirtyStates = @($false, $false)
    Assert-Equal (Invoke-ExysChkdsk -Drive 'C:') 2 'A process-start failure did not reach the Batch-facing failure code.'
}

Invoke-Test 'reboot markers distinguish none, preexisting, observed-after and unknown' {
    Assert-True (-not (Test-ExysPendingFileRenameValue @())) 'An empty file-rename marker was treated as pending.'
    Assert-True (-not (Test-ExysPendingFileRenameValue @(''))) 'An empty file-rename value was treated as pending.'
    Assert-True (Test-ExysPendingFileRenameValue @('old', 'new')) 'A populated file-rename marker was ignored.'
    Assert-True (-not (Test-ExysPendingFileRenameValue '')) 'An empty string marker was treated as pending.'
    $portugueseClean = 'O volume C: n' + [char]0x00E3 + 'o est' + [char]0x00E1 + ' sujo.'
    $portugueseDirty = 'O volume C: est' + [char]0x00E1 + ' sujo.'
    Assert-Equal (ConvertFrom-ExysVolumeDirtyOutput @($portugueseClean) 0) $false 'Portuguese clean-volume output was not parsed.'
    Assert-Equal (ConvertFrom-ExysVolumeDirtyOutput @($portugueseDirty) 0) $true 'Portuguese dirty-volume output was not parsed.'
    Assert-Equal (ConvertFrom-ExysVolumeDirtyOutput @('Volume C: is not dirty.') 0) $false 'English clean-volume output was not parsed.'
    Assert-Equal (ConvertFrom-ExysVolumeDirtyOutput @('Volume C: is dirty.') 0) $true 'English dirty-volume output was not parsed.'
    Assert-Equal (ConvertFrom-ExysVolumeDirtyOutput @('Unknown localized response.') 0) $null 'An unknown localized output was assigned a state.'
    Assert-Equal (ConvertFrom-ExysVolumeDirtyOutput @('Volume C: is dirty.') 1) $null 'A failed fsutil query was assigned a state.'
    Assert-Equal (Invoke-ExysClassifyRebootPending -BeforeResult '0' -AfterResult '0') 0 'No reboot markers were not classified as none.'
    Assert-Equal (Invoke-ExysClassifyRebootPending -BeforeResult '3' -AfterResult '3') 3 'A preexisting marker was not distinguished.'
    Assert-Equal (Invoke-ExysClassifyRebootPending -BeforeResult '0' -AfterResult '3') 3 'A marker appearing after baseline was not distinguished.'
    Assert-Equal (Invoke-ExysClassifyRebootPending -BeforeResult '4' -AfterResult '0') 3 'An unavailable baseline was not classified as unknown.'
    Assert-Equal (Invoke-ExysClassifyRebootPending -BeforeResult '0' -AfterResult '4') 3 'An unavailable post-operation query was not classified as unknown.'

    Reset-TestState
    $script:MockRebootSnapshot = @{ Any = $false; Complete = $true }
    Assert-Equal (Invoke-ExysCheckRebootPending) 0 'No pending marker returned an incorrect helper code.'
    $script:MockRebootSnapshot = @{ Any = $true; Complete = $true }
    Assert-Equal (Invoke-ExysCheckRebootPending) 3 'A pending marker returned an incorrect helper code.'
    $script:MockRebootSnapshotFailure = $true
    Assert-Equal (Invoke-ExysCheckRebootPending) 4 'A registry query failure was hidden.'
}

Invoke-Test 'maintenance Batch records reboot baseline and avoids claiming causal attribution' {
    $batchPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'ExysClean.bat'
    $helperPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'ExysClean.Settings.ps1'
    $batch = [IO.File]::ReadAllText($batchPath)
    $helper = [IO.File]::ReadAllText($helperPath)
    Assert-True ($batch.Contains('call :executar_helper -Action CheckRebootPending')) 'Batch does not query reboot markers before and after maintenance.'
    Assert-True ($batch.Contains('-Action CompareRebootPending')) 'Batch does not classify before/after reboot marker state.'
    Assert-True ($helper.Contains('O Windows indica reinicializacao pendente apos a manutencao; a origem nao foi identificada.')) 'Unknown reboot-pending origin is not reported.'
    Assert-True (-not $batch.Contains('O Windows indica que uma reinicializacao e necessaria para concluir manutencao.')) 'Batch retains the misleading maintenance-causation message.'
    Assert-True ($batch.Contains('PENDENTE_COMANDO')) 'Batch does not preserve command-specific reboot exit status.'
    Assert-True ($batch.Contains('if "%RESULTADO_HELPER%"=="3" exit /b 3')) 'Batch does not preserve pending/indeterminate helper results.'
    Assert-True ($batch.Contains('if "%RESULTADO_HELPER%"=="2" exit /b 2')) 'Batch does not preserve helper failure results.'
    Assert-True ($batch.Contains('call :registrar_resultado %RESULTADO_HELPER%')) 'Batch does not pass CHKDSK results to the shared result classifier.'
}

Invoke-Test 'temporary cleanup handles empty and removable user temp folders' {
    Reset-TestState
    $temp = New-TestUserTempPath
    Assert-Equal (Invoke-ExysClearTemp -Scope User) 0 'An empty temporary folder was not successful.'
    $file = Join-Path $temp 'temporary-file.tmp'
    $subdirectory = Join-Path $temp 'nested'
    [IO.File]::WriteAllText($file, 'test')
    [void][IO.Directory]::CreateDirectory($subdirectory)
    [IO.File]::WriteAllText((Join-Path $subdirectory 'nested.tmp'), 'test')
    Assert-Equal (Invoke-ExysClearTemp -Scope User) 0 'Removable temporary entries were not successful.'
    Assert-True (-not [IO.Directory]::EnumerateFileSystemEntries($temp).GetEnumerator().MoveNext()) 'Temporary entries remained after successful cleanup.'
}

Invoke-Test 'temporary cleanup reports locked and denied files as partial' {
    Reset-TestState
    $temp = New-TestUserTempPath
    $file = Join-Path $temp 'blocked.tmp'
    [IO.File]::WriteAllText($file, 'test')
    $script:MockTempRemoveFailurePath = $file
    $script:MockTempRemoveFailure = [IO.IOException]::new('File is in use.', [int]0x80070020)
    Assert-Equal (Invoke-ExysClearTemp -Scope User) 3 'An in-use temporary file was not reported as partial.'
    Assert-True ([IO.File]::Exists($file)) 'The simulated locked file was unexpectedly removed.'

    $script:MockTempRemoveFailure = [UnauthorizedAccessException]::new('Access denied.')
    Assert-Equal (Invoke-ExysClearTemp -Scope User) 3 'An access-denied temporary file was not reported as partial.'
    Assert-Equal (Get-ExysTempFailureCategory $script:MockTempRemoveFailure) 'AccessDenied' 'Access denied was not categorized.'
}

Invoke-Test 'temporary cleanup handles disappearing, residual and removal failures' {
    Reset-TestState
    $temp = New-TestUserTempPath
    $file = Join-Path $temp 'disappeared.tmp'
    $script:MockTempInjectedEntry = $file
    $script:MockTempInjectedEntryUsed = $false
    Assert-Equal (Invoke-ExysClearTemp -Scope User) 0 'An item disappearing during enumeration was not benign.'

    $subdirectory = Join-Path $temp 'residual'
    [void][IO.Directory]::CreateDirectory($subdirectory)
    $script:MockTempRemoveFailurePath = $subdirectory
    $script:MockTempRemoveFailure = [IO.IOException]::new('Directory is not empty.', [int]0x80070091)
    Assert-Equal (Invoke-ExysClearTemp -Scope User) 3 'A residual subdirectory was not classified as partial.'
    Assert-True ([IO.Directory]::Exists($subdirectory)) 'The residual directory was unexpectedly removed.'
    $result = Invoke-ExysClearTempContents -Path (Get-ExysCanonicalTempPath $temp)
    Assert-Equal $result.Failures.ResidualDirectory 1 'A non-empty residual directory was not distinguished from other errors.'
}

Invoke-Test 'temporary cleanup reports enumeration failures and preserves reparse points' {
    Reset-TestState
    $temp = New-TestUserTempPath
    $subdirectory = Join-Path $temp 'protected'
    [void][IO.Directory]::CreateDirectory($subdirectory)
    [IO.File]::WriteAllText((Join-Path $subdirectory 'keep.tmp'), 'test')
    $script:MockTempEnumerationFailurePath = $subdirectory
    Assert-Equal (Invoke-ExysClearTemp -Scope User) 3 'A directory enumeration failure was not classified as partial.'
    $script:MockTempEnumerationFailurePath = ''
    $script:MockTempReparsePath = $subdirectory
    Assert-Equal (Invoke-ExysClearTemp -Scope User) 3 'A reparse point was not retained as a partial result.'
    Assert-True ([IO.File]::Exists((Join-Path $subdirectory 'keep.tmp'))) 'Cleanup traversed a protected reparse point.'
}

Invoke-Test 'temporary cleanup rejects inaccessible and unsafe destinations' {
    Reset-TestState
    $temp = New-TestUserTempPath
    $aliasPath = Join-Path $script:TestRoot 'alias-temp'
    [void][IO.Directory]::CreateDirectory($aliasPath)
    $longPath = [IO.DirectoryInfo]::new($aliasPath).FullName
    Assert-Equal (Assert-ExysTempPath -Path $aliasPath -ExpectedPath $longPath) $longPath 'Equivalent short and long paths were not accepted.'
    $env:TEMP = Join-Path $temp 'missing'
    Assert-Equal (Invoke-ExysClearTemp -Scope User) 2 'A missing approved destination was not a failure.'
    Assert-Equal (Invoke-ExysClearTemp) 2 'A missing scope did not fail closed.'
    $thrown = $false
    try {
        [void](Assert-ExysTempPath -Path $script:TestRoot -ExpectedPath (Join-Path $env:LOCALAPPDATA 'Temp'))
    }
    catch {
        $thrown = $true
    }
    Assert-True $thrown 'An unsafe temporary path was accepted.'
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

Invoke-Test 'CHKDSK process reports start failure without claiming it ran' {
    Reset-TestState
    $script:MockChkdskStartOk = $false
    $result = & $script:ProductionChkdskProcess -Drive 'C:'
    Assert-True (-not $result.Started) 'A failed Start() was reported as started.'
    Assert-True ($result.Error -match 'start failure') 'Start failure detail was lost.'
    Assert-True $script:MockChkdskDisposed 'Process resources were not released after start failure.'
}

Invoke-Test 'CHKDSK process preserves started state when stdout capture fails' {
    Reset-TestState
    $script:MockChkdskStdoutReadFailures = 1
    $script:MockChkdskEvents = @(
        @{ Kind = 'Line'; Stream = 'Out'; Text = 'chkdsk output line' },
        @{ Kind = 'Exit'; Code = 0 }
    )
    $result = & $script:ProductionChkdskProcess -Drive 'C:'
    Assert-True $result.Started 'A started process was misclassified after a capture failure.'
    Assert-True ($result.CaptureError -match 'stdout read start failure') 'Capture failure was not recorded.'
    Assert-True (@($result.Output) -contains 'chkdsk output line') 'Output was lost after stdout reader recovery.'
    Assert-Equal $result.ExitCode 0 'Exit code was not recovered after capture failure.'
    Assert-True $script:MockChkdskDisposed 'Process was not disposed after capture recovery.'
}

Invoke-Test 'CHKDSK process preserves started state when stderr capture fails' {
    Reset-TestState
    $script:MockChkdskStderrReadFailures = 1
    $script:MockChkdskEvents = @(
        @{ Kind = 'Line'; Stream = 'Err'; Text = 'chkdsk error line' },
        @{ Kind = 'Exit'; Code = 0 }
    )
    $result = & $script:ProductionChkdskProcess -Drive 'C:'
    Assert-True $result.Started 'A started process was misclassified after a capture failure.'
    Assert-True ($result.CaptureError -match 'stderr read start failure') 'Stderr capture failure was not recorded.'
    Assert-True (@($result.Output) -contains 'chkdsk error line') 'Stderr output was lost after reader recovery.'
    Assert-Equal $result.ExitCode 0 'Exit code was not recovered after stderr capture failure.'
}

Invoke-Test 'CHKDSK process keeps ownership of a running child after a mid-run exception' {
    Reset-TestState
    $script:MockChkdskWaitFailures = 1
    $script:MockChkdskEvents = @(
        @{ Kind = 'Line'; Stream = 'Out'; Text = 'still working' },
        @{ Kind = 'Exit'; Code = 0 }
    )
    $result = & $script:ProductionChkdskProcess -Drive 'C:'
    Assert-True $result.Started 'An active process was reported as not started.'
    Assert-True ($result.CaptureError -match 'wait failure') 'Mid-run exception was not recorded.'
    Assert-True (@($result.Output) -contains 'still working') 'Output produced after recovery was lost.'
    Assert-Equal $result.ExitCode 0 'Exit code was not recovered after the mid-run exception.'
    Assert-True $script:MockChkdskDisposed 'Process was not disposed after recovery completed.'
}

Invoke-Test 'CHKDSK response is recorded only after successful transmission' {
    Reset-TestState
    $prompt = 'Would you like to schedule this volume for the next restart? (Y/N)'
    $confirmation = 'This volume will be checked the next time the system restarts.'
    $script:MockChkdskEvents = @(
        @{ Kind = 'Line'; Stream = 'Out'; Text = $prompt },
        @{ Kind = 'Line'; Stream = 'Out'; Text = $confirmation },
        @{ Kind = 'Exit'; Code = 0 }
    )
    $result = & $script:ProductionChkdskProcess -Drive 'C:' -ScheduleOnReboot
    Assert-Equal $result.Response 'Yes' 'Authorized schedule consent was not recorded after transmission.'
    Assert-Equal $script:MockChkdskProcessInstance.StandardInput.LastLine 'Y' 'The affirmative answer was not written to stdin.'
    $outcome = Get-ExysChkdskOutcome -ProcessResult $result -DirtyBefore $false -DirtyAfter $true
    Assert-Equal $outcome.State 'Scheduled' 'A fully evidenced schedule was not confirmed.'

    Reset-TestState
    $script:MockChkdskEvents = @(
        @{ Kind = 'Line'; Stream = 'Out'; Text = $prompt },
        @{ Kind = 'Line'; Stream = 'Out'; Text = $confirmation },
        @{ Kind = 'Exit'; Code = 0 }
    )
    $script:MockChkdskStdinWriteFails = $true
    $result = & $script:ProductionChkdskProcess -Drive 'C:' -ScheduleOnReboot
    Assert-Equal $result.Response '' 'An unconfirmed response was treated as transmitted.'
    Assert-True $script:MockChkdskProcessInstance.StandardInput.Closed 'Broken stdin was not closed after a write failure.'
    $outcome = Get-ExysChkdskOutcome -ProcessResult $result -DirtyBefore $false -DirtyAfter $true
    Assert-Equal $outcome.State 'Indeterminate' 'A schedule without transmitted consent was promoted.'

    Reset-TestState
    $script:MockChkdskEvents = @(
        @{ Kind = 'Line'; Stream = 'Out'; Text = $prompt },
        @{ Kind = 'Line'; Stream = 'Out'; Text = $confirmation },
        @{ Kind = 'Exit'; Code = 0 }
    )
    $script:MockChkdskStdinFlushFails = $true
    $result = & $script:ProductionChkdskProcess -Drive 'C:' -ScheduleOnReboot
    Assert-Equal $result.Response '' 'A response with a failed flush was treated as confirmed.'
    $outcome = Get-ExysChkdskOutcome -ProcessResult $result -DirtyBefore $false -DirtyAfter $true
    Assert-Equal $outcome.State 'Indeterminate' 'A schedule with a doubtful transmission was promoted.'
}

Invoke-Test 'CHKDSK unknown prompt is answered conservatively and stays inconclusive' {
    Reset-TestState
    $script:MockChkdskEvents = @(
        @{ Kind = 'Line'; Stream = 'Out'; Text = 'Fix file system errors? (Y/N)' },
        @{ Kind = 'Exit'; Code = 0 }
    )
    $result = & $script:ProductionChkdskProcess -Drive 'C:' -ScheduleOnReboot
    Assert-Equal $result.Response '' 'An unknown prompt produced a recorded consent.'
    Assert-True $result.UnsupportedPrompt 'Unknown prompt was not flagged as unsupported.'
    Assert-Equal $script:MockChkdskProcessInstance.StandardInput.LastLine 'N' 'Unknown prompt was not answered with the conservative option.'
    $outcome = Get-ExysChkdskOutcome -ProcessResult $result -DirtyBefore $false -DirtyAfter $false
    Assert-Equal $outcome.State 'Indeterminate' 'An unsupported prompt was promoted to success.'
}

Invoke-Test 'CHKDSK process reports inconclusive result when exit code is unavailable' {
    Reset-TestState
    $script:MockChkdskExitCodeFails = $true
    $script:MockChkdskEvents = @(
        @{ Kind = 'Line'; Stream = 'Out'; Text = 'This volume will be checked the next time the system restarts.' },
        @{ Kind = 'Exit'; Code = 3 }
    )
    $result = & $script:ProductionChkdskProcess -Drive 'C:' -ScheduleOnReboot
    Assert-True $result.Started 'Started state was lost after an exit-code failure.'
    Assert-True ($null -eq $result.ExitCode) 'An unavailable exit code was invented.'
    Assert-True (@($result.Output) -contains 'This volume will be checked the next time the system restarts.') 'Captured output was lost after exit-code failure.'
    $outcome = Get-ExysChkdskOutcome -ProcessResult $result -DirtyBefore $false -DirtyAfter $true
    Assert-Equal $outcome.State 'Indeterminate' 'A missing exit code was promoted to a definitive result.'
}

Invoke-Test 'CHKDSK process captures output emitted after process exit' {
    Reset-TestState
    $script:MockChkdskEvents = @(
        @{ Kind = 'Exit'; Code = 0 },
        @{ Kind = 'Line'; Stream = 'Out'; Text = 'late async line' }
    )
    $result = & $script:ProductionChkdskProcess -Drive 'C:'
    Assert-True (@($result.Output) -contains 'late async line') 'A line emitted after exit was lost.'
    Assert-Equal $result.ExitCode 0 'Exit code was not preserved.'
    $outcome = Get-ExysChkdskOutcome -ProcessResult $result -DirtyBefore $false -DirtyAfter $false
    Assert-Equal $outcome.State 'Completed' 'Completed output was not classified correctly.'
}

Invoke-Test 'CHKDSK process integration captures a benign real process' {
    Reset-TestState
    $script:MockChkdskUseRealProcess = $true
    $result = & $script:ProductionChkdskProcess -Drive 'C:'
    Assert-True $result.Started 'Benign process was not started.'
    Assert-Equal $result.ExitCode 0 'Benign process exit code was not captured.'
    Assert-True ((@($result.Output) -join ' ') -match 'exys-benign-out') 'Benign stdout was not captured.'
    Assert-True ((@($result.Output) -join ' ') -match 'exys-benign-err') 'Benign stderr was not captured.'
    $outcome = Get-ExysChkdskOutcome -ProcessResult $result -DirtyBefore $false -DirtyAfter $false
    Assert-Equal $outcome.State 'Completed' 'Benign process completion was not classified.'
}

$failures = $script:TestFailures
[IO.Directory]::Delete($script:TestRoot, $true)
if ($failures -gt 0) {
    Write-Host "$failures test(s) failed."
    exit 1
}
Write-Host 'All ExysClean helper tests passed.'
exit 0
