# The bridge release's hand-over to LARecomp. build-game.ps1 calls Invoke-SuccessorHandOver at the end of a build that worked; it does nothing at all unless launcher\successor.json
# (committed with the release, so it is part of the tag's commit that release.json names) says "enabled": true. Then, once for that commit:
#
#   1. launcher\successor.json is checked: plain names, a 64-digit SHA-256, a size, and https addresses of exactly the form
#      https://github.com/<owner>/<repo>/releases/download/<tag>/<asset> (any other host or path is refused);
#   2. LARecomp's setup (the one file the whole hand-over is pinned to) is downloaded to out\successor\ and kept only when its size and SHA-256 are the pinned ones: anything else is
#      deleted, never run, and the player is told in one plain line that nothing was changed;
#   3. it is started in a window of its own, outside this launcher's job (the launcher ends what its builds started when it closes, and a setup that is half way must not end with
#      it) with --migrate-from-fork <this install's folder>; it asks once, sets LARecomp up, brings the save, the achievements and the language over and leaves this version installed;
#   4. out\successor-offered.json remembers the commit, so a later rebuild does not open it again.
#
# This version is never changed by any of this and keeps working; a failure of the hand-over is a line in the build's log, not a failed build. The same function runs by hand:
#   . .\launcher\successor.ps1; Invoke-SuccessorHandOver -Repo . -Force
# MCLA_SUCCESSOR_SOURCE=<folder> takes the file from a folder (the development override, like MCLA_RELEASE_SOURCE: nothing is downloaded); MCLA_NO_SUCCESSOR=1 turns the hand-over off.

$script:SuccessorUrlPattern = '^https://github\.com/[A-Za-z0-9][A-Za-z0-9._-]{0,38}/[A-Za-z0-9._-]{1,100}/releases/download/[A-Za-z0-9][A-Za-z0-9._-]{0,62}/[A-Za-z0-9][A-Za-z0-9._-]{0,100}$'
$script:SuccessorMaxBytes = 300MB

