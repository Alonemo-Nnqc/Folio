using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Folio.Core.Translate.Services;

/// <summary>Actual Codex process launches share the same cap and cooldown, including terminology,
/// images, repairs and different papers. A 429 pauses new launches before the slot is handed back.</summary>
sealed class CodexProcessGate(int concurrency)
{
    internal const int MaxConcurrent = 2;
    internal static readonly CodexProcessGate Shared = new(MaxConcurrent);
    readonly SemaphoreSlim _slots = new(concurrency);
    readonly RateGate _cooldown = new();

    internal async Task<string> Run(Func<Task<string>> body, CancellationToken cancel)
    {
        await _slots.WaitAsync(cancel);
        try
        {
            await _cooldown.Wait(cancel);
            cancel.ThrowIfCancellationRequested();
            return await body();
        }
        catch (ProviderError e) when (e.Kind == ProviderError.Kinds.Http && e.Status == 429)
        {
            double seconds = Math.Clamp(e.RetryAfter ?? 8, 2, 60);
            await _cooldown.Pause(seconds);
            throw new ProviderError(e.Kind, e.Detail, e.Host, e.Status) { RetryAfter = seconds };
        }
        finally { _slots.Release(); }
    }
}

static class CodexTranslation
{
    internal const int Timeout = 180;
    internal const int Attempts = 3;

    internal static double? RetryAfter(string text)
    {
        var m = Regex.Match(text, @"(?i)retry[-_ ]after[""\s:=]+(\d+(?:\.\d+)?)(?=[\s"",;)]|$)|try again in\s+(\d+(?:\.\d+)?)\s*(ms|s(?:ec(?:onds?)?)?)\b");
        if (!m.Success) return null;
        var number = m.Groups[1].Success ? m.Groups[1].Value : m.Groups[2].Value;
        return double.TryParse(number, NumberStyles.AllowDecimalPoint, CultureInfo.InvariantCulture, out var seconds)
            ? m.Groups[3].Value.Equals("ms", StringComparison.OrdinalIgnoreCase) ? seconds / 1000 : seconds : null;
    }

    /// <summary>JSONL reconnect messages can be followed by success. A terminal turn.failed is never a reply.</summary>
    internal static string Reply(int status, string stdout, string stderr, string outputFile)
    {
        string? terminal = null, incidental = null;
        foreach (var line in stdout.Split('\n').Reverse())
        {
            if (!line.Contains("\"turn.failed\"") && (incidental != null || !line.Contains("\"error\""))) continue;
            try
            {
                using var json = JsonDocument.Parse(line);
                if (json.RootElement is not { ValueKind: JsonValueKind.Object } evt) continue;
                static string? String(JsonElement obj, string name) => obj.TryGetProperty(name, out var val) && val.ValueKind == JsonValueKind.String ? val.GetString() : null;
                switch (String(evt, "type"))
                {
                    case "turn.failed":
                        terminal = evt.TryGetProperty("error", out var error) && error.ValueKind == JsonValueKind.Object
                            ? String(error, "message") ?? "Codex turn failed" : "Codex turn failed";
                        break;
                    case "error": incidental ??= String(evt, "message"); break;
                }
                if (terminal != null) break;
            }
            catch (JsonException) { }
        }
        if (status == 0 && terminal == null)
        {
            try { if (Text.NonEmpty(File.ReadAllText(outputFile).Trim()) is { } reply) return reply; }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
        var message = terminal ?? incidental ?? MarkedError(stderr + "\n" + stdout) ?? Text.NonEmpty(stderr.Trim())
            ?? $"Codex exited without a final reply (exit {status})";
        throw AgentFailure.Classify(message, LocalAgent.Codex);
    }

    internal static string? MarkedError(string text) => AgentFailure.StripAnsi(text).Split('\n').Select(l => l.Trim()).LastOrDefault(l =>
        l.StartsWith("ERROR:", StringComparison.OrdinalIgnoreCase) && !l.StartsWith("ERROR: Reconnecting", StringComparison.OrdinalIgnoreCase));
}
