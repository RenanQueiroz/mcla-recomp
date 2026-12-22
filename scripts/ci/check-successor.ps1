# The bridge release's hand-over (launcher\successor.ps1) and its release files (cilib.read_successor, successor_entries, fetch-successor.py), on scratch folders: nothing is downloaded
# (a folder stands in for the web, as MCLA_RELEASE_SOURCE does for the launcher), nothing outside the scratch folder is written, and the "setup" it runs is a copy of a harmless Windows
# program. No game, no build.
#
#   powershell -NoProfile -File scripts\ci\check-successor.ps1 [-Root <empty scratch folder>] [-Keep]
#
# One "PASS <what>" or "FAIL <what> - why" line per check; exit code 0 only when all passed.
param([string]$Root = "", [switch]$Keep)

$ErrorActionPreference = "Continue"
$here = Split-Path -Parent $PSCommandPath
$repoRoot = [IO.Path]::GetFullPath((Join-Path $here "..\.."))
if (-not $Root) { $Root = Join-Path ([IO.Path]::GetTempPath()) ("mcla-successor-check-" + [guid]::NewGuid().ToString("N").Substring(0, 8)) }
$Root = [IO.Path]::GetFullPath($Root)
if ((Test-Path -LiteralPath $Root) -and @(Get-ChildItem -LiteralPath $Root -Force).Count -gt 0) { Write-Host "FAIL -Root $Root is not empty"; exit 1 }
New-Item -ItemType Directory -Force -Path $Root | Out-Null
$script:failed = 0
function Check([string]$What, [bool]$Ok, [string]$Why = "") {
    if ($Ok) { Write-Host "PASS $What" } else { Write-Host "FAIL $What - $Why"; $script:failed++ }
}

