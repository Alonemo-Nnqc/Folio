using Microsoft.Data.Sqlite;
using static Folio.Core.AppDatabase;
using static Folio.Core.Records;

namespace Folio.Core;

/// <summary>How one paper of the library stands to another (REF-01).</summary>
public enum RelationKind
{
    /// <summary>The paper cites the other one.</summary>
    Reference,
    /// <summary>About the same things; says nothing of who cites whom, so it holds both ways.</summary>
    Related,
}

public static class RelationKinds
{
    /// <summary>As the database and the page have it.</summary>
    public static string Raw(this RelationKind kind) => kind == RelationKind.Reference ? "reference" : "related";

    /// <summary>Null for a kind a later version adds: it is passed over, not an error.</summary>
    public static RelationKind? Parse(string? raw) => raw switch { "reference" => RelationKind.Reference, "related" => RelationKind.Related, _ => null };
}

/// <summary>What OpenAlex knows a paper as (empty when it does not have it), and what that work cites: who cites whom in the
/// library follows from these.</summary>
public sealed record CitationRecord(string ItemId, string WorkId, IReadOnlyList<string> Cited, DateTime FetchedAt);

public sealed partial class Library
{
    // MARK: References and related papers (REF-01…08), as Library+Relations.swift has them

    /// <summary>Notes that <paramref name="itemId"/> cites (or is related to) each of <paramref name="others"/>. Returns those not noted yet.</summary>
    public List<string> Link(string itemId, IEnumerable<string> others, RelationKind kind) => Database.Write((c, tx) =>
    {
        if (FetchItem(c, tx, itemId) == null) throw LibraryException.NotFound();
        var added = new List<string>();
        foreach (var other in others)
        {
            if (other == itemId || FetchItem(c, tx, other) == null || IsLinked(itemId, other, kind, c, tx)) continue;
            Exec(c, tx, "INSERT INTO itemRelation (itemId, relatedId, kind, dateAdded) VALUES (?, ?, ?, ?)", itemId, other, kind.Raw(), DateTime.UtcNow);
            added.Add(other);
        }
        return added;
    });

    /// <summary>Takes the link away; both papers stay in the library.</summary>
    public void Unlink(string itemId, IEnumerable<string> others, RelationKind kind) => Database.Write((c, tx) =>
    {
        foreach (var other in others)
        {
            Exec(c, tx, "DELETE FROM itemRelation WHERE itemId = ? AND relatedId = ? AND kind = ?", itemId, other, kind.Raw());
            if (kind == RelationKind.Related) Exec(c, tx, "DELETE FROM itemRelation WHERE itemId = ? AND relatedId = ? AND kind = ?", other, itemId, kind.Raw());
        }
    });

    internal static bool IsLinked(string itemId, string other, RelationKind kind, SqliteConnection c, SqliteTransaction? tx)
    {
        bool Exists(string a, string b) => Scalar(c, tx, "SELECT 1 FROM itemRelation WHERE itemId = ? AND relatedId = ? AND kind = ?", a, b, kind.Raw()) != null;
        return Exists(itemId, other) || (kind == RelationKind.Related && Exists(other, itemId));
    }

    /// <summary>The links of an item that turned out to be another one already in the library go over to that one.</summary>
    static void MoveRelations(string itemId, string targetId, SqliteConnection c, SqliteTransaction tx)
    {
        Exec(c, tx, "INSERT OR IGNORE INTO itemRelation (itemId, relatedId, kind, dateAdded) SELECT ?, relatedId, kind, dateAdded FROM itemRelation WHERE itemId = ? AND relatedId <> ?", targetId, itemId, targetId);
        Exec(c, tx, "INSERT OR IGNORE INTO itemRelation (itemId, relatedId, kind, dateAdded) SELECT itemId, ?, kind, dateAdded FROM itemRelation WHERE relatedId = ? AND itemId <> ?", targetId, itemId, targetId);
        Exec(c, tx, "DELETE FROM itemRelation WHERE itemId = ? OR relatedId = ?", itemId, itemId);
    }

    /// <summary>The group for papers added many at a time (REF-08): <paramref name="name"/> inside <paramref name="parentId"/>, made when
    /// there is none. The parent itself where groups nest no deeper; null without a parent.</summary>
    public string? GroupForReferences(string name, string? parentId)
    {
        if (parentId == null) return null;
        var (parent, siblings, depth) = Database.Read(c => (FetchGroup(c, null, parentId), Siblings(parentId, c, null), Depth(parentId, c, null)));
        if (parent == null) return null;
        // Saving a reference's own references from the group they are in: they stay together.
        bool Same(LibraryGroup g) => string.Equals(g.Name, name, StringComparison.CurrentCultureIgnoreCase);
        if (Same(parent)) return parentId;
        if (siblings.FirstOrDefault(Same) is { } same) return same.Id;
        return depth < LibraryGroup.MaximumDepth ? CreateGroup(name, parentId).Id : parentId;
    }

    /// <summary>The paper the library already has for a work, by its identifiers or its title, year and first author.</summary>
    public string? ExistingItem(Metadata metadata) => Database.Read(c => FindSameWork(metadata, null, c, null!));

    // MARK: Who cites whom (REF-09)

    public List<CitationRecord> CitationRecords() => Database.Read(c => Query(c, null, "SELECT itemId, workId, cited, fetchedAt FROM citationRecord",
        r => new CitationRecord(r.GetString(0), r.GetString(1), r.GetString(2).Split(' ', StringSplitOptions.RemoveEmptyEntries), Date(r, "fetchedAt") ?? DateTime.UnixEpoch)));

    public void SaveCitationRecords(IEnumerable<CitationRecord> records) => Database.Write((c, tx) =>
    {
        foreach (var record in records)
            if (FetchItem(c, tx, record.ItemId) != null)
                Exec(c, tx, "INSERT OR REPLACE INTO citationRecord (itemId, workId, cited, fetchedAt) VALUES (?, ?, ?, ?)", record.ItemId, record.WorkId, string.Join(' ', record.Cited), record.FetchedAt);
    });
}
