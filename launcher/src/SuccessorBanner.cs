using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Text.RegularExpressions;
using Microsoft.Win32;

namespace MclaLauncher;

// Reads the hand-over's own record; the offer marker only says setup started.
static class SuccessorBanner
{
    internal const string OfferMessage = "LARecomp continues this project. Choose Move to LARecomp and it installs LARecomp and brings over your save, achievements and language. There is nothing to download from GitHub.";
    internal const string SetupOpenStatus = "LARecomp setup is open.";
    internal const string SetupOpenInstructions = "Continue in its window to install LARecomp and bring over your save, achievements and language.";
    internal const string SetupOpenMessage = SetupOpenStatus + " " + SetupOpenInstructions;
    internal const string MovedMessage = "LARecomp is installed, with your save, achievements and language. Open it here.";
    internal const string LearnMoreAutomationName = "Learn more about LARecomp on GitHub";
    static readonly Regex SetupProcessLine = new(@"(?m)^LARecomp setup process id: ([1-9][0-9]*)\s*$", RegexOptions.CultureInvariant);

    internal readonly record struct SetupLookup(bool Succeeded, int? ProcessId);

    internal sealed class BridgeSetupState
    {
        internal enum LookupDisposition { Ignored, Failed, Missing, Adopted, Cleared }
        internal readonly record struct LookupTicket(long Sequence, long AdoptionVersion);
        internal readonly record struct LookupObservation(LookupTicket Ticket, SetupLookup Lookup);

        long sequence;
        long activeLookupSequence;
        long adoptionVersion;

        internal bool Moving { get; private set; }
        internal bool SetupOpen { get; private set; }
        internal bool ActionBusy { get; private set; }
        internal bool LookupInFlight { get; private set; }
        internal int? ProcessId { get; private set; }

        internal bool BeginMove()
        {
            if (ActionBusy || ProcessId is not null) return false;
            ActionBusy = true;
            Moving = true;
            SetupOpen = false;
            return true;
        }

        internal bool TryBeginLookup(out LookupTicket ticket)
        {
            if (LookupInFlight)
            {
                ticket = default;
                return false;
            }
            LookupInFlight = true;
            activeLookupSequence = ++sequence;
            ticket = new(activeLookupSequence, adoptionVersion);
            return true;
        }

        internal LookupDisposition Apply(LookupObservation observation, bool clearWhenMissing)
        {
            if (!LookupInFlight || observation.Ticket.Sequence != activeLookupSequence)
                return LookupDisposition.Ignored;
            LookupInFlight = false;
            if (observation.Ticket.AdoptionVersion != adoptionVersion)
                return LookupDisposition.Ignored;

            if (!observation.Lookup.Succeeded)
            {
                if (!ActionBusy && ProcessId is null) ReleaseIfNoSetup();
                return LookupDisposition.Failed;
            }
            if (observation.Lookup.ProcessId is int processId)
            {
                Adopt(processId);
                return LookupDisposition.Adopted;
            }
            if (clearWhenMissing && ProcessId is not null)
            {
                Clear();
                return LookupDisposition.Cleared;
            }
            return LookupDisposition.Missing;
        }

        internal bool Adopt(int processId)
        {
            if (processId <= 0) return false;
            var changed = ProcessId != processId;
            if (changed) adoptionVersion++;
            ProcessId = processId;
            ActionBusy = true;
            Moving = true;
            SetupOpen = true;
            return changed;
        }

        internal bool SetupExited(int processId)
        {
            if (ProcessId != processId) return false;
            Clear();
            return true;
        }

        internal void ReleaseIfNoSetup()
        {
            if (ProcessId is null) Clear();
        }

        void Clear()
        {
            ProcessId = null;
            ActionBusy = false;
            Moving = false;
            SetupOpen = false;
            // Clearing the adopted process does not cancel a lookup already running; its result will be stale by version.
            adoptionVersion++;
        }
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern IntPtr CommandLineToArgvW(string commandLine, out int argumentCount);

    [DllImport("kernel32.dll", SetLastError = true)]
    static extern IntPtr LocalFree(IntPtr memory);

    internal static string ActionLabel(bool moving, bool setupOpen, bool moved) =>
        moved ? "Open LARecomp" : moving && !setupOpen ? "Opening..." : "Move to LARecomp";

    internal static bool ShouldContinueToHandOver(SetupLookup lookup) => !lookup.Succeeded || lookup.ProcessId is null;

    internal static string? SetupStatusMessage(bool processRunning) => processRunning ? SetupOpenStatus : null;

    internal static string SetupProcessName(string setupFile) => Path.GetFileNameWithoutExtension(setupFile);

    internal static SetupLookup LookupByImageName(string setupFile, Func<string, int> processCount, Func<string, SetupLookup> inspect)
    {
        var processName = SetupProcessName(setupFile);
        if (string.IsNullOrWhiteSpace(processName)) return new(false, null);
        var count = processCount(processName);
        return count == 0 ? new(true, null) : inspect(processName);
    }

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
        var setupName = Path.GetFileName(setupFile);
        if (args.Length == 0 || string.IsNullOrEmpty(setupName)
            || !Path.GetFileName(imagePath).Equals(setupName, StringComparison.OrdinalIgnoreCase)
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

    internal static bool TryFindBridgeSetupProcessId(string output, string forkInstallRoot, string launcherFolder, string setupFile, out int? processId)
    {
        processId = null;
        try
        {
            using var document = JsonDocument.Parse(output);
            if (document.RootElement.ValueKind != JsonValueKind.Array) return false;
            foreach (var process in document.RootElement.EnumerateArray())
            {
                if (process.ValueKind != JsonValueKind.Object
                    || !process.TryGetProperty("ProcessId", out var processIdValue)
                    || !processIdValue.TryGetInt32(out var candidateId)) continue;
                var imagePath = process.TryGetProperty("ExecutablePath", out var imageValue) && imageValue.ValueKind == JsonValueKind.String
                    ? imageValue.GetString() : null;
                var commandLine = process.TryGetProperty("CommandLine", out var commandValue) && commandValue.ValueKind == JsonValueKind.String
                    ? commandValue.GetString() : null;
                if (!IsBridgeSetupProcess(imagePath, commandLine, forkInstallRoot, launcherFolder, setupFile)) continue;
                processId = candidateId;
                return true;
            }
            return true;
        }
        catch (JsonException) { return false; }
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
