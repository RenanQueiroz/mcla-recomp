# Exercise the exact hand-over messages without opening a setup window.
param(
    [Parameter(Mandatory)][string]$SuccessorScript,
    [Parameter(Mandatory)][string]$Root
)
$ErrorActionPreference = 'Stop'
$SuccessorScript = [IO.Path]::GetFullPath($SuccessorScript)
$Root = [IO.Path]::GetFullPath($Root)
if (Test-Path -LiteralPath $Root) { throw 'Use a new message-test folder.' }
New-Item -ItemType Directory -Path $Root | Out-Null
. $SuccessorScript

try {
    $repo = Join-Path $Root 'install\fork'
    $web = Join-Path $Root 'download'
    $source = Join-Path $web 'LARecompLauncher.exe'
    New-Item -ItemType Directory -Force -Path (Join-Path $repo 'launcher'), (Join-Path $repo 'out'), $web | Out-Null
    Copy-Item -LiteralPath (Join-Path $env:SystemRoot 'System32\hostname.exe') -Destination $source
    & git.exe -C $repo init -q 2>$null
    & git.exe -C $repo -c user.name=check -c user.email=check@localhost commit -q --allow-empty -m scratch 2>$null
    if ($LASTEXITCODE -ne 0) { throw 'Could not prepare the scratch install.' }

    $sha = Get-FileSha256 $source
    $size = (Get-Item -LiteralPath $source).Length
    $config = Join-Path $repo 'launcher\successor.json'
    @{ format = 1; enabled = $true; name = 'LARecomp'; page = 'https://github.com/mzzvxm/LARecomp';
       setup = @{ asset = 'LARecompLauncher.exe'; tag = 'v0.1.0'; sha256 = $sha; size = $size;
                  urls = @('https://github.com/mzzvxm/LARecomp/releases/download/v0.1.0/LARecompLauncher.exe') } } |
        ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $config -Encoding UTF8

    $script:startCalls = 0
    function Find-SuccessorBridgeSetup([string]$Exe, [string]$InstallRoot) {
        return [pscustomobject]@{ Succeeded = $false; ProcessId = $null; Error = 'The query is unavailable.' }
    }
    function Start-SuccessorProcess([string]$Exe, [string[]]$Arguments, [string]$WorkingDirectory) {
        $script:startCalls++
        return 7319
    }
    $startedOutput = @(& { Invoke-SuccessorHandOver -Repo $repo -Source $web -ConfigPath $config -LauncherFolder (Join-Path $Root 'launcher folder') -Force } 6>&1)
    $started = $startedOutput | Where-Object { $_ -isnot [Management.Automation.InformationRecord] } | Select-Object -Last 1
    $startedHostLines = @($startedOutput | Where-Object { $_ -is [Management.Automation.InformationRecord] } | ForEach-Object { [string]$_.MessageData })
    $expectedWarning = "Couldn't check whether LARecomp setup is already open. Starting LARecomp setup anyway."
    $expectedOpen = 'The setup of LARecomp is open in its own window. Your save, achievements and language come with you; this version stays installed until you remove it from there.'
    if ($started.Status -ne 'offered' -or $started.ProcessId -ne 7319 -or $script:startCalls -ne 1 -or
        $started.LookupWarning -cne $expectedWarning -or $started.Message -cne $expectedOpen -or $startedHostLines -notcontains $expectedWarning) {
        throw "Lookup failure did not log the full warning and continue. Warning=[$($started.LookupWarning)] Message=[$($started.Message)] Starts=$script:startCalls"
    }
    Write-Host 'PASS the process-query warning is written to the player-facing log and the setup starts anyway'
    Write-Host "PASS successful hook text is complete: $($started.Message)"

    $installRoot = Split-Path -Parent (Resolve-Path -LiteralPath $repo).Path
    $mutexName = Get-SuccessorStartMutexName $installRoot
    $holderPath = Join-Path $Root 'holder.ps1'
    $readyPath = Join-Path $Root 'holder-ready'
    $holderScript = @'
param([string]$MutexName, [string]$Ready)
$mutex = [Threading.Mutex]::new($false, $MutexName)
[void]$mutex.WaitOne()
[IO.File]::WriteAllText($Ready, 'held')
Start-Sleep -Seconds 10
'@
    [IO.File]::WriteAllText($holderPath, $holderScript, [Text.UTF8Encoding]::new($false))
    $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $holderPath, '-MutexName', $mutexName, '-Ready', $readyPath)
    $argumentLine = ($arguments | ForEach-Object { Quote-SuccessorArgument ([string]$_) }) -join ' '
    $holder = Start-Process -FilePath $powershell -ArgumentList $argumentLine -PassThru -WindowStyle Hidden
    try {
        $readyWait = [Diagnostics.Stopwatch]::StartNew()
        while (!(Test-Path -LiteralPath $readyPath) -and $readyWait.Elapsed.TotalSeconds -lt 10) { Start-Sleep -Milliseconds 20 }
        if (!(Test-Path -LiteralPath $readyPath)) { throw 'The lock holder did not acquire its mutex.' }
        $blocked = Invoke-SuccessorHandOver -Repo $repo -Source $web -ConfigPath $config -LauncherFolder (Join-Path $Root 'launcher folder') -Force -LockTimeoutSeconds 0
        $expectedBlocked = "Couldn't open LARecomp setup. Another LARecomp setup is still starting. Try again. Nothing was changed: this version keeps working."
        if ($blocked.Status -ne 'failed' -or $blocked.Message -cne $expectedBlocked -or $script:startCalls -ne 1) {
            throw "Lock timeout did not produce the complete retry message. Got=[$($blocked.Message)] Starts=$script:startCalls"
        }
        Write-Host "PASS lock timeout shows the complete player notice: $($blocked.Message)"

        function Start-SuccessorProcess([string]$Exe, [string[]]$Arguments, [string]$WorkingDirectory) { return 0 }
        $failedOutput = @(& { Invoke-SuccessorHandOver -Repo $repo -Source $web -ConfigPath $config -LauncherFolder (Join-Path $Root 'launcher folder') -Force } 6>&1)
        $failed = $failedOutput | Where-Object { $_ -isnot [Management.Automation.InformationRecord] } | Select-Object -Last 1
        $expectedFailure = "Couldn't open LARecomp setup. Windows would not open the setup of LARecomp. Nothing was changed: this version keeps working. Setup file: $repo\out\successor\LARecompLauncher.exe"
        if ($failed.Status -ne 'failed' -or $failed.Message -cne $expectedFailure) {
            throw "A failed setup start did not leave the path readable: [$($failed.Message)]"
        }
        Write-Host 'PASS setup-start failure leaves the setup path without trailing punctuation'
    } finally {
        try { if (!$holder.HasExited) { Stop-Process -Id $holder.Id -Force } } catch { }
    }
}
finally {
    Remove-Item -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue
}
