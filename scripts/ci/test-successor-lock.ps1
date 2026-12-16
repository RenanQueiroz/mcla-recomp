# Two separate callers must serialize the setup lookup and start for one fork install.
param(
    [Parameter(Mandatory)][string]$SuccessorScript,
    [Parameter(Mandatory)][string]$Root
)
$ErrorActionPreference = 'Stop'
$SuccessorScript = [IO.Path]::GetFullPath($SuccessorScript)
if (!(Test-Path -LiteralPath $SuccessorScript -PathType Leaf)) { throw 'The hand-over script is missing.' }
. $SuccessorScript
$Root = [IO.Path]::GetFullPath($Root)
if (Test-Path -LiteralPath $Root) { throw 'Use a new lock-test folder.' }
New-Item -ItemType Directory -Path $Root | Out-Null
$workerPath = Join-Path $Root 'worker.ps1'
$gate = Join-Path $Root 'go'
$release = Join-Path $Root 'release'
$state = Join-Path $Root 'setup-open'
$checks = Join-Path $Root 'checks'
$starts = Join-Path $Root 'starts'
New-Item -ItemType Directory -Path $checks, $starts | Out-Null
$worker = @'
param(
    [string]$SuccessorScript,
    [string]$Root,
    [string]$WorkerId,
    [string]$Gate,
    [string]$Release,
    [string]$State,
    [string]$Checks,
    [string]$Starts
)
$ErrorActionPreference = 'Stop'
. $SuccessorScript
function Find-SuccessorBridgeSetup([string]$Exe, [string]$InstallRoot) {
    $wasOpen = Test-Path -LiteralPath $State
    [IO.File]::WriteAllText((Join-Path $Checks $WorkerId), [string]$wasOpen)
    $wait = [Diagnostics.Stopwatch]::StartNew()
    while (!(Test-Path -LiteralPath $Release) -and $wait.Elapsed.TotalSeconds -lt 15) { Start-Sleep -Milliseconds 20 }
    if (!(Test-Path -LiteralPath $Release)) { throw 'The lock test did not release its workers.' }
    $processId = if ($wasOpen) { 9001 } else { $null }
    return [pscustomobject]@{ Succeeded = $true; ProcessId = $processId }
}
function Start-SuccessorProcess([string]$Exe, [string[]]$Arguments, [string]$WorkingDirectory) {
    [IO.File]::WriteAllText((Join-Path $Starts $WorkerId), 'started')
    $stateFile = $null
    try {
        $stateFile = [IO.File]::Open($State, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::ReadWrite)
        $stateBytes = [Text.Encoding]::ASCII.GetBytes('open')
        $stateFile.Write($stateBytes, 0, $stateBytes.Length)
    } catch {
        $cause = $_.Exception
        while ($cause.InnerException) { $cause = $cause.InnerException }
        if ($cause -isnot [IO.IOException] -or !(Test-Path -LiteralPath $State -PathType Leaf)) { throw }
    } finally {
        if ($stateFile) { $stateFile.Dispose() }
    }
    return 9000 + [int]$WorkerId
}
[IO.File]::WriteAllText((Join-Path $Root ($WorkerId + '.ready')), 'ready')
$readyWait = [Diagnostics.Stopwatch]::StartNew()
while (!(Test-Path -LiteralPath $Gate) -and $readyWait.Elapsed.TotalSeconds -lt 15) { Start-Sleep -Milliseconds 20 }
if (!(Test-Path -LiteralPath $Gate)) { throw 'The lock test did not start its workers.' }
$result = Start-SuccessorDetached 'C:\bridge\LARecompLauncher.exe' @('--migrate-from-fork', $Root) 'C:\bridge' $Root
if (!$result.Succeeded) { throw "The hand-over start failed: $($result.Error)" }
'@
[IO.File]::WriteAllText($workerPath, $worker, [Text.UTF8Encoding]::new($false))
$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$processes = @()
try {
    foreach ($id in 1, 2) {
        $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $workerPath,
            '-SuccessorScript', [IO.Path]::GetFullPath($SuccessorScript), '-Root', $Root,
            '-WorkerId', [string]$id, '-Gate', $gate, '-Release', $release, '-State', $state,
            '-Checks', $checks, '-Starts', $starts)
        $argumentLine = ($arguments | ForEach-Object { Quote-SuccessorArgument ([string]$_) }) -join ' '
        $processes += Start-Process -FilePath $powershell -ArgumentList $argumentLine -PassThru -WindowStyle Hidden
    }
    $readyWait = [Diagnostics.Stopwatch]::StartNew()
    while (@(Get-ChildItem -LiteralPath $Root -Filter '*.ready' -File).Count -lt 2 -and $readyWait.Elapsed.TotalSeconds -lt 15) {
        Start-Sleep -Milliseconds 20
    }
    if (@(Get-ChildItem -LiteralPath $Root -Filter '*.ready' -File).Count -lt 2) { throw 'Both hand-over callers did not become ready.' }
    [IO.File]::WriteAllText($gate, 'go')
    $checkWait = [Diagnostics.Stopwatch]::StartNew()
    while (@(Get-ChildItem -LiteralPath $checks -File).Count -lt 2 -and $checkWait.Elapsed.TotalSeconds -lt 5) {
        Start-Sleep -Milliseconds 20
    }
    [IO.File]::WriteAllText($release, 'release')
    foreach ($process in $processes) {
        if (!$process.WaitForExit(20000)) { throw "Hand-over worker $($process.Id) did not exit." }
        if ($process.ExitCode -ne 0) { throw "Hand-over worker $($process.Id) exited $($process.ExitCode)." }
    }
    $startCount = @(Get-ChildItem -LiteralPath $starts -File).Count
    if ($startCount -ne 1) { throw "Expected one setup start under the per-install lock; observed $startCount." }
    Write-Host 'PASS concurrent banner and build-hook starts serialize and adopt the already-open setup'

    $deadRoot = Join-Path $Root 'dead-holder'
    New-Item -ItemType Directory -Path $deadRoot | Out-Null
    $holderPath = Join-Path $deadRoot 'holder.ps1'
    $holderReady = Join-Path $deadRoot 'ready'
    $holderScript = @'
