param(
    [string]$Action,
    [switch]$SysMain,
    [switch]$PowerPlan,
    [switch]$Copilot,
    [string]$Drive,
    [switch]$ScheduleOnReboot,
    [ValidateSet('0', '2', '3', '4')][string]$BeforeResult,
    [ValidateSet('0', '2', '3', '4')][string]$AfterResult,
    [ValidateSet('User', 'Windows')][string]$TempScope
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

function Get-ExysRebootPendingSnapshot {
    $hive = [Microsoft.Win32.RegistryHive]::LocalMachine
    $view = if ([Environment]::Is64BitOperatingSystem) {
        [Microsoft.Win32.RegistryView]::Registry64
    }
    else {
        [Microsoft.Win32.RegistryView]::Default
    }
    $base = [Microsoft.Win32.RegistryKey]::OpenBaseKey($hive, $view)
    try {
        $cbs = $base.OpenSubKey(
            'SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending',
            $false
        )
        $update = $base.OpenSubKey(
            'SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired',
            $false
        )
        $session = $base.OpenSubKey(
            'SYSTEM\CurrentControlSet\Control\Session Manager',
            $false
        )
        try {
            $markers = @{
                ComponentServicing = ($null -ne $cbs)
                WindowsUpdate = ($null -ne $update)
                PendingFileRename = $false
            }
            if ($null -ne $session -and
                $session.GetValueNames() -contains 'PendingFileRenameOperations') {
                $pendingRenames = $session.GetValue(
                    'PendingFileRenameOperations',
                    $null,
                    [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames
                )
                $markers.PendingFileRename = Test-ExysPendingFileRenameValue $pendingRenames
            }
            $volumeDirty = if ($env:SystemDrive) {
                Get-ExysVolumeDirtyState $env:SystemDrive
            }
            else {
                $null
            }
            $markers.VolumeDirty = $volumeDirty
            $registryPending = [bool]($markers.ComponentServicing -or
                $markers.WindowsUpdate -or $markers.PendingFileRename)
            return @{
                Markers = $markers
                Any = [bool]($registryPending -or $volumeDirty -eq $true)
                Complete = ($null -ne $volumeDirty)
            }
        }
        finally {
            if ($cbs) { $cbs.Dispose() }
            if ($update) { $update.Dispose() }
            if ($session) { $session.Dispose() }
        }
    }
    finally {
        $base.Dispose()
    }
}

function Test-ExysPendingFileRenameValue {
    param([AllowNull()]$Value)

    if ($null -eq $Value) {
        return $false
    }
    if ($Value -is [Array]) {
        foreach ($entry in $Value) {
            if ($entry -isnot [string] -or $entry.Length -gt 0) {
                return $true
            }
        }
        return $false
    }
    if ($Value -is [string]) {
        return ($Value.Length -gt 0)
    }
    return $true
}

function Invoke-ExysClassifyRebootPending {
    param(
        [ValidateSet('0', '2', '3', '4')][string]$BeforeResult,
        [ValidateSet('0', '2', '3', '4')][string]$AfterResult
    )

    $pending = $false
    if ($BeforeResult -eq '3') {
        Write-Host '[AVISO] O Windows ja indicava reinicializacao pendente antes da manutencao.'
        $pending = $true
    }
    elseif ($BeforeResult -ne '0') {
        Write-Host '[AVISO] Nao foi possivel consultar os indicadores antes da manutencao; a origem de eventual pendencia e desconhecida.'
        $pending = $true
    }

    if ($BeforeResult -eq '0' -and $AfterResult -eq '3') {
        Write-Host '[AVISO] O Windows indica reinicializacao pendente apos a manutencao; a origem nao foi identificada.'
        $pending = $true
    }
    elseif ($AfterResult -notin @('0', '3')) {
        Write-Host '[AVISO] Nao foi possivel consultar os indicadores depois da manutencao; a origem de eventual pendencia e desconhecida.'
        $pending = $true
    }
    if ($pending) {
        return 3
    }
    return 0
}

function Invoke-ExysCheckRebootPending {
    try {
        $snapshot = Get-ExysRebootPendingSnapshot
    }
    catch {
        Write-Host "[AVISO] Nao foi possivel consultar os indicadores de reinicializacao pendente. $($_.Exception.Message)"
        return 4
    }
    if (-not $snapshot.Complete) {
        Write-Host '[AVISO] Nao foi possivel consultar todas as fontes de reinicializacao pendente.'
        return 4
    }
    if ($snapshot.Any) {
        return 3
    }
    return 0
}

function Get-ExysCurrentSid {
    return [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
}

function Get-ExysVolumeDirtyState {
    param([string]$Drive)

    $fsutil = Join-Path $env:SystemRoot 'System32\fsutil.exe'
    if (-not (Test-Path -LiteralPath $fsutil -PathType Leaf)) {
        return $null
    }
    $output = & $fsutil dirty query $Drive 2>&1
    $code = $LASTEXITCODE
    return (ConvertFrom-ExysVolumeDirtyOutput -Output $output -ExitCode $code)
}

function ConvertFrom-ExysVolumeDirtyOutput {
    param(
        [string[]]$Output,
        [int]$ExitCode
    )

    if ($ExitCode -ne 0) {
        return $null
    }
    $text = ($output -join "`n").Normalize([Text.NormalizationForm]::FormD)
    $text = [regex]::Replace($text, '\p{Mn}', '').ToLowerInvariant()
    if ($text -match '\bnot\s+dirty\b|\bnao\s+esta\s+sujo\b') {
        return $false
    }
    if ($text -match '\bis\s+dirty\b|\best[a]\s+sujo\b') {
        return $true
    }
    return $null
}

function Get-ExysChkdskPromptDecision {
    param(
        [string]$Line,
        [string]$PromptText,
        [switch]$ScheduleOnReboot
    )

    $choiceMatch = [regex]::Match($Line, '(?i)[\(\[]\s*([a-z])\s*/\s*([a-z])\s*[\)\]]')
    if (-not $choiceMatch.Success) {
        return @{ HasChoice = $false; Answer = ''; Response = ''; UnsupportedPrompt = $false }
    }
    $normalizedPrompt = $PromptText.Normalize([Text.NormalizationForm]::FormD)
    $normalizedPrompt = [regex]::Replace($normalizedPrompt, '\p{Mn}', '').ToLowerInvariant()
    $scheduleQuestion = $normalizedPrompt -match 'schedule|agend|next time|next restart|reinici|proxima vez|volume.*(in use|used|utilizad|process)'
    if (-not $scheduleQuestion) {
        return @{
            HasChoice = $true
            Answer = $choiceMatch.Groups[2].Value
            Response = ''
            UnsupportedPrompt = $true
        }
    }
    if ($ScheduleOnReboot) {
        return @{
            HasChoice = $true
            Answer = $choiceMatch.Groups[1].Value
            Response = 'Yes'
            UnsupportedPrompt = $false
        }
    }
    return @{
        HasChoice = $true
        Answer = $choiceMatch.Groups[2].Value
        Response = 'No'
        UnsupportedPrompt = $false
    }
}

function New-ExysChkdskProcess {
    param([Diagnostics.ProcessStartInfo]$StartInfo)

    $process = New-Object Diagnostics.Process
    $process.StartInfo = $StartInfo
    return $process
}

function Invoke-ExysChkdskProcess {
    param(
        [string]$Drive,
        [switch]$ScheduleOnReboot
    )

    $executable = Join-Path $env:SystemRoot 'System32\chkdsk.exe'
    if (-not (Test-Path -LiteralPath $executable -PathType Leaf)) {
        return @{ Started = $false; Error = 'chkdsk.exe was not found.'; ExitCode = $null; Output = @(); Response = ''; UnsupportedPrompt = $false; CaptureError = '' }
    }

    $startInfo = New-Object Diagnostics.ProcessStartInfo
    $startInfo.FileName = $executable
    $startInfo.Arguments = ('"{0}" /f' -f $Drive)
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $false
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true

    $process = New-ExysChkdskProcess -StartInfo $startInfo
    $started = $false
    $stdinFailed = $false
    $output = New-Object 'System.Collections.Generic.List[string]'
    $pendingLines = New-Object 'System.Collections.Generic.List[string]'
    $promptText = ''
    $response = ''
    $unsupportedPrompt = $false
    $captureError = ''
    $stdoutTask = $null
    $stderrTask = $null
    $stdoutEof = $false
    $stderrEof = $false
    $line = $null

    function Add-ExysCaptureError {
        param([string]$Detail)
        if ($Detail) {
            $script:ExysChkdskCaptureError = (@($script:ExysChkdskCaptureError, $Detail) | Where-Object { $_ }) -join ' | '
        }
    }

    try {
        if (-not $process.Start()) {
            return @{ Started = $false; Error = 'chkdsk.exe could not be started.'; ExitCode = $null; Output = @(); Response = ''; UnsupportedPrompt = $false; CaptureError = '' }
        }
        $started = $true
        $script:ExysChkdskCaptureError = ''
        try {
            $stdoutTask = $process.StandardOutput.ReadLineAsync()
        }
        catch {
            Add-ExysCaptureError "stdout read: $($_.Exception.Message)"
            try {
                $stdoutTask = $process.StandardOutput.ReadLineAsync()
            }
            catch {
                Add-ExysCaptureError "stdout read retry: $($_.Exception.Message)"
                $stdoutEof = $true
            }
        }
        try {
            $stderrTask = $process.StandardError.ReadLineAsync()
        }
        catch {
            Add-ExysCaptureError "stderr read: $($_.Exception.Message)"
            try {
                $stderrTask = $process.StandardError.ReadLineAsync()
            }
            catch {
                Add-ExysCaptureError "stderr read retry: $($_.Exception.Message)"
                $stderrEof = $true
            }
        }

        do {
            while ($null -ne $stdoutTask -and $stdoutTask.IsCompleted) {
                $completedTask = $stdoutTask
                $stdoutTask = $null
                try {
                    $line = $completedTask.Result
                }
                catch {
                    Add-ExysCaptureError "stdout read: $($_.Exception.Message)"
                    $stdoutEof = $true
                    break
                }
                if ($null -eq $line) {
                    $stdoutEof = $true
                }
                else {
                    [void]$pendingLines.Add($line)
                    try {
                        $stdoutTask = $process.StandardOutput.ReadLineAsync()
                    }
                    catch {
                        Add-ExysCaptureError "stdout read: $($_.Exception.Message)"
                        $stdoutEof = $true
                    }
                }
                $line = $null
            }
            while ($null -ne $stderrTask -and $stderrTask.IsCompleted) {
                $completedTask = $stderrTask
                $stderrTask = $null
                try {
                    $line = $completedTask.Result
                }
                catch {
                    Add-ExysCaptureError "stderr read: $($_.Exception.Message)"
                    $stderrEof = $true
                    break
                }
                if ($null -eq $line) {
                    $stderrEof = $true
                }
                else {
                    [void]$pendingLines.Add($line)
                    try {
                        $stderrTask = $process.StandardError.ReadLineAsync()
                    }
                    catch {
                        Add-ExysCaptureError "stderr read: $($_.Exception.Message)"
                        $stderrEof = $true
                    }
                }
                $line = $null
            }

            foreach ($pendingLine in $pendingLines) {
                [void]$output.Add($pendingLine)
                Write-Host $pendingLine
                $promptText = ($promptText + "`n" + $pendingLine)
                $decision = Get-ExysChkdskPromptDecision -Line $pendingLine -PromptText $promptText -ScheduleOnReboot:$ScheduleOnReboot
                if (-not $response -and $decision.HasChoice -and -not $stdinFailed) {
                    try {
                        $process.StandardInput.WriteLine($decision.Answer)
                        $process.StandardInput.Flush()
                        $response = $decision.Response
                        $unsupportedPrompt = $unsupportedPrompt -or $decision.UnsupportedPrompt
                    }
                    catch {
                        $stdinFailed = $true
                        Add-ExysCaptureError "stdin: $($_.Exception.Message)"
                        try {
                            $process.StandardInput.Close()
                        }
                        catch {
                        }
                    }
                }
            }
            $pendingLines.Clear()

            if ($process.HasExited) {
                Start-Sleep -Milliseconds 50
            }
            else {
                [void]$process.WaitForExit(100)
            }
        } while (-not $stdoutEof -or -not $stderrEof -or -not $process.HasExited)

        try {
            $process.WaitForExit()
        }
        catch {
            Add-ExysCaptureError "final wait: $($_.Exception.Message)"
        }
        $exitCode = $null
        try {
            if ($process.HasExited) {
                $exitCode = $process.ExitCode
            }
        }
        catch {
            Add-ExysCaptureError "exit code: $($_.Exception.Message)"
        }
        $captureError = $script:ExysChkdskCaptureError
        return @{
            Started = $true
            Error = ''
            ExitCode = $exitCode
            Output = @($output.ToArray())
            Response = $response
            UnsupportedPrompt = $unsupportedPrompt
            CaptureError = $captureError
        }
    }
    catch {
        $failure = $_.Exception.Message
        if (-not $started) {
            return @{ Started = $false; Error = $failure; ExitCode = $null; Output = @(); Response = ''; UnsupportedPrompt = $false; CaptureError = '' }
        }
        Add-ExysCaptureError $failure
        if (-not $stdinFailed) {
            try {
                $process.StandardInput.Close()
            }
            catch {
                Add-ExysCaptureError "stdin close: $($_.Exception.Message)"
            }
            $stdinFailed = $true
        }
        try {
            do {
                while ($null -ne $stdoutTask -and $stdoutTask.IsCompleted) {
                    $completedTask = $stdoutTask
                    $stdoutTask = $null
                    try {
                        $line = $completedTask.Result
                    }
                    catch {
                        Add-ExysCaptureError "stdout read: $($_.Exception.Message)"
                        $stdoutEof = $true
                        break
                    }
                    if ($null -eq $line) {
                        $stdoutEof = $true
                    }
                    else {
                        [void]$output.Add($line)
                        Write-Host $line
                        try {
                            $stdoutTask = $process.StandardOutput.ReadLineAsync()
                        }
                        catch {
                            Add-ExysCaptureError "stdout read: $($_.Exception.Message)"
                            $stdoutEof = $true
                        }
                    }
                    $line = $null
                }
                while ($null -ne $stderrTask -and $stderrTask.IsCompleted) {
                    $completedTask = $stderrTask
                    $stderrTask = $null
                    try {
                        $line = $completedTask.Result
                    }
                    catch {
                        Add-ExysCaptureError "stderr read: $($_.Exception.Message)"
                        $stderrEof = $true
                        break
                    }
                    if ($null -eq $line) {
                        $stderrEof = $true
                    }
                    else {
                        [void]$output.Add($line)
                        Write-Host $line
                        try {
                            $stderrTask = $process.StandardError.ReadLineAsync()
                        }
                        catch {
                            Add-ExysCaptureError "stderr read: $($_.Exception.Message)"
                            $stderrEof = $true
                        }
                    }
                    $line = $null
                }
                $pendingLines.Clear()
                if ($process.HasExited) {
                    Start-Sleep -Milliseconds 50
                }
                else {
                    [void]$process.WaitForExit(100)
                }
            } while (-not $stdoutEof -or -not $stderrEof -or -not $process.HasExited)
        }
        catch {
            Add-ExysCaptureError "drain: $($_.Exception.Message)"
        }
        try {
            $process.WaitForExit()
        }
        catch {
            Add-ExysCaptureError "final wait: $($_.Exception.Message)"
        }
        $exitCode = $null
        try {
            if ($process.HasExited) {
                $exitCode = $process.ExitCode
            }
            else {
                Add-ExysCaptureError 'process still running at return'
            }
        }
        catch {
            Add-ExysCaptureError "exit code: $($_.Exception.Message)"
        }
        $captureError = $script:ExysChkdskCaptureError
        return @{
            Started = $true
            Error = ''
            ExitCode = $exitCode
            Output = @($output.ToArray())
            Response = $response
            UnsupportedPrompt = $unsupportedPrompt
            CaptureError = $captureError
        }
    }
    finally {
        Remove-Variable -Name ExysChkdskCaptureError -Scope Script -ErrorAction SilentlyContinue
        $process.Dispose()
    }
}

function Get-ExysChkdskOutcome {
    param(
        [System.Collections.IDictionary]$ProcessResult,
        [AllowNull()][Nullable[bool]]$DirtyBefore,
        [AllowNull()][Nullable[bool]]$DirtyAfter
    )

    if (-not $ProcessResult.Started) {
        return @{ State = 'Failed'; ExitCode = 2; Detail = [string]$ProcessResult.Error }
    }
    $captureErrorText = ''
    if ($ProcessResult.Contains('CaptureError')) {
        $captureErrorText = [string]$ProcessResult['CaptureError']
    }
    if ($captureErrorText) {
        return @{ State = 'Indeterminate'; ExitCode = 3; Detail = "CHKDSK output capture was incomplete: $captureErrorText" }
    }
    $text = (@($ProcessResult.Output) -join "`n").Normalize([Text.NormalizationForm]::FormD)
    $text = [regex]::Replace($text, '\p{Mn}', '').ToLowerInvariant()
    $scheduleConfirmed = $text -match 'this volume will be checked the next time the system restarts|este volume sera verificado da proxima vez em que o sistema for reiniciado'

    if ($ProcessResult.Response -eq 'No') {
        if ($scheduleConfirmed) {
            return @{ State = 'Indeterminate'; ExitCode = 3; Detail = 'CHKDSK reported a schedule after the user declined it.' }
        }
        if ($null -eq $ProcessResult.ExitCode) {
            return @{ State = 'Indeterminate'; ExitCode = 3; Detail = 'The CHKDSK exit status could not confirm the cancellation outcome.' }
        }
        if ($ProcessResult.ExitCode -in @(0, 1, 2, 3)) {
            return @{ State = 'Cancelled'; ExitCode = 0; Detail = '' }
        }
        return @{ State = 'Failed'; ExitCode = 2; Detail = "CHKDSK returned exit code $($ProcessResult.ExitCode) after cancellation." }
    }
    if ($ProcessResult.UnsupportedPrompt) {
        return @{ State = 'Indeterminate'; ExitCode = 3; Detail = 'An unsupported interactive CHKDSK prompt was answered conservatively.' }
    }
    if ($scheduleConfirmed) {
        if ($ProcessResult.Response -ne 'Yes') {
            return @{ State = 'Indeterminate'; ExitCode = 3; Detail = 'CHKDSK printed a scheduling message without a confirmed affirmative response.' }
        }
        if ($null -eq $DirtyBefore -or $null -eq $DirtyAfter) {
            return @{ State = 'Indeterminate'; ExitCode = 3; Detail = 'The volume scheduling state could not be verified.' }
        }
        if ($DirtyBefore) {
            return @{ State = 'PreexistingVolumeState'; ExitCode = 3; Detail = '' }
        }
        if ($DirtyAfter) {
            return @{ State = 'Scheduled'; ExitCode = 3; Detail = '' }
        }
        return @{ State = 'Indeterminate'; ExitCode = 3; Detail = 'CHKDSK reported scheduling, but the volume state did not confirm it.' }
    }
    if ($ProcessResult.Response -eq 'Yes') {
        return @{ State = 'Indeterminate'; ExitCode = 3; Detail = 'The user accepted scheduling, but CHKDSK did not confirm a schedule.' }
    }
    if ($ProcessResult.ExitCode -in @(0, 1, 2)) {
        return @{ State = 'Completed'; ExitCode = 0; Detail = '' }
    }
    if ($ProcessResult.ExitCode -eq 3 -and $null -ne $DirtyBefore -and
        $null -ne $DirtyAfter -and -not $DirtyBefore -and $DirtyAfter) {
        return @{ State = 'Indeterminate'; ExitCode = 3; Detail = 'The volume became dirty, but CHKDSK did not confirm a schedule.' }
    }
    if ($null -eq $ProcessResult.ExitCode) {
        return @{ State = 'Indeterminate'; ExitCode = 3; Detail = 'The CHKDSK exit status did not prove completion or scheduling.' }
    }
    return @{ State = 'Failed'; ExitCode = 2; Detail = "CHKDSK returned exit code $($ProcessResult.ExitCode)." }
}

function Invoke-ExysChkdsk {
    param(
        [string]$Drive,
        [switch]$ScheduleOnReboot
    )

    if ($Drive -notmatch '^[A-Za-z]:$') {
        Write-Host '[FALHA] A unidade informada para CHKDSK e invalida.'
        return 2
    }
    $dirtyBefore = Get-ExysVolumeDirtyState $Drive
    $processResult = Invoke-ExysChkdskProcess -Drive $Drive -ScheduleOnReboot:$ScheduleOnReboot
    $dirtyAfter = Get-ExysVolumeDirtyState $Drive
    $outcome = Get-ExysChkdskOutcome -ProcessResult $processResult -DirtyBefore $dirtyBefore -DirtyAfter $dirtyAfter
    switch ($outcome.State) {
        'Completed' {
            if ($processResult.ExitCode -eq 1) {
                Write-Host '[AVISO] CHKDSK concluiu e corrigiu erros no sistema de arquivos.'
            }
            else {
                Write-Host '[OK] CHKDSK concluiu a verificacao da unidade.'
            }
        }
        'Scheduled' {
            Write-Host "[AGENDADO] O Windows aceitou agendar a verificacao da unidade $Drive para a proxima inicializacao."
            Write-Host '[AVISO] O CHKDSK ainda nao foi executado. Reinicie o computador quando for conveniente para concluir a verificacao.'
        }
        'PreexistingVolumeState' {
            Write-Host '[AVISO] A unidade ja estava marcada como suja antes desta operacao; nao e possivel atribuir o agendamento ao CHKDSK atual.'
        }
        'Cancelled' {
            Write-Host '[CANCELADO] O agendamento da verificacao foi recusado; o CHKDSK nao verificou esse volume.'
        }
        'Indeterminate' {
            Write-Host '[AVISO] Nao foi possivel confirmar a conclusao ou o agendamento do CHKDSK.'
            if ($outcome.Detail) {
                Write-Host "[DETALHE] $($outcome.Detail)"
            }
        }
        default {
            Write-Host '[FALHA] O CHKDSK nao conseguiu concluir a verificacao ou confirmar um agendamento.'
            if ($outcome.Detail) {
                Write-Host "[DETALHE] $($outcome.Detail)"
            }
        }
    }
    return [int]$outcome.ExitCode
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

function Get-ExysTempPathAttributes {
    param([string]$Path)

    return [IO.File]::GetAttributes($Path)
}

function Get-ExysTempPathEntries {
    param([string]$Path)

    return [IO.Directory]::GetFileSystemEntries($Path)
}

function Remove-ExysTempFileEntry {
    param([string]$Path)

    [IO.File]::Delete($Path)
}

function Remove-ExysTempDirectoryEntry {
    param([string]$Path)

    [IO.Directory]::Delete($Path, $false)
}

function Get-ExysTempFailureCategory {
    param([Exception]$Exception)

    $current = $Exception
    while ($current) {
        if ($current -is [UnauthorizedAccessException] -or $current -is [Security.SecurityException]) {
            return 'AccessDenied'
        }
        if ($current -is [IO.FileNotFoundException] -or $current -is [IO.DirectoryNotFoundException]) {
            return 'Disappeared'
        }
        $nativeCode = $current.HResult -band 0xffff
        if ($nativeCode -in @(2, 3)) {
            return 'Disappeared'
        }
        if ($nativeCode -in @(32, 33)) {
            return 'InUse'
        }
        if ($current.InnerException -eq $current) {
            break
        }
        $current = $current.InnerException
    }
    return 'Other'
}

function Assert-ExysTempPath {
    param(
        [string]$Path,
        [string]$ExpectedPath
    )

    if (-not $Path -or -not $ExpectedPath) {
        throw 'A temporary-directory path is missing.'
    }
    $fullPath = Get-ExysCanonicalTempPath $Path
    $expectedFullPath = Get-ExysCanonicalTempPath $ExpectedPath
    $root = [IO.Path]::GetPathRoot($fullPath)
    if (-not $root -or $fullPath.Equals($root.TrimEnd('\'), [StringComparison]::OrdinalIgnoreCase) -or
        -not $fullPath.Equals($expectedFullPath, [StringComparison]::OrdinalIgnoreCase)) {
        throw 'The temporary-directory path is outside the approved location.'
    }

    $current = $root
    $relative = $fullPath.Substring($root.Length)
    foreach ($component in $relative.Split([char]'\', [StringSplitOptions]::RemoveEmptyEntries)) {
        $current = Join-Path $current $component
        $attributes = Get-ExysTempPathAttributes $current
        if (($attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            throw 'The temporary-directory path contains a reparse point.'
        }
    }
    if (($attributes -band [IO.FileAttributes]::Directory) -eq 0) {
        throw 'The temporary-directory path is not a directory.'
    }
    return $fullPath
}

function Get-ExysCanonicalTempPath {
    param([string]$Path)

    $fullPath = [IO.Path]::GetFullPath($Path)
    if ([IO.Directory]::Exists($fullPath)) {
        $fullPath = [IO.DirectoryInfo]::new($fullPath).FullName
    }
    return $fullPath.TrimEnd('\')
}

function Invoke-ExysClearTempContents {
    param([string]$Path)

    $attributes = Get-ExysTempPathAttributes $Path
    if (($attributes -band [IO.FileAttributes]::Directory) -eq 0 -or
        ($attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
        throw 'The temporary-directory target is not a safe directory.'
    }
    $removed = 0
    $skippedReparse = 0
    $failures = @{ InUse = 0; AccessDenied = 0; Other = 0; Enumeration = 0; ResidualDirectory = 0 }
    $failurePaths = @{}
    $stack = New-Object 'System.Collections.Generic.Stack[object]'
    foreach ($entryPath in @(Get-ExysTempPathEntries $Path)) {
        $stack.Push(@{ Path = [string]$entryPath; Visited = $false })
    }

    while ($stack.Count -gt 0) {
        $node = $stack.Pop()
        try {
            $attributes = Get-ExysTempPathAttributes $node.Path
        }
        catch {
            if ((Get-ExysTempFailureCategory $_.Exception) -eq 'Disappeared') {
                continue
            }
            $category = Get-ExysTempFailureCategory $_.Exception
            if ($category -eq 'Other') { $category = 'Enumeration' }
            if (-not $failurePaths.ContainsKey($node.Path)) {
                $failurePaths[$node.Path] = $category
            }
            continue
        }
        if ($null -eq $attributes) {
            continue
        }
        if (($attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) {
            $skippedReparse++
            continue
        }

        if (($attributes -band [IO.FileAttributes]::Directory) -ne 0) {
            if (-not $node.Visited) {
                try {
                    $children = @(Get-ExysTempPathEntries $node.Path)
                }
                catch {
                    $category = Get-ExysTempFailureCategory $_.Exception
                    if ($category -eq 'Disappeared') { continue }
                    if ($category -eq 'Other') { $category = 'Enumeration' }
                    if (-not $failurePaths.ContainsKey($node.Path)) {
                        $failurePaths[$node.Path] = $category
                    }
                    continue
                }
                $stack.Push(@{ Path = $node.Path; Visited = $true })
                foreach ($child in $children) {
                    $stack.Push(@{ Path = [string]$child; Visited = $false })
                }
                continue
            }
            try {
                Remove-ExysTempDirectoryEntry $node.Path
                $removed++
            }
            catch {
                $category = Get-ExysTempFailureCategory $_.Exception
                if ($category -ne 'Disappeared' -and -not $failurePaths.ContainsKey($node.Path)) {
                    if (($_.Exception.HResult -band 0xffff) -eq 145) {
                        $failurePaths[$node.Path] = 'ResidualDirectory'
                    }
                    else {
                        $failurePaths[$node.Path] = $category
                    }
                }
            }
            continue
        }

        try {
            Remove-ExysTempFileEntry $node.Path
            $removed++
        }
        catch {
            $category = Get-ExysTempFailureCategory $_.Exception
            if ($category -ne 'Disappeared' -and -not $failurePaths.ContainsKey($node.Path)) {
                $failurePaths[$node.Path] = $category
            }
        }
    }

    foreach ($category in $failurePaths.Values) {
        if ($failures.ContainsKey($category)) {
            $failures[$category]++
        }
        else {
            $failures.Other++
        }
    }

    $remaining = 0
    $residualUnknown = $false
    $scan = New-Object 'System.Collections.Generic.Stack[string]'
    $scan.Push($Path)
    while ($scan.Count -gt 0) {
        $directory = $scan.Pop()
        try {
            $entries = @(Get-ExysTempPathEntries $directory)
        }
        catch {
            if ((Get-ExysTempFailureCategory $_.Exception) -eq 'Disappeared') {
                continue
            }
            $remaining++
            $residualUnknown = $true
            continue
        }
        foreach ($entryPath in $entries) {
            $remaining++
            try {
                $entryAttributes = Get-ExysTempPathAttributes $entryPath
                if ($null -eq $entryAttributes) {
                    $remaining--
                    continue
                }
                if (($entryAttributes -band [IO.FileAttributes]::Directory) -ne 0 -and
                    ($entryAttributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) {
                    $scan.Push([string]$entryPath)
                }
            }
            catch {
                if ((Get-ExysTempFailureCategory $_.Exception) -ne 'Disappeared') {
                    $residualUnknown = $true
                }
            }
        }
    }
    return @{
        Removed = $removed
        Remaining = $remaining
        SkippedReparse = $skippedReparse
        Failures = $failures
        ResidualUnknown = $residualUnknown
    }
}

function Invoke-ExysClearTemp {
    param([ValidateSet('User', 'Windows')][string]$Scope)

    if ($Scope -notin @('User', 'Windows')) {
        Write-Host '[FALHA] O escopo da pasta temporaria nao foi informado ou nao e valido.'
        return 2
    }
    if ($Scope -eq 'User') {
        if (-not $env:TEMP -or -not $env:LOCALAPPDATA) {
            Write-Host '[FALHA] Nao foi possivel validar a pasta TEMP do usuario.'
            return 2
        }
        $path = $env:TEMP
        $expected = Join-Path $env:LOCALAPPDATA 'Temp'
        $label = 'TEMP do usuario'
    }
    else {
        if (-not $env:WINDIR) {
            Write-Host '[FALHA] WINDIR nao esta definido; o TEMP do Windows nao pode ser validado.'
            return 2
        }
        $path = Join-Path $env:WINDIR 'Temp'
        $expected = $path
        $label = 'TEMP do Windows'
    }

    try {
        $safePath = Assert-ExysTempPath -Path $path -ExpectedPath $expected
        $result = Invoke-ExysClearTempContents -Path $safePath
    }
    catch {
        Write-Host "[FALHA] A pasta temporaria aprovada nao pode ser acessada com seguranca ($label). $($_.Exception.Message)"
        return 2
    }

    if ($result.Remaining -eq 0 -and -not $result.ResidualUnknown) {
        if ($result.Removed -eq 0) {
            Write-Host "[IGNORADO] Nenhum item temporario precisava ser removido em $label."
        }
        else {
            Write-Host "[OK] Itens temporarios removidos em $label`: $($result.Removed)."
        }
        return 0
    }

    Write-Host "[PARCIAL] $($result.Remaining) item(ns) permanecem em $label; $($result.Removed) foram removidos."
    if ($result.Failures.InUse -gt 0) {
        Write-Host "[DETALHE] $($result.Failures.InUse) arquivo(s) estavam em uso."
    }
    if ($result.Failures.AccessDenied -gt 0) {
        Write-Host "[DETALHE] $($result.Failures.AccessDenied) item(ns) tiveram acesso negado."
    }
    if ($result.Failures.Enumeration -gt 0) {
        Write-Host "[DETALHE] $($result.Failures.Enumeration) diretorio(s) nao puderam ser enumerados."
    }
    if ($result.Failures.ResidualDirectory -gt 0) {
        Write-Host "[DETALHE] $($result.Failures.ResidualDirectory) diretorio(s) permaneceram nao vazios."
    }
    if ($result.Failures.Other -gt 0) {
        Write-Host "[DETALHE] $($result.Failures.Other) item(ns) falharam por outro erro."
    }
    if ($result.SkippedReparse -gt 0) {
        Write-Host "[DETALHE] $($result.SkippedReparse) reparse point(s) foram preservados sem atravessar seus destinos."
    }
    if ($result.ResidualUnknown) {
        Write-Host '[DETALHE] A verificacao final foi inconclusiva em pelo menos um diretorio.'
    }
    return 3
}

function Invoke-ExysClearRecycleBin {
    if (-not (Test-ExysRecycleBinCommand)) {
        Write-Host '[FALHA] Clear-RecycleBin nao esta disponivel; nenhuma pasta foi removida como alternativa.'
        return 2
    }
    $drives = @(Get-ExysRecycleBinDrives)
    if ($drives.Count -eq 0) {
        Write-Host '[IGNORADO] Nenhuma unidade local pronta foi encontrada.'
        return 0
    }

    $sid = Get-ExysCurrentSid
    $failures = 0
    $partial = 0
    foreach ($drive in $drives) {
        if ($drive.Name -notmatch '^([A-Za-z]):\\?$') {
            $failures++
            Write-Host '[FALHA] Uma unidade retornada pelo sistema tem um identificador invalido.'
            continue
        }
        $letter = $Matches[1]
        try {
            $before = Get-ExysRecycleBinSnapshot -Drive $drive -Sid $sid
            if ($before.State -in @('Empty', 'Missing')) {
                Write-Host "[IGNORADO] A Lixeira da unidade $letter`: ja estava vazia ou nao possui estrutura para a conta atual."
                continue
            }
            if ($before.State -eq 'Unavailable') {
                $failures++
                Write-Host "[FALHA] A unidade $letter`: ficou indisponivel antes da limpeza."
                continue
            }
            if ($before.State -ne 'HasItems') {
                $failures++
                Write-Host "[FALHA] O estado inicial da Lixeira da unidade $letter`: nao pode ser determinado."
                continue
            }

            $clearError = $null
            try {
                Clear-ExysRecycleBinDrive $letter
            }
            catch {
                $clearError = $_.Exception
            }
            $after = Get-ExysRecycleBinSnapshot -Drive $drive -Sid $sid
            if ($after.State -in @('Empty', 'Missing')) {
                if ($clearError) {
                    $partial++
                    Write-Host "[AVISO] A Lixeira da unidade $letter`: esta vazia segundo a verificacao posterior, mas o cmdlet retornou: $($clearError.Message)"
                }
                else {
                    Write-Host "[OK] Lixeira da unidade $letter`: esvaziada e confirmada para a conta atual."
                }
                continue
            }
            if ($after.State -eq 'HasItems') {
                if ($clearError) {
                    $failures++
                    Write-Host "[FALHA] A limpeza da Lixeira da unidade $letter`: falhou e ainda ha itens. $($clearError.Message)"
                }
                else {
                    $partial++
                    Write-Host "[PARCIAL] A Lixeira da unidade $letter`: ainda contem $($after.Count) item(ns) apos a limpeza."
                }
                continue
            }
            $failures++
            if ($clearError) {
                Write-Host "[FALHA] A Lixeira da unidade $letter`: nao pode ser confirmada apos um erro do cmdlet. $($clearError.Message)"
            }
            else {
                Write-Host "[FALHA] A Lixeira da unidade $letter`: nao pode ser confirmada apos a operacao."
            }
        }
        catch {
            $failures++
            Write-Host "[FALHA] A Lixeira da unidade $letter`: nao foi confirmada. $($_.Exception.Message)"
        }
    }
    if ($failures -gt 0) {
        return 2
    }
    if ($partial -gt 0) {
        return 3
    }
    return 0
}

function Test-ExysRecycleBinCommand {
    return [bool](Get-Command -Name 'Clear-RecycleBin' -ErrorAction SilentlyContinue)
}

function Get-ExysRecycleBinDrives {
    return @([IO.DriveInfo]::GetDrives() | Where-Object {
        $_.DriveType -in @([IO.DriveType]::Fixed, [IO.DriveType]::Removable)
    })
}

function Test-ExysRecycleBinDriveReady {
    param($Drive)

    if ($Drive.PSObject.Properties['IsReady']) {
        return [bool]$Drive.IsReady
    }
    return [bool]([IO.DriveInfo]::new([string]$Drive.Name).IsReady)
}

function Get-ExysRecycleBinEntries {
    param([string]$Path)

    return [IO.Directory]::GetFileSystemEntries($Path)
}

function Get-ExysRecycleBinSnapshot {
    param(
        $Drive,
        [string]$Sid
    )

    if (-not (Test-ExysRecycleBinDriveReady $Drive)) {
        return @{ State = 'Unavailable'; Count = 0 }
    }
    $root = Join-Path $Drive.Name '$Recycle.Bin'
    $userBin = Join-Path $root $Sid
    try {
        [void](Get-ExysRecycleBinEntries $root)
    }
    catch [IO.DirectoryNotFoundException] {
        return @{ State = 'Missing'; Count = 0 }
    }
    catch [IO.DriveNotFoundException] {
        return @{ State = 'Unavailable'; Count = 0 }
    }
    try {
        $entries = @(Get-ExysRecycleBinEntries $userBin)
    }
    catch [IO.DirectoryNotFoundException] {
        return @{ State = 'Missing'; Count = 0 }
    }
    catch [IO.DriveNotFoundException] {
        return @{ State = 'Unavailable'; Count = 0 }
    }
    if ($entries.Count -eq 0) {
        return @{ State = 'Empty'; Count = 0 }
    }
    return @{ State = 'HasItems'; Count = $entries.Count }
}

function Clear-ExysRecycleBinDrive {
    param([string]$DriveLetter)

    Clear-RecycleBin -DriveLetter $DriveLetter -Force -ErrorAction Stop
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
            'Chkdsk' { $result = Invoke-ExysChkdsk -Drive $Drive -ScheduleOnReboot:$ScheduleOnReboot }
            'ClearTemp' { $result = Invoke-ExysClearTemp -Scope $TempScope }
            'CheckRebootPending' { $result = Invoke-ExysCheckRebootPending }
            'CompareRebootPending' {
                $result = Invoke-ExysClassifyRebootPending -BeforeResult $BeforeResult -AfterResult $AfterResult
            }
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