. (Join-Path $repoRoot "launcher\successor.ps1")
. (Join-Path $repoRoot "scripts\ci\launcher-source.ps1")
Check "the successor check uses Windows PowerShell 5.1" ($PSVersionTable.PSVersion.Major -eq 5 -and $PSVersionTable.PSVersion.Minor -eq 1) "$($PSVersionTable.PSVersion)"
Check "a launcher folder ending in a backslash stays one argument" ((Quote-SuccessorArgument 'C:\launcher\') -eq '"C:\launcher\\"')
Check "spaces stay inside the argument" ((Quote-SuccessorArgument 'C:\My Launcher') -eq '"C:\My Launcher"')
Check "the same install has a stable start lock name" ((Get-SuccessorStartMutexName 'C:\mcla-recomp') -eq (Get-SuccessorStartMutexName 'c:\MCLA-RECOMP\'))
Check "different installs have different start lock names" ((Get-SuccessorStartMutexName 'C:\mcla-recomp') -ne (Get-SuccessorStartMutexName 'C:\mcla-recomp-copy'))
Check "successor downloads get distinct temporary files" ((New-SuccessorPartPath 'C:\out\setup.exe') -ne (New-SuccessorPartPath 'C:\out\setup.exe'))
$matchExe = Join-Path $Root "launcher folder\LARecompLauncher.exe"
$matchRoot = Join-Path $Root "fork install"
$matchPrefix = (Quote-SuccessorArgument ([IO.Path]::GetFullPath($matchExe))) + ' ' +
    (Quote-SuccessorArgument '--migrate-from-fork') + ' ' + (Quote-SuccessorArgument ([IO.Path]::GetFullPath($matchRoot)))
$matchingRow = [pscustomobject]@{ ProcessId = 417; CommandLine = "$matchPrefix --launcher-folder `"C:\launcher folder`"" }
$match = Find-SuccessorBridgeSetupInRows @($matchingRow) $matchExe $matchRoot
Check "the process matcher accepts quoted paths and a trailing argument" ($match.Succeeded -and $match.ProcessId -eq 417) "$($match | ConvertTo-Json -Compress)"
$otherRootRow = [pscustomobject]@{ ProcessId = 418; CommandLine = $matchPrefix.Replace($matchRoot, (Join-Path $Root 'another install')) }
$noMatch = Find-SuccessorBridgeSetupInRows @($otherRootRow) $matchExe $matchRoot
Check "the process matcher rejects another install" ($noMatch.Succeeded -and $null -eq $noMatch.ProcessId)
$longTokenRow = [pscustomobject]@{ ProcessId = 419; CommandLine = "$matchPrefix`Backup" }
$noPrefixMatch = Find-SuccessorBridgeSetupInRows @($longTokenRow) $matchExe $matchRoot
Check "the process matcher rejects a path that only shares a token prefix" ($noPrefixMatch.Succeeded -and $null -eq $noPrefixMatch.ProcessId)
$exactRow = [pscustomobject]@{ ProcessId = 420; CommandLine = $matchPrefix }
$exactMatch = Find-SuccessorBridgeSetupInRows @($exactRow) $matchExe $matchRoot
Check "the process matcher accepts an exact quoted migration command" ($exactMatch.Succeeded -and $exactMatch.ProcessId -eq 420)
$emptyHashFile = Join-Path $Root 'empty-hash.bin'
$abcHashFile = Join-Path $Root 'abc-hash.bin'
[IO.File]::WriteAllBytes($emptyHashFile, [byte[]]@())
[IO.File]::WriteAllBytes($abcHashFile, [Text.Encoding]::ASCII.GetBytes('abc'))
Check "the SHA-256 helper matches the empty-file vector" ((Get-FileSha256 $emptyHashFile) -eq 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855')
Check "the SHA-256 helper matches the abc vector" ((Get-FileSha256 $abcHashFile) -eq 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad')
$lockTestRoot = Join-Path $Root "concurrent-start-check"
$lockTestOutput = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $here "test-successor-lock.ps1") -SuccessorScript (Join-Path $repoRoot "launcher\successor.ps1") -Root $lockTestRoot 2>&1)
$lockTestExit = $LASTEXITCODE
foreach ($line in $lockTestOutput) { Write-Host $line }
Check "concurrent hand-overs share the per-install start lock" ($lockTestExit -eq 0) ($lockTestOutput -join " ")
$messageTestRoot = Join-Path $Root 'message-check'
$messageTestOutput = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $here 'test-successor-messages.ps1') -SuccessorScript (Join-Path $repoRoot 'launcher\successor.ps1') -Root $messageTestRoot 2>&1)
$messageTestExit = $LASTEXITCODE
foreach ($line in $messageTestOutput) { Write-Host $line }
Check "lookup-warning and lock-timeout messages are exact" ($messageTestExit -eq 0) ($messageTestOutput -join ' ')
$env:MCLA_SUCCESSOR_SOURCE = ""
$env:MCLA_NO_SUCCESSOR = ""

# The source-commit paths come from the actual project file, so a newly linked
# launcher file is covered without maintaining a second asset list.
$sourceRepo = Join-Path $Root "source commit check"
$sourceProject = Join-Path $sourceRepo "launcher\src\MclaLauncher.csproj"
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $sourceProject), (Join-Path $sourceRepo "scripts\ci") | Out-Null
Copy-Item -LiteralPath (Join-Path $repoRoot "launcher\src\MclaLauncher.csproj") -Destination $sourceProject
Copy-Item -LiteralPath (Join-Path $repoRoot "launcher\build-launcher.ps1") -Destination (Join-Path $sourceRepo "launcher\build-launcher.ps1")
Copy-Item -LiteralPath (Join-Path $repoRoot "launcher\LICENSE") -Destination (Join-Path $sourceRepo "launcher\LICENSE")
Copy-Item -LiteralPath (Join-Path $repoRoot "scripts\mcla-lib.ps1") -Destination (Join-Path $sourceRepo "scripts\mcla-lib.ps1")
Copy-Item -LiteralPath (Join-Path $repoRoot "scripts\ci\launcher-source.ps1") -Destination (Join-Path $sourceRepo "scripts\ci\launcher-source.ps1")
Copy-Item -LiteralPath (Join-Path $repoRoot "scripts\ci\publish-launcher.ps1") -Destination (Join-Path $sourceRepo "scripts\ci\publish-launcher.ps1")
Copy-Item -LiteralPath (Join-Path $repoRoot "scripts\ci\launcher-notices.py") -Destination (Join-Path $sourceRepo "scripts\ci\launcher-notices.py")
Copy-Item -LiteralPath (Join-Path $repoRoot "scripts\ci\zipdir.py") -Destination (Join-Path $sourceRepo "scripts\ci\zipdir.py")
New-Item -ItemType Directory -Force -Path (Join-Path $sourceRepo "launcher\src"), (Join-Path $sourceRepo "launcher\installer") | Out-Null
[IO.File]::WriteAllText((Join-Path $sourceRepo "launcher\src\Source.cs"), "// source`n")
foreach ($path in (Get-LauncherSourcePaths $sourceRepo)) {
    $full = Join-Path $sourceRepo $path.Replace('/', '\')
    if ($full -eq $sourceProject) { continue }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $full) | Out-Null
    if (-not (Test-Path -LiteralPath $full)) { [IO.File]::WriteAllText($full, "scratch`n") }
}
$outsidePath = Join-Path $sourceRepo "docs\outside-launcher.txt"
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $outsidePath) | Out-Null
[IO.File]::WriteAllText($outsidePath, "outside`n")
& git.exe -C $sourceRepo init -q 2>$null
& git.exe -C $sourceRepo add -A
& git.exe -C $sourceRepo -c user.name=check -c user.email=check@localhost commit -q -m "initial source" 2>$null
$sourceBefore = Get-LauncherSourceCommit -RepoPath $sourceRepo
[IO.File]::AppendAllText((Join-Path $sourceRepo "launcher\successor.json"), "changed`n")
& git.exe -C $sourceRepo add -A
& git.exe -C $sourceRepo -c user.name=check -c user.email=check@localhost commit -q -m "change successor config" 2>$null
$successorChange = (& git.exe -C $sourceRepo rev-parse HEAD).Trim()
$sourceAfterSuccessor = Get-LauncherSourceCommit -RepoPath $sourceRepo
Check "successor.json changes launcher sourceCommit" ($sourceAfterSuccessor -eq $successorChange) "got $sourceAfterSuccessor, expected $successorChange"
$directSource = (& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $sourceRepo 'scripts\ci\launcher-source.ps1') -RepoPath $sourceRepo | Select-Object -Last 1)
Check "the launcher can run the same source-commit check" ($LASTEXITCODE -eq 0 -and $directSource -eq $successorChange) "got $directSource, expected $successorChange"
[IO.File]::AppendAllText((Join-Path $sourceRepo "launcher\src\Source.cs"), "// changed`n")
& git.exe -C $sourceRepo add -A
& git.exe -C $sourceRepo -c user.name=check -c user.email=check@localhost commit -q -m "change launcher source" 2>$null
$srcChange = (& git.exe -C $sourceRepo rev-parse HEAD).Trim()
$sourceAfterSrc = Get-LauncherSourceCommit -RepoPath $sourceRepo
Check "launcher/src changes launcher sourceCommit" ($sourceAfterSrc -eq $srcChange) "got $sourceAfterSrc, expected $srcChange"
[IO.File]::AppendAllText($outsidePath, "changed`n")
& git.exe -C $sourceRepo add -A
& git.exe -C $sourceRepo -c user.name=check -c user.email=check@localhost commit -q -m "change unrelated file" 2>$null
$sourceAfterOutside = Get-LauncherSourceCommit -RepoPath $sourceRepo
Check "a file outside the launcher leaves sourceCommit unchanged" ($sourceAfterOutside -eq $srcChange) "got $sourceAfterOutside, expected $srcChange"

