using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.Win32;

namespace MclaLauncher;

// Reads the hand-over's own record; the offer marker only says setup started.
static class SuccessorBanner
{
    static readonly Regex SetupProcessLine = new(@"(?m)^LARecomp setup process id: ([1-9][0-9]*)\s*$", RegexOptions.CultureInvariant);

    internal static string? SetupStatusMessage(bool processRunning) => processRunning ? "LARecomp setup is open." : null;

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
