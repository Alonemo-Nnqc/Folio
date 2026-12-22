using System.Text.Json.Nodes;
using Folio.Core;
using Folio.Core.Citation;
using Folio.Core.Word;

namespace Folio.App;

/// <summary>One item sent by the picker page when the user accepts a citation.</summary>
public sealed class WordPickerSubmitItem
{
    public string Id { get; set; } = "";
    public string? Locator { get; set; }
    public string? Label { get; set; }
    public string? Prefix { get; set; }
    public string? Suffix { get; set; }
    public WordCitationItemMode Mode { get; set; }
}

/// <summary>
/// The citation picker opened by the Word add-in's Insert/Edit Citation button. One picker window at a time is enough
/// for the foreground Word document; a new request replaces the pending state before the page is told to reload it.
/// </summary>
public sealed class WordPickerCoordinator(AppModel model)
{
    sealed class PickerState
    {
        public string RequestId { get; init; } = "";
        public string SessionId { get; init; } = "";
        public string DocumentName { get; init; } = "";
        public CitationStyle Style { get; init; }
        public string ClusterId { get; init; } = "";
        public bool Editing { get; init; }
        public List<WordCitationItem> Items { get; init; } = [];
    }

    readonly object _lock = new();
    PickerState? _current;
    public event Action? Changed;

    public void Open(WordCiteRequest request)
    {
        WordFields.TryParseCitation(request.Instruction, out var existing);
        var style = request.Style is { } requested && requested != CitationStyle.Bibtex ? requested : model.DefaultStyle;
        var state = new PickerState
        {
            RequestId = request.RequestId,
            SessionId = request.SessionId,
            DocumentName = request.DocumentName,
            Style = style,
            ClusterId = existing?.Id ?? "",
            Editing = existing != null,
            Items = existing?.Items.Select(CopyItem).ToList() ?? [],
        };
        PickerState? replaced;
        lock (_lock)
        {
            replaced = _current;
            _current = state;
        }
        if (replaced != null && replaced.RequestId != state.RequestId) CancelCommand(replaced.RequestId);
        Changed?.Invoke();
    }

    public object? State(string? requestId = null)
    {
        PickerState? state;
        lock (_lock) state = _current;
        if (state == null) return null;
        if (!string.IsNullOrEmpty(requestId) && state.RequestId != requestId) return null;
        return new
        {
            requestId = state.RequestId,
            sessionId = state.SessionId,
            documentName = state.DocumentName,
            style = state.Style.Raw(),
            styleName = state.Style.DisplayName(),
            editing = state.Editing,
            clusterId = state.ClusterId,
            items = state.Items.Select(DescribePickerItem).ToList(),
        };
    }

    public List<object> Search(string? query)
    {
        var snapshot = model.Snapshot;
        var rows = ViewResolver.Rows(new ViewQuery(ViewScope.All, (query ?? "").Trim(), SearchWholeLibrary: false,
            IncludeSubgroupItems: true, Sort: new SortState(SortColumn.Title, true)), snapshot);
        return rows.Select(id => snapshot.Items[id]).Where(item => item.Kind == ItemKind.Regular).Take(80)
            .Select(item => (object)DescribeItem(item)).ToList();
    }