# A scratch checkout (a git repository with one commit, so that "this commit was offered" has a commit), a folder that stands in for the web, and the stand-in setup.
$repo = Join-Path $Root "install\mcla-recomp"
$web = Join-Path $Root "web"
New-Item -ItemType Directory -Force -Path "$repo\launcher", "$repo\out", $web | Out-Null
& git.exe -C $repo init -q 2>$null
& git.exe -C $repo -c user.name=check -c user.email=check@localhost commit -q --allow-empty -m "scratch" 2>$null
$setupSource = Join-Path $env:SystemRoot "System32\hostname.exe"
Copy-Item -LiteralPath $setupSource -Destination "$web\LARecompLauncher.exe"
$sha = Get-FileSha256 "$web\LARecompLauncher.exe"
$size = (Get-Item -LiteralPath "$web\LARecompLauncher.exe").Length
$goodUrl = "https://github.com/someone/larecomp/releases/download/v0.1.0/LARecompLauncher.exe"

function Write-Config($Enabled = $true, $Pin = $sha, $Bytes = $size, $Urls = @($goodUrl), $Asset = "LARecompLauncher.exe") {
    @{ format = 1; enabled = $Enabled; name = "LARecomp"; page = "https://github.com/someone/larecomp/releases/tag/v0.1.0";
       setup = @{ asset = $Asset; tag = "v0.1.0"; sha256 = $Pin; size = $Bytes; urls = $Urls } } |
        ConvertTo-Json -Depth 5 | Set-Content -LiteralPath "$repo\launcher\successor.json" -Encoding UTF8
}
function Left-Behind { @(Get-ChildItem -LiteralPath "$repo\out\successor" -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne "LARecompLauncher.exe" }) }

