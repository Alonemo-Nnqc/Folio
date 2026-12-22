using System.Text.Json;
using Folio.Core;
using Folio.Core.Citation;

namespace Folio.App;

/// <summary>What the page can ask of the app. Each area lives in its own file.</summary>
public static partial class Api
{
    static AppModel M = null!;

    public static void Install(AppModel model)
    {
        M = model;
        InstallApp();
        InstallLibrary();
        InstallReader();
        InstallTranslation();
        InstallIntegrations();
        InstallJournalMetrics();
        InstallOcr();
        InstallPackages();
        InstallChat();
        InstallWord();
        WireEvents();
    }

    static void InstallApp()
    {
        Bridge.On("app.boot", a => new
        {
            strings = Loc.IsEnglish ? Loc.EnglishTable : null,
            isEnglish = Loc.IsEnglish,
            settings = AllSettings(),
            version = Updater.CurrentVersion,
            translucency = HostWindow.SupportsTranslucency,
            channel = Updater.Channel,
            captionWidth = a.Window?.CaptionWidthLogical ?? 138,
            windowState = a.Window?.WindowStateName,
            library = LibraryState(full: true),
            rows = RowsState(),
            reading = ReadingState(),
            jobs = JobsState(),
            startupProblem = M.StartupProblem,
            annotationColors = AnnotationColors.All.Select(c => new { key = c.Key, title = Loc.S(c.Title), hex = AnnotationColors.Hex(c.Key) }),
            tagPresets = TagPalette.Presets.Select(c => new { name = Loc.S(c.Name), hex = c.Hex }),
            citationStyles = CitationStyles.All.Select(s => new { raw = s.Raw(), name = s.DisplayName() }),
            referenceFormats = Enum.GetValues<ReferenceFormat>().Select(f => new { raw = f.ToString().ToLowerInvariant(), name = f.DisplayName() }),
            itemTypes = ItemTypes.All.Select(t => new { raw = t.Raw(), name = t.DisplayName() }),
            statuses = Enum.GetValues<ReadStatus>().Select(s => new { raw = (int)s, name = s.DisplayName() }),
            homeFolder = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
            userName = Environment.UserName,
        });
        Bridge.On("app.ready", a =>
        {
            a.Window?.PageReady();
            if (a.Window == App.Main && M.StartupProblem is { } problem) Dialogs.Message(Loc.S("无法打开文献库"), problem).Fire();
            return null;
        });
        Bridge.On("window.close", a => { App.Ui.TryEnqueue(() => a.Window?.Close()); return null; });
        Bridge.On("window.fullScreen", a => { a.Window?.ToggleFullScreen(); return null; });
        Bridge.On("window.resize", a => { a.Window?.BeginResize(a.Str("edge")); return null; });
        Bridge.On("window.caption", a => { a.Window?.SetCaptionColors(a.Str("background"), a.Str("foreground"), a.Bool("animate"), a.Bool("panel")); return null; });
        Bridge.On("window.translucency", a => { a.Window?.SetTranslucency(a.Num("value")); return null; });
        Bridge.On("window.theme", a => { a.Window?.ApplyTheme(a.Bool("dark")); return null; });
        Bridge.On("window.title", a => { if (a.Window != null) a.Window.Text = a.Str("title"); return null; });
        Bridge.On("window.settings", a => { App.OpenSettings(a.OptStr("page") ?? ""); return null; });
        Bridge.On("window.onboarding", _ => { App.OpenOnboarding(); return null; });
        Bridge.On("window.quit", _ => { App.Quit(); return null; });
        Bridge.On("app.restart", _ => { App.Restart(); return null; });
        Bridge.On("app.onboardingDone", a => { M.Settings.OnboardingDone = true; App.Ui.TryEnqueue(() => a.Window?.Close()); return null; });

        Bridge.On("shell.open", a => { Shell.OpenUrl(a.Str("target")); return null; });
        Bridge.On("shell.reveal", a => { Shell.Reveal(a.Str("path")); return null; });
        Bridge.On("shell.copy", a => { Shell.CopyText(a.Str("text"), a.OptStr("html")); return null; });
        Bridge.On("toast.show", a => { M.Toasts.Show(a.Str("message"), a.OptStr("icon") ?? "info"); return null; });
        Bridge.On("toast.run", a => { M.Toasts.Run(a.Int("id")); return null; });
        Bridge.On("drop.paths", a => a.DroppedPaths);
        Bridge.On("pick.file", a => Pickers.OpenFiles(a.OptStr("filter"), a.Bool("multiple", true)));
        Bridge.On("pick.folder", _ => Pickers.Folder());

        Bridge.On("settings.all", _ => AllSettings());
        Bridge.On("settings.set", a =>
        {
            M.Settings.SetRaw(a.Str("key"), a.Node("value"));
            return null;
        });

        Bridge.OnAsync("update.check", _ => M.Updater.Check(userInitiated: true));
        Bridge.On("update.state", _ => M.Updater.State);
        Bridge.OnAsync("update.install", _ => M.Updater.Install());
    }

