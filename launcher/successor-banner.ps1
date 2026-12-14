# The launcher calls the same checked hand-over as the build, allowing another offer on request.
param([Parameter(Mandatory)][string]$Repo, [Parameter(Mandatory)][string]$LauncherFolder)
. (Join-Path $PSScriptRoot "successor.ps1")
$result = Invoke-SuccessorHandOver -Repo $Repo -LauncherFolder $LauncherFolder -ConfigPath (Join-Path $PSScriptRoot "successor.json") -Force
if ($result.Status -ne "offered") { [Console]::Error.WriteLine($result.Message); exit 1 }