# 1. Not configured: nothing happens.
$r = Invoke-SuccessorHandOver -Repo $repo -Source $web
Check "no successor.json: nothing happens" ($r.Status -eq "none" -and -not (Test-Path "$repo\out\successor"))
Write-Config -Enabled $false
$r = Invoke-SuccessorHandOver -Repo $repo -Source $web
Check "enabled false: nothing happens" ($r.Status -eq "none")
Write-Config
$env:MCLA_NO_SUCCESSOR = "1"
$r = Invoke-SuccessorHandOver -Repo $repo -Source $web
Check "MCLA_NO_SUCCESSOR=1 turns it off" ($r.Status -eq "none")
$env:MCLA_NO_SUCCESSOR = ""

# 2. Fetched and checked, not started.
$r = Invoke-SuccessorHandOver -Repo $repo -Source $web -NoStart
Check "the pinned file is fetched and checked" ($r.Status -eq "offered" -and $r.Path -and (Get-FileSha256 $r.Path) -eq $sha) $r.Message
Check "-NoStart remembers nothing" (-not (Test-Path "$repo\out\successor-offered.json"))
# A launcher updated before its checkout uses its bundled pin.
Copy-Item -LiteralPath "$repo\launcher\successor.json" -Destination "$Root\bundled.json"
Write-Config -Enabled $false
$r = Invoke-SuccessorHandOver -Repo $repo -Source $web -ConfigPath "$Root\bundled.json" -NoStart -Force
Check "the bundled pin works before the checkout is updated" ($r.Status -eq "offered") $r.Message
Write-Config -Pin ("0" * 64)
Copy-Item -LiteralPath "$repo\launcher\successor.json" -Destination "$Root\bundled.json" -Force
$r = Invoke-SuccessorHandOver -Repo $repo -Source $web -ConfigPath "$Root\bundled.json" -NoStart -Force
Check "the bundled pin still refuses different bytes" ($r.Status -eq "refused") $r.Message
Write-Config

# Old interrupted downloads are removed, but a move race keeps an already staged pinned file.
$pin = Read-SuccessorConfig "$repo\launcher\successor.json"
$partCheck = Join-Path $Root 'part-check'
New-Item -ItemType Directory -Force -Path $partCheck | Out-Null
$stalePart = Join-Path $partCheck 'LARecompLauncher.exe.123.old.part'
[IO.File]::WriteAllText($stalePart, 'interrupted download')
[IO.File]::SetLastWriteTimeUtc($stalePart, [DateTime]::UtcNow.AddDays(-2))
$checkedFile = Get-SuccessorFile $pin $partCheck $web
Check "a part older than one day is swept before downloading" (!(Test-Path -LiteralPath $stalePart) -and (Get-FileSha256 $checkedFile) -eq $sha)

