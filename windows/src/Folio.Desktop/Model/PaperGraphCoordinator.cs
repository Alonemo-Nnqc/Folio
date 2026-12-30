using Folio.Core;

namespace Folio.App;

/// <summary>What the 关联图 tab draws (REF-09): the library's papers and who cites whom. Citations among them are looked up when it
/// opens, and kept.</summary>
public sealed class PaperGraphCoordinator(AppModel model)
{
    /// <summary>OpenAlex learns of papers (and what they cite) after they appear.</summary>
    static readonly TimeSpan FreshFor = TimeSpan.FromDays(30);

    /// <summary>Asked for once while the graph is open. (Used on the UI thread only, as everything here.)</summary>
    readonly HashSet<string> _looked = [];
    Library? _lookingUp;

    /// <summary>What is going on; null when nothing is.</summary>
    public string? Status { get; private set; }
    /// <summary>Whether it is still at it (else the status is how it ended).</summary>
    public bool Busy => _lookingUp != null;
    /// <summary>The status changed; true when there are new citations too.</summary>
    public event Action<bool>? Changed;

    /// <summary>The graph was opened: papers a lookup failed for are asked for again.</summary>
    public void Opened() => _looked.Clear();

    public async Task<PaperGraph> Graph()
    {
        var (library, snapshot) = (model.Library, model.Snapshot);
        return await Task.Run(() => new PaperGraph(snapshot, library.CitationRecords()));
    }

    /// <summary>Citations of the papers that have not been looked up lately.</summary>
    public async Task LookUp()
    {
        var library = model.Library;
        if (_lookingUp == library) return;
        _lookingUp = library;
        bool failed = false;
        try
        {
            while (!failed && library == model.Library)
            {
                var records = await Task.Run(library.CitationRecords);
                var fresh = records.Where(r => DateTime.UtcNow - r.FetchedAt < FreshFor).Select(r => r.ItemId).ToHashSet();
                var papers = model.Snapshot.Items.Values.Where(i => !i.IsTrashed && i.Kind == ItemKind.Regular && !fresh.Contains(i.Id) && !_looked.Contains(i.Id)
                                                                   && !(string.IsNullOrEmpty(i.Doi) && string.IsNullOrEmpty(i.ArxivId))).ToList();
                if (papers.Count == 0) break;
                _looked.UnionWith(papers.Select(p => p.Id));
                Say(Loc.S("正在补全 %lld 篇论文的引用关系…", papers.Count));
                var engine = model.Importer.Engine;
                var found = await Task.Run(() => engine.CitationRecords(papers));
                if (library != model.Library) return;
                if (found == null) failed = true;
                else
                {
                    await Task.Run(() => library.SaveCitationRecords(found));
                    Changed?.Invoke(true);
                }
            }
        }
        finally
        {
            if (_lookingUp == library) _lookingUp = null;
            if (_lookingUp == null) Say(failed ? Loc.S("网络不可用，暂未补全引用关系") : null);
        }
    }

    void Say(string? status)
    {
        if (status == Status) return;
        Status = status;
        Changed?.Invoke(false);
    }
}
