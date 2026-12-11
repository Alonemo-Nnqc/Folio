using Folio.Core.Translate.Services;

namespace Folio.Core.Chat;

// Port of macos/.../FolioChat/ChatProbe.swift.

/// <summary>What an agent offers — its models, each with the thinking levels the agent states for it — read by starting
/// it once in a scratch folder (CHAT-03), so the picker can show them for agents the chat is not using yet. Only agents
/// that list their models without opening a session are probed (Codex, Claude Code, pi): others would leave an empty
/// session in their own history, and show what they offer once a chat starts them.</summary>
public static class ChatProbe
{
    public static readonly LocalAgent[] Probed = [LocalAgent.Codex, LocalAgent.Claude, LocalAgent.Pi];

    public static async Task<IReadOnlyList<ConfigOption>?> Options(LocalAgent agent, string? executable)
    {
        if (!Probed.Contains(agent) || executable == null) return null;
        var folder = Path.Combine(Path.GetTempPath(), $"folio-probe-{agent.ToString().ToLowerInvariant()}-{Guid.NewGuid():N}");
        Directory.CreateDirectory(folder);
        IChatDriver? driver = null;
        try
        {
            driver = await ChatDrivers.Make(new ChatSetup(agent, executable, folder) { Probing = true });
            var reported = new TaskCompletionSource<IReadOnlyList<ConfigOption>?>(TaskCreationOptions.RunContinuationsAsynchronously);
            driver.Events += e =>
            {
                if (e is ChatEvent.Options o && o.List.Any(x => x.Category == OptionCategory.Model)) reported.TrySetResult(o.List);
            };
            var started = driver.Start();
            var first = await Task.WhenAny(reported.Task, started.ContinueWith(_ => (IReadOnlyList<ConfigOption>?)null), Task.Delay(TimeSpan.FromSeconds(20)).ContinueWith(_ => (IReadOnlyList<ConfigOption>?)null));
            if (first == reported.Task) return reported.Task.Result;
            // Started without a word yet: what it reports right after still counts, within the time.
            if (started.IsCompletedSuccessfully)
                return await Task.WhenAny(reported.Task, Task.Delay(TimeSpan.FromSeconds(3)).ContinueWith(_ => (IReadOnlyList<ConfigOption>?)null)).Result;
            return null;
        }
        catch { return null; }
        finally
        {
            if (driver != null) try { await driver.Close(); } catch { }
            try { Directory.Delete(folder, true); } catch { }
        }
    }
}