$raceFolder = Join-Path $Root 'move-race'
New-Item -ItemType Directory -Force -Path $raceFolder | Out-Null
$racePart = Join-Path $raceFolder 'LARecompLauncher.exe.test.part'
$raceFinal = Join-Path $raceFolder 'LARecompLauncher.exe'
Copy-Item -LiteralPath (Join-Path $web 'LARecompLauncher.exe') -Destination $racePart
$raceExact = { param($f) (Test-Path -LiteralPath $f) -and ((Get-Item -LiteralPath $f).Length -eq $pin.Size) -and ((Get-FileSha256 $f) -eq $pin.Sha256) }
$reused = Move-SuccessorPartIntoPlace $racePart $raceFinal $raceExact {
    param($part, $final)
    Copy-Item -LiteralPath $part -Destination $final | Out-Null
    throw 'another hand-over started the expected file first'
}
Check "a failed move uses the expected setup already at the final path" ($reused -eq $raceFinal -and (& $raceExact $raceFinal) -and !(Test-Path -LiteralPath $racePart))

# The banner wrapper is shipped beside the pin and must work when the installed
# launcher folder has spaces in its name.
$bundledFolder = Join-Path $Root "bundled launcher folder with spaces"
New-Item -ItemType Directory -Force -Path $bundledFolder | Out-Null
Copy-Item -LiteralPath "$repo\launcher\successor.json", (Join-Path $repoRoot "launcher\successor.ps1"), (Join-Path $repoRoot "launcher\successor-banner.ps1") -Destination $bundledFolder
Copy-Item -LiteralPath (Join-Path $repoRoot "scripts\mcla-lib.ps1") -Destination $bundledFolder
$expectedHead = (& git.exe -C $repo rev-parse HEAD)
$previousGlobal = $env:GIT_CONFIG_GLOBAL
$env:GIT_CONFIG_GLOBAL = Join-Path $Root "broken.gitconfig"
[IO.File]::WriteAllText($env:GIT_CONFIG_GLOBAL, "[broken")
$env:MCLA_SUCCESSOR_SOURCE = $web
$bannerRun = @(& powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $bundledFolder "successor-banner.ps1") -Repo $repo -LauncherFolder $bundledFolder 2>&1)
$env:MCLA_SUCCESSOR_SOURCE = ""
$bannerExit = $LASTEXITCODE
$env:GIT_CONFIG_GLOBAL = $previousGlobal
$bannerMarker = Test-Path -LiteralPath "$repo\out\successor-offered.json"
Check "successor-banner.ps1 runs from a bundled folder with spaces" ($bannerExit -eq 0 -and $bannerMarker) ($bannerRun -join " ")
if ($bannerMarker) {
    $remembered = (Get-Content -LiteralPath "$repo\out\successor-offered.json" -Raw | ConvertFrom-Json).commit
    Check "the bundled banner remembers HEAD despite a broken global git config" ($expectedHead -and $remembered -eq $expectedHead)
    $bannerProcess = (Get-Content -LiteralPath "$repo\out\successor-offered.json" -Raw | ConvertFrom-Json).processId
    Wait-Process -Id $bannerProcess -Timeout 10 -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath "$repo\out\successor-offered.json", "$repo\out\successor" -Recurse -Force -ErrorAction SilentlyContinue
}

# 3. Started detached, once per commit.
$r = Invoke-SuccessorHandOver -Repo $repo -Source $web
Check "the setup is started (outside this process's job)" ($r.Status -eq "offered" -and (Test-Path "$repo\out\successor-offered.json")) $r.Message
$marker = Get-Content -LiteralPath "$repo\out\successor-offered.json" -Raw | ConvertFrom-Json
$head = (& git.exe -C $repo rev-parse HEAD)
Check "the offer is remembered for this commit and this file" ($marker.commit -eq $head -and $marker.sha256 -eq $sha -and $marker.processId -gt 0)
$r = Invoke-SuccessorHandOver -Repo $repo -Source $web
Check "a later rebuild does not open it again" ($r.Status -eq "already")
$r = Invoke-SuccessorHandOver -Repo $repo -Source $web -Force
Check "-Force offers again" ($r.Status -eq "offered")
$forcedMarker = Get-Content -LiteralPath "$repo\out\successor-offered.json" -Raw | ConvertFrom-Json
foreach ($startedId in @($marker.processId, $forcedMarker.processId)) {
    Wait-Process -Id $startedId -Timeout 10 -ErrorAction SilentlyContinue
}
Remove-Item -LiteralPath "$repo\out\successor-offered.json", "$repo\out\successor" -Recurse -Force