# The checked contents of launcher\successor.json, or $null when there is no hand-over (absent or "enabled": false). Throws a plain message when the file is not usable.
function Read-SuccessorConfig([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $json = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($json.format -ne 1) { throw "launcher\successor.json has format $($json.format), not 1" }
    if (-not $json.enabled) { return $null }
    $name = [string]$json.name
    if ($name -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{0,39}$') { throw "launcher\successor.json: the name is not plain" }
    $setup = $json.setup
    $asset = [string]$setup.asset
    if ($asset -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,100}\.exe$') { throw "launcher\successor.json: setup.asset is not a plain exe file name" }
    $sha = ([string]$setup.sha256).ToLowerInvariant()
    if ($sha -notmatch '^[0-9a-f]{64}$') { throw "launcher\successor.json: setup.sha256 is not 64 hex digits" }
    $size = [int64]$setup.size
    if ($size -le 0 -or $size -gt $script:SuccessorMaxBytes) { throw "launcher\successor.json: setup.size is not a size of a program" }
    $urls = @($setup.urls | ForEach-Object { [string]$_ })
    if ($urls.Count -eq 0) { throw "launcher\successor.json: setup.urls is empty" }
    foreach ($url in $urls) {
        if ($url -notmatch $script:SuccessorUrlPattern) { throw "launcher\successor.json: $url is not an https://github.com/<owner>/<repo>/releases/download/<tag>/<asset> address" }
        if (-not $url.EndsWith("/$asset", [StringComparison]::Ordinal)) { throw "launcher\successor.json: $url does not name $asset" }
    }
    return [pscustomobject]@{ Name = $name; Asset = $asset; Sha256 = $sha; Size = $size; Urls = $urls; Tag = [string]$setup.tag; Page = [string]$json.page }
}

function Get-FileSha256([string]$Target) {
    $stream = [IO.File]::OpenRead($Target)
    try {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { return [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '').ToLowerInvariant() }
        finally { $sha.Dispose() }
    } finally { $stream.Dispose() }
}

function New-SuccessorPartPath([string]$Final) {
    return "$Final.$PID.$([guid]::NewGuid().ToString('N')).part"
}

function Move-SuccessorPartIntoPlace([string]$Part, [string]$Final, [scriptblock]$IsExact, [scriptblock]$MoveFile = $null) {
    try {
        if ($MoveFile) { & $MoveFile $Part $Final }
        else { Move-Item -LiteralPath $Part -Destination $Final -Force -ErrorAction Stop | Out-Null }
    } catch {
        # Another hand-over may already have placed the pinned file and started it.
        if (& $IsExact $Final) {
            Remove-Item -LiteralPath $Part -Force -ErrorAction SilentlyContinue
            return $Final
        }
        throw
    }
    return $Final
}

# Puts the pinned file at <Folder>\<asset> or throws a plain message; nothing is left behind on failure. A file from an earlier try that is exactly right is kept.
# $Source: a folder to take the file from instead of the web (development).
function Get-SuccessorFile($Pinned, [string]$Into, [string]$Source = "") {
    New-Item -ItemType Directory -Force -Path $Into | Out-Null
    $final = Join-Path $Into $Pinned.Asset
    $part = New-SuccessorPartPath $final
    $exact = { param($f) (Test-Path -LiteralPath $f) -and ((Get-Item -LiteralPath $f).Length -eq $Pinned.Size) -and ((Get-FileSha256 $f) -eq $Pinned.Sha256) }
    $staleBefore = [DateTime]::UtcNow.AddHours(-24)
    Get-ChildItem -LiteralPath $Into -Filter "$($Pinned.Asset).*.part" -File -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTimeUtc -lt $staleBefore } |
        Remove-Item -Force -ErrorAction SilentlyContinue
    if (& $exact $final) { return $final }
    Remove-Item -LiteralPath $final, $part -Force -ErrorAction SilentlyContinue
    $last = "no address worked"
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $oldProgress = $ProgressPreference
    $ProgressPreference = "SilentlyContinue"
    try {
        if ($Source) {
            $from = Join-Path $Source $Pinned.Asset
            if (-not (Test-Path -LiteralPath $from)) { throw "$($Pinned.Asset) is not in the folder $Source" }
            Copy-Item -LiteralPath $from -Destination $part -Force
            if (-not (& $exact $part)) { Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue; throw "BADFILE" }
            return Move-SuccessorPartIntoPlace $part $final $exact
        }
        foreach ($url in $Pinned.Urls) {
            for ($try = 1; $try -le 3; $try++) {
                try {
                    Invoke-WebRequest -Uri $url -OutFile $part -UseBasicParsing -TimeoutSec 60 -MaximumRedirection 5 | Out-Null
                    if (-not (Test-Path -LiteralPath $part)) { throw "nothing arrived" }
                    $got = (Get-Item -LiteralPath $part).Length
                    if ($got -ne $Pinned.Size) { throw "BADSIZE $got" }
                    if ((Get-FileSha256 $part) -ne $Pinned.Sha256) { throw "BADFILE" }
                    return Move-SuccessorPartIntoPlace $part $final $exact
                } catch {
                    Remove-Item -LiteralPath $part -Force -ErrorAction SilentlyContinue
                    $last = $_.Exception.Message
                    # The right size with the wrong bytes (or the wrong size) is not a network problem: whoever served it is not serving this release. No second try.
                    if ($last -like "BAD*") { throw $last }
                    if ($try -lt 3) { Start-Sleep -Seconds (2 * $try) }
                }
            }
        }
        throw "NET $last"
    } finally { $ProgressPreference = $oldProgress }
}

# Quotes one Windows command-line argument, escaping quotes and trailing backslashes.
function Quote-SuccessorArgument([string]$Value) {
    # Windows command-line parsing treats backslashes before a quote specially.
    return '"' + (($Value -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"'
}

# The mutex name is stable for one fork install and contains no path. The banner and build hook call this same hand-over.
function Get-SuccessorStartMutexName([string]$InstallRoot) {
    $root = [IO.Path]::GetFullPath($InstallRoot).TrimEnd([char[]]@([char]'\', [char]'/')).ToUpperInvariant()
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $hash = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($root))).Replace('-', '') }
    finally { $sha.Dispose() }
    return 'Local\LARecomp-ForkBridge-' + $hash
}

# Match the quoted command line from Win32_Process. The whitespace boundary prevents a longer path or option from matching.
function Find-SuccessorBridgeSetupInRows([object[]]$Processes, [string]$Exe, [string]$InstallRoot) {
    $wanted = (Quote-SuccessorArgument ([IO.Path]::GetFullPath($Exe))) + ' ' +
        (Quote-SuccessorArgument '--migrate-from-fork') + ' ' + (Quote-SuccessorArgument ([IO.Path]::GetFullPath($InstallRoot)))
    foreach ($process in $Processes) {
        if ($null -eq $process -or [string]::IsNullOrWhiteSpace([string]$process.CommandLine)) { continue }
        $line = [string]$process.CommandLine
        if (!$line.StartsWith($wanted, [StringComparison]::OrdinalIgnoreCase)) { continue }
        if ($line.Length -gt $wanted.Length -and ![char]::IsWhiteSpace($line[$wanted.Length])) { continue }
        return [pscustomobject]@{ Succeeded = $true; ProcessId = [int]$process.ProcessId }
    }
    return [pscustomobject]@{ Succeeded = $true; ProcessId = $null }
}

# A failed query is reported separately so the lock holder can still make progress.
function Find-SuccessorBridgeSetup([string]$Exe, [string]$InstallRoot) {
    try {
        $name = [IO.Path]::GetFileName($Exe)
        $processes = @(Get-CimInstance -ClassName Win32_Process -Filter "Name='$name'" -ErrorAction Stop |
            Select-Object ProcessId, CommandLine)
        return Find-SuccessorBridgeSetupInRows $processes $Exe $InstallRoot
    } catch {
        return [pscustomobject]@{ Succeeded = $false; ProcessId = $null; Error = $_.Exception.Message }
    }
}

# Starts a program in a window of its own that does not end with this process or its job (the launcher's job object kills what its build started when the launcher
# closes): the WMI service starts it. Falls back to the shell, which is outside the pipes the launcher reads the build's output from. Returns a process id, or 0.
function Start-SuccessorProcess([string]$Exe, [string[]]$Arguments, [string]$WorkingDirectory) {
    $line = Quote-SuccessorArgument $Exe
    foreach ($argument in $Arguments) { $line += ' ' + (Quote-SuccessorArgument $argument) }
    try {
        $made = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{ CommandLine = $line; CurrentDirectory = $WorkingDirectory } -ErrorAction Stop
        if ($made.ReturnValue -eq 0) { return [int]$made.ProcessId }
    } catch { }
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $Exe
        $psi.Arguments = (($Arguments | ForEach-Object { Quote-SuccessorArgument $_ }) -join ' ')
        $psi.WorkingDirectory = $WorkingDirectory
        $psi.UseShellExecute = $true
        $process = [System.Diagnostics.Process]::Start($psi)
        if ($process) { return [int]$process.Id }
    } catch { }
    return 0
}

# Check and start under one per-install lock. A working query closes the click/build-hook race; a failed query is logged and still lets the hand-over proceed.
function Start-SuccessorDetached([string]$Exe, [string[]]$Arguments, [string]$WorkingDirectory, [string]$InstallRoot, [int]$LockTimeoutSeconds = 30) {
    $mutex = $null
    $ownsLock = $false
    try {
        $mutex = [Threading.Mutex]::new($false, (Get-SuccessorStartMutexName $InstallRoot))
        try { $ownsLock = $mutex.WaitOne([TimeSpan]::FromSeconds($LockTimeoutSeconds)) }
        catch [Threading.AbandonedMutexException] { $ownsLock = $true }
        if (!$ownsLock) { return [pscustomobject]@{ Succeeded = $false; ProcessId = 0; Error = 'Another LARecomp setup is still starting. Try again.' } }

        $existing = Find-SuccessorBridgeSetup $Exe $InstallRoot
        $lookupWarning = if ($existing.Succeeded) { '' } else { 'Couldn''t check whether LARecomp setup is already open. Starting LARecomp setup anyway.' }
        if ($existing.Succeeded -and $existing.ProcessId -gt 0) { return [pscustomobject]@{ Succeeded = $true; ProcessId = $existing.ProcessId; Existing = $true; LookupWarning = '' } }

        $processId = Start-SuccessorProcess $Exe $Arguments $WorkingDirectory
        return [pscustomobject]@{ Succeeded = ($processId -gt 0); ProcessId = [int]$processId; Existing = $false; LookupWarning = $lookupWarning }
    } catch {
        return [pscustomobject]@{ Succeeded = $false; ProcessId = 0; Error = $_.Exception.Message }
    } finally {
        if ($ownsLock -and $mutex) { try { $mutex.ReleaseMutex() } catch { } }
        if ($mutex) { $mutex.Dispose() }
    }
}

# The folder of the fork's launcher: the program that started this build (MclaLauncher.exe is its parent or grandparent), so that LARecomp's setup knows the launcher and its shortcuts wherever
# the launcher is installed. Empty when this build was not started by the launcher (by hand, a clone built from a terminal): the setup then looks in the usual places.
function Get-ForkLauncherFolder {
    try {
        $current = Get-CimInstance Win32_Process -Filter "ProcessId=$PID" -ErrorAction Stop
        for ($level = 0; $level -lt 4 -and $current; $level++) {
            $parent = Get-CimInstance Win32_Process -Filter "ProcessId=$($current.ParentProcessId)" -ErrorAction Stop
            if ($parent -and $parent.Name -eq "MclaLauncher.exe" -and $parent.ExecutablePath) { return (Split-Path -Parent $parent.ExecutablePath) }
            $current = $parent
        }
    } catch { }
    return ""
}

# The hand-over. Returns the outcome: none (not configured), already (offered for this commit), offered (LARecomp's setup was started), refused (not the pinned file: not run),
# failed (could not be fetched or started). Never throws; every outcome has its line, in plain words, for the build's log.
function Invoke-SuccessorHandOver {
    param(
        [Parameter(Mandatory)][string]$Repo,
        [string]$Source = $env:MCLA_SUCCESSOR_SOURCE,
        [switch]$Force,                 # offer again even when this commit was offered
        [switch]$NoStart,               # fetch and check only
        [string[]]$SetupArguments = @(), # more arguments for LARecomp's setup (scripted runs: --headless --yes ...)
        [string]$LauncherFolder = "",    # the folder of the fork's launcher, when the caller knows it
        [string]$ConfigPath = "",        # the config bundled with the launcher, when the checkout has not been updated yet
        [int]$LockTimeoutSeconds = 30     # how long to wait for another hand-over to finish starting
    )
    $outcome = { param($status, $message, $where = "", $processId = 0, $lookupWarning = "") [pscustomobject]@{ Status = $status; Message = $message; Path = $where; ProcessId = [int]$processId; LookupWarning = [string]$lookupWarning } }
    try {
        if ($env:MCLA_NO_SUCCESSOR -eq "1") { return (& $outcome "none" "") }
        if (-not $ConfigPath) { $ConfigPath = Join-Path $Repo "launcher\successor.json" }
        $config = Read-SuccessorConfig $ConfigPath
        if (-not $config) { return (& $outcome "none" "") }
        # Use the launcher's own helper even when the player still has an older checkout.
        $helper = Join-Path $PSScriptRoot "mcla-lib.ps1"
        if (!(Test-Path -LiteralPath $helper) -and (Split-Path -Leaf $PSScriptRoot) -eq "launcher") {
            $helper = Join-Path $PSScriptRoot "..\scripts\mcla-lib.ps1"
        }
        if (Test-Path -LiteralPath $helper -PathType Leaf) {
            . $helper
            Set-GitEnvironment
        } else {
            # A standalone copy of the hand-over script only needs a local HEAD lookup.
            $env:GIT_CONFIG_NOSYSTEM = "1"
            $env:GIT_CONFIG_GLOBAL = "NUL"
        }
        $commit = (& git.exe -C $Repo rev-parse HEAD 2>$null | Select-Object -First 1)
        $out = Join-Path $Repo "out"
        $marker = Join-Path $out "successor-offered.json"
        if (-not $Force -and (Test-Path -LiteralPath $marker)) {
            $seen = Get-Content -LiteralPath $marker -Raw -ErrorAction SilentlyContinue | ConvertFrom-Json -ErrorAction SilentlyContinue
            if ($seen -and $seen.commit -eq $commit -and $seen.sha256 -eq $config.Sha256) { return (& $outcome "already" "") }
        }

        Write-Host ""
        Write-Host "==> $($config.Name) is the newer version of this game"
        Write-Host "$($config.Name) gets the updates from now on; this version keeps working and stays installed. Opening its setup (about $([math]::Round($config.Size / 1MB)) MB)..."
        $downloads = Join-Path $out "successor"
        try {
            $file = Get-SuccessorFile $config $downloads $Source
        } catch {
            $text = $_.Exception.Message
            if ($text -like "BAD*") {
                $message = "The download is not the file this release expects, so it was not opened. Nothing was changed. Try again later, or get $($config.Name) from its page$(if ($config.Page) { ": $($config.Page)" })."
                Write-Host $message
                return (& $outcome "refused" $message)
            }
            $message = "Could not get the setup of $($config.Name) ($($text -replace '^NET ', '')). Nothing was changed: this version keeps working. Try again later$(if ($config.Page) { ", or get it from its page: $($config.Page)" })."
            Write-Host $message
            return (& $outcome "failed" $message)
        }
        Write-Host "Checked: the file is the one this release names."
        if ($NoStart) { return (& $outcome "offered" "fetched" $file) }

        $installRoot = Split-Path -Parent (Resolve-Path -LiteralPath $Repo).Path
        if (-not $LauncherFolder) { $LauncherFolder = Get-ForkLauncherFolder }
        $handOver = @("--migrate-from-fork", $installRoot)
        if ($LauncherFolder) { $handOver += @("--launcher-folder", $LauncherFolder) }
        $start = Start-SuccessorDetached $file ($handOver + $SetupArguments) (Split-Path -Parent $file) $installRoot $LockTimeoutSeconds
        if ($start.LookupWarning) { Write-Host $start.LookupWarning }
        $pidStarted = [int]$start.ProcessId
        if (!$start.Succeeded -or $pidStarted -le 0) {
            $message = if ($start.Error) {
                "Couldn't open LARecomp setup. $($start.Error.TrimEnd('.')). Nothing was changed: this version keeps working."
            } else {
                "Couldn't open LARecomp setup. Windows would not open the setup of $($config.Name). Nothing was changed: this version keeps working. Setup file: $file"
            }
            Write-Host $message
            return (& $outcome "failed" $message $file $pidStarted $start.LookupWarning)
        }
        New-Item -ItemType Directory -Force -Path $out | Out-Null
        [pscustomobject]@{ commit = $commit; sha256 = $config.Sha256; tag = $config.Tag; started = (Get-Date).ToString("o"); processId = $pidStarted } | ConvertTo-Json | Set-Content -LiteralPath $marker -Encoding UTF8
        $message = if ($start.Existing) {
            "The setup of $($config.Name) is already open in its own window. Your save, achievements and language come with you; this version stays installed until you remove it from there."
        } else {
            "The setup of $($config.Name) is open in its own window. Your save, achievements and language come with you; this version stays installed until you remove it from there."
        }
        Write-Host $message
        Write-Host "Windows may say it protected your PC (the file is not signed yet): choose More info, then Run anyway."
        return (& $outcome "offered" $message $file $pidStarted $start.LookupWarning)
    } catch {
        $message = "The hand-over to LARecomp could not be done ($($_.Exception.Message)). Nothing was changed: this version keeps working."
        Write-Host $message
        return (& $outcome "failed" $message)
    }
}