    /// <summary>The settings as they are stored, with the app's defaults for what was never set.</summary>
    public static Dictionary<string, object?> AllSettings()
    {
        var s = M.Settings;
        var all = new Dictionary<string, object?>
        {
            ["libraryPath"] = M.Library.Root,
            ["openWithMode"] = s.OpenWith.ToString().ToLowerInvariant(),
            ["openWithAppPath"] = s.OpenWithAppPath,
            ["includeSubgroupItems"] = s.IncludeSubgroupItems,
            ["showTranslatedBadge"] = s.ShowTranslatedBadge,
            ["inspectorFloating"] = s.InspectorFloating,
            ["floatingInspectorWidth"] = s.Raw("floatingInspectorWidth")?.GetValue<double>() ?? 340.0,
            ["showReadingRings"] = s.ShowReadingRings,
            ["offerMarkAsRead"] = s.OfferMarkAsRead,
            ["autoRenameFiles"] = s.AutoRenameFiles,
            ["autoPurgeTrash"] = s.AutoPurgeTrash,
            ["crossrefMailto"] = s.CrossrefMailto,
            ["openAlexAPIKey"] = s.OpenAlexApiKey,
            ["readerZoom"] = s.ReaderZoom == ReaderZoom.ActualSize ? "actualSize" : "fitWidth",
            ["readerLayout"] = s.ReaderLayout == ReaderLayout.TwoUp ? "twoUp" : "single",
            ["markupBarPlacement"] = s.Raw("markupBarPlacement")?.ToString() ?? "top",
            ["markupBarAutoHide"] = s.Raw("markupBarAutoHide")?.GetValue<bool>() ?? false,
            ["markupBarHideDelay"] = s.Raw("markupBarHideDelay"),
            ["markupBarTransparency"] = s.Raw("markupBarTransparency"),
            ["markupBarSize"] = s.Raw("markupBarSize"),
            ["markupBarHighlight"] = s.Raw("markupBarHighlight"),
            ["markupBarHiddenTools"] = s.Raw("markupBarHiddenTools"),
            ["reopenReaderTabs"] = s.ReopenReaderTabs,
            ["highlightColor"] = s.HighlightColor,
            ["annotationToolColors"] = s.AnnotationToolColors,
            ["annotationCustomColors"] = s.AnnotationCustomColors,
            ["inkLineWidth"] = s.InkLineWidth,
            ["rectangleLineWidth"] = s.RectangleLineWidth,
            ["textBoxFontSize"] = s.TextBoxFontSize,
            ["returnToSelectAfterPlacing"] = s.ReturnToSelectAfterPlacing,
            ["rememberReadingPosition"] = s.RememberReadingPosition,
            ["showAnnotationTooltips"] = s.ShowAnnotationTooltips,
            ["useZoteroRecognizer"] = s.UseZoteroRecognizer,
            ["markReadingOnOpen"] = s.MarkReadingOnOpen,
            ["readerPageShadows"] = s.ReaderPageShadows,
            ["annotationAuthor"] = s.AnnotationAuthor,
            ["autoRetrieveOnImport"] = s.AutoRetrieveOnImport,
            ["aiAllowWrites"] = s.AiAllowWrites,
            ["browserConnectorEnabled"] = s.BrowserConnectorEnabled,
            ["wordIntegrationEnabled"] = s.WordIntegrationEnabled,
            ["appearance"] = s.Appearance.ToString().ToLowerInvariant(),
            ["language"] = s.Language,
            ["citationStyle"] = s.CitationStyle,
            ["autoCheckUpdates"] = s.AutoCheckUpdates,
            ["updatePrereleases"] = s.UpdatePrereleases,
            ["autoDownloadUpdates"] = s.AutoDownloadUpdates,
            ["backgroundTranslucency"] = s.BackgroundTranslucency,
            ["selectionTranslationEnabled"] = s.SelectionTranslationEnabled,
            ["selectionTranslationTrigger"] = s.SelectionTranslationTrigger,
            ["selectionTranslationService"] = s.SelectionTranslationService,
            ["selectionTranslationShortcut"] = s.SelectionTranslationShortcut,
            ["selectionTranslationFallback"] = s.SelectionTranslationFallback,
            ["readerToolbar"] = s.ReaderToolbar,
            ["translationParallelJobs"] = s.TranslationParallelJobs,
            ["translationParallelTotal"] = s.TranslationParallelTotal,
            ["autoTranslateImports"] = s.AutoTranslateImports,
            ["onboardingDone"] = s.OnboardingDone,
            ["openReaderTabs"] = s.OpenReaderTabs,
            ["sidebarCollapsedGroups"] = s.SidebarCollapsedGroups,
            ["readerEraserSize"] = s.ReaderEraserSize,
            ["journalMetricsAutoFetch"] = s.JournalMetricsAutoFetch,
            ["columnWidths"] = s.ColumnWidths,
            ["visibleColumns"] = s.VisibleColumns,
            ["sidebarWidth"] = s.Raw("sidebarWidth")?.GetValue<double>() ?? 210.0, // the macOS window's
            ["inspectorWidth"] = s.Raw("inspectorWidth")?.GetValue<double>() ?? 270.0,
            ["inspectorVisible"] = s.InspectorVisible,
            ["sidebarVisible"] = s.SidebarVisible,
            ["settingsPane"] = s.Raw("settingsPane")?.ToString() ?? "general",
            ["settingsSidebarWidth"] = s.Raw("settingsSidebarWidth")?.GetValue<double>() ?? 212.0,
            ["readerSidebarWidth"] = s.Raw("readerSidebarWidth")?.GetValue<double>() ?? 220.0,
            ["readerSidebarTab"] = s.Raw("readerSidebarTab")?.ToString() ?? "thumbnails",
            ["readerSidebarVisible"] = s.Raw("readerSidebarVisible")?.GetValue<bool>() ?? true,
            // Reading chat (CHAT-14), with the macOS defaults.
            ["readerRightTab"] = s.Raw("readerRightTab")?.ToString() ?? "notes",
            ["chatAgent"] = s.Raw("chatAgent")?.ToString() ?? "",
            ["chatAccess"] = s.Raw("chatAccess")?.ToString() ?? "full",
            ["chatLanguage"] = s.Raw("chatLanguage")?.ToString() ?? "",
            ["agentMemoryUpdates"] = s.AgentMemoryUpdates,
            ["chatSkillsFolder"] = s.Raw("chatSkillsFolder")?.ToString() ?? "",
            ["chatHiddenAgents"] = s.Raw("chatHiddenAgents")?.ToString() ?? "",
            ["chatDisabledSkills"] = s.Raw("chatDisabledSkills")?.ToString() ?? "",
        };
        // 设置 ▸ Markdown: what was set (the page has the defaults).
        foreach (var key in AppSettings.MarkdownKeys) if (s.Raw(key) is { } value) all[key] = value;
        return all;
    }