param([string]$MutexName, [string]$Ready)
$mutex = [Threading.Mutex]::new($false, $MutexName)
[void]$mutex.WaitOne()
[IO.File]::WriteAllText($Ready, 'held')
'@
    [IO.File]::WriteAllText($holderPath, $holderScript, [Text.UTF8Encoding]::new($false))
    $deadLockRoot = Join-Path $deadRoot 'install'
    $mutexName = Get-SuccessorStartMutexName $deadLockRoot
    # Keep the named kernel object alive while the owner exits so the next WaitOne observes abandonment.
    $parentHandle = [Threading.Mutex]::new($false, $mutexName)
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $holderPath, '-MutexName', $mutexName, '-Ready', $holderReady)
    $argumentLine = ($arguments | ForEach-Object { Quote-SuccessorArgument ([string]$_) }) -join ' '
    $holder = $null
    try {
        $holder = Start-Process -FilePath $powershell -ArgumentList $argumentLine -PassThru -WindowStyle Hidden
        $readyWait = [Diagnostics.Stopwatch]::StartNew()
        while (!(Test-Path -LiteralPath $holderReady) -and $readyWait.Elapsed.TotalSeconds -lt 10) { Start-Sleep -Milliseconds 20 }
        if (!(Test-Path -LiteralPath $holderReady)) { throw 'The dead-holder process did not take its mutex.' }
        if (!$holder.WaitForExit(10000)) { throw 'The mutex holder did not exit.' }
        function Find-SuccessorBridgeSetup([string]$Exe, [string]$InstallRoot) {
            return [pscustomobject]@{ Succeeded = $true; ProcessId = $null }
        }
        function Start-SuccessorProcess([string]$Exe, [string[]]$Arguments, [string]$WorkingDirectory) { return 9901 }
        $recovered = Start-SuccessorDetached 'C:\bridge\LARecompLauncher.exe' @('--migrate-from-fork', $deadLockRoot) 'C:\bridge' $deadLockRoot
        if (!$recovered.Succeeded -or $recovered.ProcessId -ne 9901) { throw "The next Windows PowerShell caller did not recover the abandoned mutex: $($recovered.Error)" }
        Write-Host 'PASS Windows PowerShell 5.1 recovers a start lock abandoned by an exited holder'
    } finally {
        try { if ($holder -and !$holder.HasExited) { Stop-Process -Id $holder.Id -Force } } catch { }
        $parentHandle.Dispose()
    }
} finally {
    foreach ($process in $processes) {
        try { if (!$process.HasExited) { Stop-Process -Id $process.Id -Force } } catch { }
    }
    Remove-Item -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue
}