    public async Task<WordCommandResult> SubmitAsync(string requestId, List<WordPickerSubmitItem> items)
    {
        PickerState? state;
        lock (_lock) state = _current?.RequestId == requestId ? _current : null;
        if (state == null) return new WordCommandResult { Ok = false, Error = Loc.S("引用弹窗已关闭或已过期") };

        var cluster = new WordCitationCluster
        {
            Id = string.IsNullOrEmpty(state.ClusterId) ? WordDocumentSync.NewClusterId() : state.ClusterId,
        };
        foreach (var submitted in items)
        {
            if (model.Entry(submitted.Id) is not { } entry) continue;
            var item = WordCitationItem.FromEntry(entry);
            item.Locator = Clean(submitted.Locator);
            item.Label = Clean(submitted.Label);
            item.Prefix = Clean(submitted.Prefix);
            item.Suffix = Clean(submitted.Suffix);
            item.Mode = submitted.Mode;
            cluster.Items.Add(item);
        }
        string? instruction = cluster.Items.Count == 0 ? null : WordFields.CitationInstruction(cluster);

        if (!model.WordBridge.ClientConnected)
            return new WordCommandResult { Ok = false, Error = Loc.S("Word 加载项未连接，请确认 Word 已打开并且已启用 Folio 加载项。") };

        var command = new WordCommand
        {
            Id = WordBridgeServer.NewCommandId(),
            Type = WordCommandTypes.ApplyCitation,
            RequestId = requestId,
            Instruction = instruction,
        };
        var result = await model.WordBridge.ExecuteAsync(command, TimeSpan.FromSeconds(90));
        if (result.Ok)
        {
            lock (_lock)
            {
                if (_current?.RequestId == requestId) _current = null;
            }
            Changed?.Invoke();
        }
        return result;
    }

    public void Cancel(string? requestId)
    {
        PickerState? state;
        lock (_lock)
        {
            if (_current == null) return;
            if (!string.IsNullOrEmpty(requestId) && _current.RequestId != requestId) return;
            state = _current;
            _current = null;
        }
        CancelCommand(state.RequestId);
        Changed?.Invoke();
    }

    public void CancelCurrent() => Cancel(null);

    void CancelCommand(string requestId)
    {
        if (!model.WordBridge.ClientConnected) return;
        var command = new WordCommand
        {
            Id = WordBridgeServer.NewCommandId(),
            Type = WordCommandTypes.CancelCite,
            RequestId = requestId,
        };
        _ = model.WordBridge.ExecuteAsync(command, TimeSpan.FromSeconds(5));
    }

    static WordCitationItem CopyItem(WordCitationItem item) => new()
    {
        Id = item.Id,
        Key = item.Key,
        Locator = item.Locator,
        Label = item.Label,
        Prefix = item.Prefix,
        Suffix = item.Suffix,
        Mode = item.Mode,
        ItemData = item.ItemData?.DeepClone() as JsonObject,
    };

    object DescribePickerItem(WordCitationItem item)
    {
        var snapshot = model.Snapshot;
        string title = "", authors = "", venue = "";
        int? year = null;
        bool missing = true;
        if (snapshot.Items.TryGetValue(item.Id, out var live) && live.Kind == ItemKind.Regular)
        {
            missing = false;
            title = live.Title;
            authors = AuthorFormatter.ListDisplay(live.Authors);
            year = live.Year;
            venue = live.Source ?? "";
        }
        else if (item.ItemData is { } data)
        {
            title = data["title"]?.ToString() ?? "";
            var people = new List<Author>();
            if (data["author"] is JsonArray array)
            {
                foreach (var person in array.OfType<JsonObject>())
                {
                    if (person["literal"] is { } literal) people.Add(new Author(literal.ToString()));
                    else if (person["family"] is { } family) people.Add(new Author(family.ToString(), person["given"]?.ToString() ?? ""));
                }
            }
            authors = AuthorFormatter.ListDisplay(people);
            if (data["issued"]?["date-parts"] is JsonArray { Count: > 0 } parts && parts[0] is JsonArray first
                && int.TryParse(first.FirstOrDefault()?.ToString(), out var parsedYear))
                year = parsedYear;
            venue = data["container-title"]?.ToString() ?? data["publisher"]?.ToString() ?? "";
        }
        return new
        {
            id = item.Id,
            locator = item.Locator,
            label = item.Label,
            prefix = item.Prefix,
            suffix = item.Suffix,
            mode = item.Mode,
            title = title.Length > 0 ? title : Loc.S("未知条目"),
            authors,
            year,
            venue,
            missing,
        };
    }

    static object DescribeItem(Item item) => new
    {
        id = item.Id,
        title = item.Title,
        authors = AuthorFormatter.ListDisplay(item.Authors),
        year = item.Year,
        venue = item.Source ?? "",
        citeKey = item.CitationKey ?? "",
    };

    static string? Clean(string? value) => string.IsNullOrWhiteSpace(value) ? null : value.Trim();
}
