param([string]$RepoPath = "")
# The source paths represented by the launcher's shipped folder. Keep this list
# tied to the project file: source under src, the build script, and every linked
# file copied or compiled outside src.
function Get-LauncherSourcePaths([string]$RepoPath) {
    $repo = [IO.Path]::GetFullPath($RepoPath).TrimEnd('\')
    $projectPath = Join-Path $repo 'launcher\src\MclaLauncher.csproj'
    if (-not (Test-Path -LiteralPath $projectPath)) { throw "launcher project was not found: $projectPath" }
    [xml]$project = [IO.File]::ReadAllText($projectPath)

    $paths = New-Object 'System.Collections.Generic.List[string]'
    $paths.Add('launcher/src')
    $paths.Add('launcher/build-launcher.ps1')
    $paths.Add('launcher/LICENSE')
    $paths.Add('scripts/ci/launcher-source.ps1')
    $paths.Add('scripts/ci/publish-launcher.ps1')
    $paths.Add('scripts/ci/launcher-notices.py')
    $paths.Add('scripts/ci/zipdir.py')
    foreach ($item in $project.SelectNodes('//*[@Include]')) {
        $copied = $item.CopyToOutputDirectory -or $item.CopyToPublishDirectory
        if ($item.LocalName -notin @('Content', 'Compile', 'EmbeddedResource', 'Resource', 'Page', 'ApplicationDefinition', 'AdditionalFiles') -and -not $copied) { continue }
        $include = [string]$item.Include
        if (-not $include -or $include.Contains(';') -or $include.Contains('$(')) {
            throw "launcher project has a source include the source-commit check cannot resolve: $include"
        }
        $full = [IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $projectPath) $include))
        if (-not $full.StartsWith($repo + '\', [StringComparison]::OrdinalIgnoreCase)) {
            throw "launcher project source is outside the repository: $include"
        }
        $relative = $full.Substring($repo.Length + 1).Replace('\', '/')
        if (-not $relative.StartsWith('launcher/src/', [StringComparison]::OrdinalIgnoreCase)) {
            $paths.Add($relative)
        }
    }
    return @($paths | Sort-Object -Unique)
}

function Get-LauncherSourceCommit([string]$RepoPath) {
    $repo = [IO.Path]::GetFullPath($RepoPath)
    . (Join-Path $repo 'scripts\mcla-lib.ps1')
    Set-GitEnvironment
    $paths = Get-LauncherSourcePaths $repo
    $commit = & git.exe -C $repo log -1 --format=%H -- $paths
    if ($LASTEXITCODE -ne 0 -or -not $commit) { throw "git log could not name the commit of the launcher's source (a shallow clone?)" }
    return [string]$commit
}

if ($MyInvocation.InvocationName -ne '.' -and $RepoPath) { Get-LauncherSourceCommit $RepoPath }
