# The launcher calls the same checked hand-over as the build, allowing another offer on request.
param([Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string]$LauncherFolder)
. (Join-Path $PSScriptRoot "successor.ps1")
$extra = @()
# An isolated development run can name its disposable install without changing the registry.
if ($env:MCLA_DEV_SUCCESSOR_INSTALL) { $extra = @("--install", $env:MCLA_DEV_SUCCESSOR_INSTALL) }
if ($env:MCLA_DEV_SUCCESSOR_ROOT) { $extra += @("--fork-test-root", $env:MCLA_DEV_SUCCESSOR_ROOT) }
$result = Invoke-SuccessorHandOver -Repo $Repo -LauncherFolder $LauncherFolder -ConfigPath (Join-Path $PSScriptRoot "successor.json") -SetupArguments $extra -Force
if ($result.Status -ne "offered") { [Console]::Error.WriteLine($result.Message); exit 1 }
if ($result.ProcessId -gt 0) { [Console]::Out.WriteLine("LARecomp setup process id: $($result.ProcessId)") }
