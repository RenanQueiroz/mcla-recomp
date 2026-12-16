using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.Win32;

namespace MclaLauncher;

// Reads the hand-over's own record; the offer marker only says setup started.
static class SuccessorBanner
{
    static readonly Regex SetupProcessLine = new(@"(?m)^LARecomp setup process id: ([1-9][0-9]*)\s*$", RegexOptions.CultureInvariant);

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr CommandLineToArgvW(string commandLine, out int argumentCount);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern IntPtr LocalFree(IntPtr memory);

    internal static string ActionLabel(bool moving, bool setupOpen, bool moved) =>
        moved ? "Open LARecomp" : moving && !setupOpen ? "Opening..." : "Move to LARecomp";

    internal static string? SetupStatusMessage(bool processRunning) => processRunning ? "LARecomp setup is open." : null;

    internal static string? SetupFile(string forkRepo, string config)
    {
        try
        {
            using var document = JsonDocument.Parse(File.ReadAllText(config));
            if (!document.RootElement.TryGetProperty("setup", out var setup) ||
                !setup.TryGetProperty("asset", out var assetValue) || assetValue.ValueKind != JsonValueKind.String) return null;
            var asset = assetValue.GetString();
            if (string.IsNullOrWhiteSpace(asset) || !Regex.IsMatch(asset, @"^[A-Za-z0-9][A-Za-z0-9._-]{0,100}\.exe$", RegexOptions.CultureInvariant)) return null;
            return Path.Combine(forkRepo, "out", "successor", asset);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException) { return null; }
    }

    internal static bool IsBridgeSetupProcess(string? imagePath, string? commandLine, string forkInstallRoot, string launcherFolder, string setupFile)
    {
        if (string.IsNullOrWhiteSpace(imagePath) || string.IsNullOrWhiteSpace(commandLine)) return false;
        var args = SplitWindowsCommandLine(commandLine);
        // A single-file app may report its extracted image path while argv[0] remains the pinned file.
        if (args.Length == 0 || !Path.GetFileName(imagePath).Equals("LARecompLauncher.exe", StringComparison.OrdinalIgnoreCase)
            || !SamePath(args[0], setupFile)) return false;

        var hasMigration = false;
        var hasLauncherFolder = false;
        for (var i = 1; i + 1 < args.Length; i++)
        {
            if (args[i] == "--migrate-from-fork" && SamePath(args[i + 1], forkInstallRoot)) hasMigration = true;
            if (args[i] == "--launcher-folder" && SamePath(args[i + 1], launcherFolder)) hasLauncherFolder = true;
        }
        return hasMigration && hasLauncherFolder;
    }

    internal static async Task<bool> WaitForSetupExitAsync(Func<Task> waitForExit, Func<bool> hasExited, Action<Exception>? reportWaitError = null)
    {
        try { await waitForExit(); return true; }
        catch (ArgumentException) { return true; }
        catch (Exception ex)
        {
            try { reportWaitError?.Invoke(ex); } catch { }
            while (true)
            {
                try { if (hasExited()) return true; }
                catch (Exception pollError)
                {
                    try { reportWaitError?.Invoke(pollError); } catch { }
                    return false;
                }
                await Task.Delay(250);
            }
        }
    }

    static string[] SplitWindowsCommandLine(string commandLine)
    {
        var argv = CommandLineToArgvW(commandLine, out var count);
        if (argv == IntPtr.Zero) return [];
        try
        {
            var args = new string[count];
            for (var i = 0; i < count; i++) args[i] = Marshal.PtrToStringUni(Marshal.ReadIntPtr(argv, i * IntPtr.Size)) ?? "";
            return args;
        }
        finally { LocalFree(argv); }
    }

    static bool SamePath(string left, string right)
    {
        try
        {
            return string.Equals(Path.TrimEndingDirectorySeparator(Path.GetFullPath(left)),
                Path.TrimEndingDirectorySeparator(Path.GetFullPath(right)), StringComparison.OrdinalIgnoreCase);
        }
        catch (Exception ex) when (ex is ArgumentException or NotSupportedException or PathTooLongException) { return false; }
    }

    internal static int? SetupProcessId(string output) =>
        SetupProcessLine.Match(output) is { Success: true } match && int.TryParse(match.Groups[1].Value, out var pid) ? pid : null;

    public static bool Enabled(string config)
    {
        try
        {
            using var json = JsonDocument.Parse(File.ReadAllText(config));
            return json.RootElement.TryGetProperty("enabled", out var enabled) && enabled.ValueKind == JsonValueKind.True;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException) { return false; }
    }

    public static string? RememberedInstall() => RememberedInstall(Environment.GetEnvironmentVariable, ReadRememberedInstall);

    // A test can point both the record lookup and setup at a disposable install.
    internal static string? RememberedInstall(Func<string, string?> environment, Func<string?> readRegistry) =>
        environment("MCLA_DEV_SUCCESSOR_INSTALL") is { Length: > 0 } path ? path : readRegistry();

    internal static int OpeningDelay(string? value) => int.TryParse(value, out var seconds) ? Math.Clamp(seconds, 0, 10) : 0;

    static string? ReadRememberedInstall()
    {
        try { using var key = Registry.CurrentUser.OpenSubKey(@"Software\LARecomp\Launcher"); return key?.GetValue("InstallPath") as string; }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or System.Security.SecurityException) { return null; }
    }

    public static string? MovedLauncher(string? install, string repo)
    {
        if (string.IsNullOrWhiteSpace(install)) return null;
        try
        {
            var exe = Path.Combine(install, "LARecompLauncher.exe");
            if (!File.Exists(exe)) return null;
            using var json = JsonDocument.Parse(File.ReadAllText(Path.Combine(install, "state", "fork-migration.json")));
            var root = json.RootElement;
            if (!root.TryGetProperty("status", out var status) || status.GetString() != "done"
                || !root.TryGetProperty("forkRepo", out var fork) || fork.GetString() is not { Length: > 0 } saved) return null;
            return string.Equals(Path.TrimEndingDirectorySeparator(Path.GetFullPath(saved)),
                Path.TrimEndingDirectorySeparator(Path.GetFullPath(repo)), StringComparison.OrdinalIgnoreCase) ? exe : null;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or InvalidOperationException or ArgumentException or NotSupportedException) { return null; }
    }
}
