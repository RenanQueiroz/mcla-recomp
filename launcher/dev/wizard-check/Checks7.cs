using System.Diagnostics;
using System.Text.RegularExpressions;
using MclaLauncher.Setup;

namespace MclaLauncher;

static partial class Program
{
    static void PowerShellChecks(string scratch)
    {
        scratch = Path.GetFullPath(scratch);
        SafeFolder.Delete(scratch);
        Directory.CreateDirectory(scratch);

        string MakeFile(string name)
        {
            var file = Path.Combine(scratch, name);
            Directory.CreateDirectory(Path.GetDirectoryName(file)!);
            File.WriteAllText(file, "");
            return file;
        }

        var system = Path.Combine(scratch, "system");
        var programFiles = Path.Combine(scratch, "Program Files");
        var systemExe = MakeFile(@"system\WindowsPowerShell\v1.0\powershell.exe");
        var programExe = MakeFile(@"Program Files\PowerShell\7\pwsh.exe");
        var pathCore = MakeFile(@"PATH with spaces\pwsh.exe");
        var pathWindows = MakeFile(@"PATH with spaces\powershell.exe");
        var portable = MakeFile(@"portable\pwsh.exe");
        var path = $@"invalid;""{Path.GetDirectoryName(pathCore)}""";
        var noWindows = DevOptions.Parse(["--no-windows-powershell"], _ => null);
        var usePortable = DevOptions.Parse(["--no-windows-powershell", $"--powershell7={portable}"], _ => null);
        var missingPortable = DevOptions.Parse(["--no-windows-powershell", $"--powershell7={portable}.missing"], _ => null);
        var defaultOptions = new DevOptions();
        var absent = Path.Combine(scratch, "absent");

        Check("Windows PowerShell in System32 comes first",
            PowerShellHost.Resolve(system, programFiles, path, defaultOptions)?.FileName == systemExe);
        Check("PowerShell 7 in Program Files comes next",
            PowerShellHost.Resolve(absent, programFiles, path, defaultOptions)?.FileName == programExe);
        Check("PowerShell 7 on PATH comes before Windows PowerShell on PATH",
            PowerShellHost.Resolve(absent, absent, path, defaultOptions)?.FileName == pathCore);
        File.Delete(pathCore);
        Directory.CreateDirectory(pathCore);
        var fallback = PowerShellHost.Resolve(absent, absent, path, defaultOptions);
        Check("Windows PowerShell on PATH is the last fallback", fallback?.FileName == pathWindows);
        Check("the fallback log names the host, its source and the absolute path",
            fallback?.LogLine == $"Using Windows PowerShell from PATH: {pathWindows}");
        Check("a directory named pwsh.exe and a relative PATH entry supply no PowerShell",
            PowerShellHost.Resolve(absent, absent, $@"portable;""{pathCore}""", defaultOptions) == null);
        Check("the developer option hides the usual Windows PowerShell",
            noWindows.Any && PowerShellHost.Resolve(system, programFiles, path, noWindows)?.FileName == programExe);
        Check("it also hides Windows PowerShell on PATH",
            PowerShellHost.Resolve(system, absent, path, noWindows) == null);
        Check("the portable override replaces the installed PowerShell 7 search",
            usePortable.Any && PowerShellHost.Resolve(system, programFiles, path, usePortable)?.FileName == portable);
        Check("the banner names both overrides",
            usePortable.Banner().Contains("Windows PowerShell is hidden") && usePortable.Banner().Contains(portable));
        Check("a missing portable override simulates having no PowerShell",
            PowerShellHost.Resolve(system, programFiles, path, missingPortable) == null);

        using var missingProcess = new Process { StartInfo = new ProcessStartInfo(portable + ".missing") { UseShellExecute = false } };
        try
        {
            PowerShellHost.Start(missingProcess);
            Check("a PowerShell executable that disappears has a plain message", false);
        }
        catch (SetupException ex)
        {
            Check("a PowerShell executable that disappears has a plain message",
                ex.Plain == PowerShellHost.MissingMessage && ex.Plain.Contains("https://aka.ms/install-powershell"));
            Check("the log details give the Windows error number without a stack trace",
                ex.Detail == $"Windows error 2 starting {portable}.missing.");
        }

        // The launcher's real BuildRun still works with an empty PATH, or with a portable host given by the developer.
        var originalPath = Environment.GetEnvironmentVariable("PATH");
        try
        {
            Environment.SetEnvironmentVariable("PATH", "");
            var host = PowerShellHost.Require();
            var portableCheck = DevOptions.Current.PowerShell7 != null && DevOptions.Current.NoWindowsPowerShell;
            var expected = portableCheck ? DevOptions.Current.PowerShell7 : Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
            Check("the real PowerShell is found without PATH", host.FileName == expected && File.Exists(host.FileName), host.FileName);

            var launcher = Path.Combine(scratch, "launcher");
            Directory.CreateDirectory(launcher);
            File.WriteAllText(Path.Combine(launcher, "build-game.ps1"), "Write-Output ('build-game.ps1 ran in PowerShell ' + $PSVersionTable.PSVersion.Major)\r\n");
            var run = new BuildRun(BuildKind.Build, _ => { }, new BuildRunOptions(launcher, Path.Combine(launcher, "logs"), []));
            var finished = run.Completion.Wait(TimeSpan.FromSeconds(60));
            if (!finished) run.Stop();
            Check("BuildRun exits 0", finished && run.Completion.Result == 0);
            var log = File.ReadAllText(run.LogFile);
            Check("the build script ran in the selected PowerShell", log.Contains($"build-game.ps1 ran in PowerShell {(portableCheck ? 7 : 5)}"));
            Check("the build log identifies the host used", log.Contains(host.LogLine), host.LogLine);
        }
        finally { Environment.SetEnvironmentVariable("PATH", originalPath); }

        var repo = FindRepoFolder();
        Check("found the source to check PowerShell starts", repo != null);
        if (repo == null) return;
        var scripts = new[] { Path.Combine(repo, "launcher"), Path.Combine(repo, "scripts") }
            .SelectMany(dir => Directory.EnumerateFiles(dir, "*.ps1"))
            .SelectMany(file => File.ReadLines(file).Where(line => !line.TrimStart().StartsWith('#'))
                .Where(line => Regex.IsMatch(line, @"(?<![$\w])(?:powershell|pwsh)(?:\.exe)?[""']?\s+-\w", RegexOptions.IgnoreCase))
                .Select(_ => Path.GetRelativePath(repo, file))).ToList();
        Check("no player script starts a named PowerShell executable", scripts.Count == 0, string.Join(", ", scripts));
    }

    static string? FindRepoFolder()
    {
        for (var dir = new DirectoryInfo(AppContext.BaseDirectory); dir != null; dir = dir.Parent)
            if (File.Exists(Path.Combine(dir.FullName, "launcher", "src", "Backend.cs"))) return dir.FullName;
        return null;
    }
}
