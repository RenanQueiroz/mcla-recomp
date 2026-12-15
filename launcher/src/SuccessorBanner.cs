using System.Collections;
using System.Diagnostics;
using System.Globalization;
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

    internal static bool IsBridgeSetupProcess(string? imagePath, string? commandLine, string forkRepo, string launcherFolder)
    {
        if (string.IsNullOrWhiteSpace(imagePath) || string.IsNullOrWhiteSpace(commandLine)) return false;
        var args = SplitWindowsCommandLine(commandLine);
        if (args.Length == 0 || !Path.GetFileName(imagePath).Equals("LARecompLauncher.exe", StringComparison.OrdinalIgnoreCase)
            || !SamePath(args[0], imagePath)) return false;

        var hasMigration = false;
        var hasLauncherFolder = false;
        for (var i = 1; i + 1 < args.Length; i++)
        {
            if (args[i] == "--migrate-from-fork" && SamePath(args[i + 1], forkRepo)) hasMigration = true;
            if (args[i] == "--launcher-folder" && SamePath(args[i + 1], launcherFolder)) hasLauncherFolder = true;
        }
        return hasMigration && hasLauncherFolder;
    }

    internal static int? FindRunningBridgeSetup(string forkRepo, string launcherFolder)
    {
        object? locator = null;
        object? services = null;
        object? processes = null;
        try
        {
            var locatorType = Type.GetTypeFromProgID("WbemScripting.SWbemLocator", throwOnError: false);
            if (locatorType == null || Activator.CreateInstance(locatorType) is not { } made) return null;
            locator = made;
            dynamic locatorDispatch = locator;
            services = locatorDispatch.ConnectServer(".", @"root\cimv2");
            dynamic serviceDispatch = services;
            processes = serviceDispatch.ExecQuery("SELECT ProcessId, ExecutablePath, CommandLine FROM Win32_Process WHERE Name='LARecompLauncher.exe'");
            foreach (var entry in (IEnumerable)processes)
            {
                if (entry == null) continue;
                try
                {
                    dynamic process = entry;
                    var imagePath = process.ExecutablePath as string;
                    var commandLine = process.CommandLine as string;
                    var processId = Convert.ToInt32((object)process.ProcessId, CultureInfo.InvariantCulture);
                    if (IsBridgeSetupProcess(imagePath, commandLine, forkRepo, launcherFolder)) return processId;
                }
                finally { ReleaseCom(entry); }
            }
        }
        catch (Exception ex) { Debug.WriteLine($"successor setup lookup: {ex.Message}"); }
        finally
        {
            ReleaseCom(processes);
            ReleaseCom(services);
            ReleaseCom(locator);
        }
        return null;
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

    static void ReleaseCom(object? value)
    {
        if (value != null && Marshal.IsComObject(value))
        {
            try { Marshal.ReleaseComObject(value); } catch (Exception) { }
        }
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