# 4. What is refused: another file, another size, another address. Nothing is run, nothing is left behind, the words say nothing was changed.
Write-Config -Pin ("0" * 64)
$r = Invoke-SuccessorHandOver -Repo $repo -Source $web
Check "a file with another SHA-256 is refused" ($r.Status -eq "refused" -and $r.Message -like "*Nothing was changed*" -and -not (Test-Path "$repo\out\successor\LARecompLauncher.exe") -and (Left-Behind).Count -eq 0) $r.Message
Check "and nothing is remembered" (-not (Test-Path "$repo\out\successor-offered.json"))
Write-Config -Bytes ($size + 1)
$r = Invoke-SuccessorHandOver -Repo $repo -Source $web
Check "a file of another size is refused" ($r.Status -eq "refused" -and (Left-Behind).Count -eq 0) $r.Message
Write-Config -Urls @("http://github.com/someone/larecomp/releases/download/v0.1.0/LARecompLauncher.exe")
$r = Invoke-SuccessorHandOver -Repo $repo -Source $web
Check "an http address is refused before anything is fetched" ($r.Status -eq "failed" -and $r.Message -like "*successor.json*") $r.Message
Write-Config -Urls @("https://example.com/someone/larecomp/releases/download/v0.1.0/LARecompLauncher.exe")
$r = Invoke-SuccessorHandOver -Repo $repo -Source $web
Check "an address on another host is refused" ($r.Status -eq "failed" -and $r.Message -like "*successor.json*") $r.Message
Write-Config -Urls @("https://github.com/someone/larecomp/releases/download/v0.1.0/Other.exe")
$r = Invoke-SuccessorHandOver -Repo $repo -Source $web
Check "an address that names another file is refused" ($r.Status -eq "failed") $r.Message
Write-Config -Asset "..\evil.exe"
$r = Invoke-SuccessorHandOver -Repo $repo -Source $web
Check "an asset name with a path in it is refused" ($r.Status -eq "failed") $r.Message
Write-Config
Remove-Item -LiteralPath "$web\LARecompLauncher.exe" -Force
$r = Invoke-SuccessorHandOver -Repo $repo -Source $web
Check "a source without the file is a failure in plain words, not an exception" ($r.Status -eq "failed" -and $r.Message -like "*Nothing was changed*") $r.Message
Set-Content -LiteralPath "$repo\launcher\successor.json" -Value "{ not json" -Encoding UTF8
$r = Invoke-SuccessorHandOver -Repo $repo -Source $web
Check "a damaged successor.json never throws" ($r.Status -eq "failed" -and $r.Message -like "*this version keeps working*") $r.Message

# 5. The python side: the same file read by the release scripts.
$py = Join-Path $here "test_successor.py"
& python.exe -I $py
Check "test_successor.py (read_successor, successor_entries, fetch-successor)" ($LASTEXITCODE -eq 0) "exit $LASTEXITCODE"

# 6. The real file in the repository is off or valid.
try { $real = & python.exe -I -c "import sys; sys.path.insert(0, r'$here'); import cilib; print(bool(cilib.read_successor(r'$repoRoot\launcher\successor.json')))" 2>&1; Check "launcher\successor.json in the repository reads ($real)" ($LASTEXITCODE -eq 0) "$real" } catch { Check "launcher\successor.json reads" $false $_.Exception.Message }

if (-not $Keep) { Remove-Item -LiteralPath $Root -Recurse -Force -ErrorAction SilentlyContinue }
Write-Host ""
if ($script:failed -eq 0) { Write-Host "check-successor: all passed" } else { Write-Host "check-successor: $($script:failed) failed" }
exit $(if ($script:failed -eq 0) { 0 } else { 1 })
