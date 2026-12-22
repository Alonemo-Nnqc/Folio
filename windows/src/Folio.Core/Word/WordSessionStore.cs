using Folio.Core.Citation;

namespace Folio.Core.Word;

/// <summary>
/// The Word documents Folio currently knows about, in memory only (never written to the library database): the sidebar's
/// temporary Word collections and the citation column read from here. Safe to use from any thread; Changed is raised
/// outside the lock and has to be marshalled by the subscriber when it touches the interface.
/// </summary>
public sealed class WordSessionStore
{
    readonly object _lock = new();
    readonly Dictionary<string, WordSessionSnapshot> _sessions = new(StringComparer.Ordinal);
    string? _activeSessionId;

    public event Action? Changed;

    public string? ActiveSessionId
    {
        get { lock (_lock) return _activeSessionId; }
    }

    public IReadOnlyList<WordSessionSnapshot> Sessions
    {
        get
        {
            lock (_lock)
                return _sessions.Values.OrderBy(s => s.CreatedAt).ThenBy(s => s.SessionId, StringComparer.Ordinal)
                    .Select(s => s.Clone()).ToList();
        }
    }

    public WordSessionSnapshot? For(string? sessionId)
    {
        if (string.IsNullOrEmpty(sessionId)) return null;
        lock (_lock) return _sessions.TryGetValue(sessionId, out var session) ? session.Clone() : null;
    }

    public WordSessionSnapshot Upsert(string sessionId, string documentName, CitationStyle style, IReadOnlyList<WordItemCitations> items)
    {
        if (string.IsNullOrEmpty(sessionId)) throw new ArgumentException("A session id is required.", nameof(sessionId));
        WordSessionSnapshot snapshot;
        bool changed = true;
        lock (_lock)
        {
            long createdAt = _sessions.TryGetValue(sessionId, out var existing) ? existing.CreatedAt : Environment.TickCount64;
            snapshot = new WordSessionSnapshot
            {
                SessionId = sessionId,
                DocumentName = documentName ?? "",
                Style = style,
                Active = _activeSessionId == sessionId,
                UpdatedAt = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds(),
                CreatedAt = createdAt,
                Items = items.Select(i => new WordItemCitations { ItemId = i.ItemId, Order = i.Order, Citations = [.. i.Citations] }).ToList(),
            };
            if (existing == null || existing.DocumentName != snapshot.DocumentName
                || existing.Style != snapshot.Style || !SameItems(existing.Items, snapshot.Items))
            {
                _sessions[sessionId] = snapshot;
            }
            else
            {
                snapshot = existing;
                changed = false;
            }
        }
        if (changed) Changed?.Invoke();
        return snapshot;
    }

    public void SetActive(string? sessionId)
    {
        bool changed;
        lock (_lock)
        {
            changed = _activeSessionId != sessionId;
            if (!changed) return;
            _activeSessionId = sessionId;
            foreach (var session in _sessions.Values) session.Active = session.SessionId == sessionId;
        }
        Changed?.Invoke();
    }

    public bool Remove(string sessionId)
    {
        bool removed, activeCleared;
        lock (_lock)
        {
            removed = _sessions.Remove(sessionId);
            activeCleared = _activeSessionId == sessionId;
            if (activeCleared) _activeSessionId = null;
        }
        if (removed || activeCleared) Changed?.Invoke();
        return removed;
    }

    public void Clear()
    {
        bool had;
        lock (_lock)
        {
            had = _sessions.Count > 0 || _activeSessionId != null;
            _sessions.Clear();
            _activeSessionId = null;
        }
        if (had) Changed?.Invoke();
    }

    static bool SameItems(List<WordItemCitations> a, List<WordItemCitations> b)
    {
        if (a.Count != b.Count) return false;
        for (int i = 0; i < a.Count; i++)
        {
            if (a[i].ItemId != b[i].ItemId || a[i].Order != b[i].Order) return false;
            if (!a[i].Citations.SequenceEqual(b[i].Citations)) return false;
        }
        return true;
    }
}
