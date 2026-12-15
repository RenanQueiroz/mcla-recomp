using System.Text.RegularExpressions;

namespace MclaLauncher;

internal static class LauncherSourceCheck
{
    static readonly Regex Commit = new(@"\A[0-9a-f]{40,64}\z", RegexOptions.IgnoreCase | RegexOptions.CultureInvariant);

    internal static bool IsOutdated(string builtFrom, int ancestorExitCode, int sourceExitCode, string output)
    {
        if (ancestorExitCode != 0 || sourceExitCode != 0) return false;
        var latest = ParseCommit(output);
        return latest != null && !string.Equals(builtFrom.Trim(), latest, StringComparison.OrdinalIgnoreCase);
    }

    internal static string? ParseCommit(string output)
    {
        var lines = output.Split(['\r', '\n'], StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        return lines.Length == 1 && Commit.IsMatch(lines[0]) ? lines[0] : null;
    }
}
