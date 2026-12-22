namespace Folio.Core.Translate;

public sealed class TranslationCompletion(bool isBatch)
{
    public sealed record Result(string ItemId, string FileId);
    public sealed record Summary(Result First, int Saved, int Total, bool IsBatch);

    readonly HashSet<string> _pending = [];
    readonly List<string> _order = [];
    readonly Dictionary<string, Result> _saved = [];

    public void Admit(string itemId)
    {
        if (_pending.Add(itemId)) _order.Add(itemId);
    }

    public Summary? Finish(string itemId, Result? result = null)
    {
        if (!_pending.Remove(itemId)) return null;
        if (result != null) _saved[itemId] = result;
        if (_pending.Count != 0 || _saved.Count == 0) return null;
        var first = _order.First(_saved.ContainsKey);
        return new Summary(_saved[first], _saved.Count, _order.Count, isBatch);
    }
}
