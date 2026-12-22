using System.Text.Json;
using Folio.Core;
using Folio.Core.Citation;
using Folio.Core.Word;

namespace Folio.App;

/// <summary>The Word add-in's side of the interface: the citation picker, Word sessions (sidebar and citation column), quick citation and the add-in's registration.</summary>
public static partial class Api
{
    static void InstallWord()
    {
        Bridge.On("word.sessions", _ => WordSessionsState());
        Bridge.On("word.bridge", _ => WordBridgeState());
        Bridge.On("word.status", _ => WordStatusState());

        Bridge.On("word.picker.state", a => M.WordPicker.State(a.OptStr("requestId")));
        Bridge.On("word.picker.search", a => M.WordPicker.Search(a.OptStr("query")));
        Bridge.OnAsync("word.picker.submit", async a =>
        {
            var items = ParsePickerItems(a);
            var result = await M.WordPicker.SubmitAsync(a.Str("requestId"), items);
            if (result.Ok) App.CloseWordPicker();
            return new { ok = result.Ok, error = result.Error };
        });
        Bridge.On("word.picker.cancel", a =>
        {
            M.WordPicker.Cancel(a.OptStr("requestId"));
            App.CloseWordPicker();
            return null;
        });

        Bridge.OnAsync("word.quickCite", async a =>
        {
            var ids = a.Strs("ids");
            var result = ids.Count == 0
                ? new WordCommandResult { Ok = false, Error = Loc.S("没有可引用的文献") }
                : await M.WordBridge.QuickCiteAsync(ids);
            return new { ok = result.Ok, error = result.Error };
        });

        Bridge.On("word.addin.install", _ =>
        {
            var status = WordAddinRegistration.Install();
            App.Broadcast("word.status", WordStatusState());
            return status;
        });
        Bridge.On("word.addin.uninstall", _ =>
        {
            var status = WordAddinRegistration.Uninstall();
            App.Broadcast("word.status", WordStatusState());
            return status;
        });
    }

    static List<WordPickerSubmitItem> ParsePickerItems(Args a)
    {
        if (!a.Has("items")) return [];
        try { return a.Raw("items").Deserialize<List<WordPickerSubmitItem>>(WordJson.Options) ?? []; }
        catch (JsonException) { return []; }
    }

    public static object WordSessionsState()
    {
        var sessions = M.WordSessions.Sessions;
        return new
        {
            activeSessionId = M.WordSessions.ActiveSessionId,
            sessions = sessions.Select(s => new
            {
                sessionId = s.SessionId,
                documentName = s.DocumentName,
                style = s.Style.Raw(),
                styleName = s.Style.DisplayName(),
                active = s.Active,
                updatedAt = s.UpdatedAt,
                items = s.Items,
            }).ToList(),
        };
    }

    public static object WordBridgeState() => new
    {
        enabled = M.Settings.WordIntegrationEnabled,
        state = M.WordBridge.State.ToString().ToLowerInvariant(),
        port = M.WordBridge.Port,
        failureReason = M.WordBridge.FailureReason,
        connected = M.WordBridge.ClientConnected,
    };

    public static object WordStatusState() => new
    {
        enabled = M.Settings.WordIntegrationEnabled,
        bridge = WordBridgeState(),
        addin = WordAddinRegistration.Query(),
    };
}