    static void WireEvents()
    {
        M.SnapshotChanged += () => App.EmitToDocuments("library", LibraryState(full: false));
        M.ReadingProgressChanged += () => App.EmitToDocuments("reading", ReadingState());
        M.RowsChanged += () => App.Main?.Bridge.Emit("rows", RowsState());
        M.RevealRequested += id => App.Main?.Bridge.Emit("reveal", id);
        M.OpenInReaderRequested += (file, page, quote) => App.Main?.Bridge.Emit("reader.open", new { fileId = file.Id, page, quote });
        M.LibraryWillChange += () => App.Main?.Bridge.Emit("library.willChange", null);
        M.Updater.StateChanged += () => App.Ui.TryEnqueue(() => { foreach (var window in App.DocumentWindows) window.Bridge.Emit("update", M.Updater.State); });
        M.Translations.JobsChanged += () => App.EmitToDocuments("translation.jobs", JobsState());
        M.Translations.ProgressChanged += _ => App.EmitToDocuments("translation.jobs", JobsState());
        M.Connector.StateChanged += () => App.Broadcast("connector", ConnectorState());
        M.WordBridge.StateChanged += () => App.Ui.TryEnqueue(() => App.Broadcast("word.bridge", WordBridgeState()));
        M.WordSessions.Changed += () => App.Ui.TryEnqueue(() => { M.WordSessionsChanged(); App.Broadcast("word.sessions", WordSessionsState()); });
        M.WordPicker.Changed += () => App.Ui.TryEnqueue(() => App.Broadcast("word.picker.changed", null));
        M.Settings.Changed += key => App.Ui.TryEnqueue(() =>
        {
            if (key == "browserConnectorEnabled")
            {
                if (M.Settings.BrowserConnectorEnabled) M.Connector.Start(); else M.Connector.Stop();
            }
            if (key == "wordIntegrationEnabled")
            {
                if (M.Settings.WordIntegrationEnabled) M.WordBridge.Start(); else M.WordBridge.Stop();
            }
            if (key == "includeSubgroupItems") M.Refresh();
            if (key is "translationParallelJobs" or "translationParallelTotal") M.Translations.ParallelChanged();
            App.Broadcast("settings", AllSettings());
        });
    }

    static long Ms(DateTime t) => new DateTimeOffset(t.Kind == DateTimeKind.Unspecified ? DateTime.SpecifyKind(t, DateTimeKind.Utc) : t).ToUnixTimeMilliseconds();
    static long? Ms(DateTime? t) => t is { } v ? Ms(v) : null;
}
