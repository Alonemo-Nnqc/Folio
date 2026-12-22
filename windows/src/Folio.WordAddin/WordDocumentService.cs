using System;
using System.Collections.Generic;
using System.Linq;
using System.Runtime.InteropServices;
using Word = Microsoft.Office.Interop.Word;

namespace Folio.WordAddin
{
    internal sealed class FieldSnapshot
    {
        public Word.Document Document;
        public string SessionId;
        public string DocumentName;
        public string Style;
        public List<WordFieldCluster> Citations = new List<WordFieldCluster>();
        public int BibliographyFieldIndex;
    }

    /// <summary>
    /// All Word object-model work. Every method runs on Word's main STA thread (see UiThreadDispatcher); the only
    /// exception is that CommandTask helpers never call Word from the thread pool.
    /// </summary>
    internal sealed class WordDocumentService
    {
        readonly Word.Application _app;

        public WordDocumentService(Word.Application app)
        {
            _app = app;
        }

        public Word.Document ActiveDocument()
        {
            try { return _app.ActiveDocument; } catch { return null; }
        }

        public Word.Selection ActiveSelection()
        {
            try { return _app.Selection; } catch { return null; }
        }

        public List<Word.Document> OpenDocuments()
        {
            var documents = new List<Word.Document>();
            try
            {
                foreach (Word.Document doc in _app.Documents) documents.Add(doc);
            }
            catch { }
            return documents;
        }

        public string DocumentName(Word.Document doc)
        {
            try { return doc.Name ?? ""; } catch { return ""; }
        }

        public string DocumentFullName(Word.Document doc)
        {
            try { return doc.FullName ?? ""; } catch { return ""; }
        }

        // MARK: Document properties (FOLIO_SESSION_ID, FOLIO_CITATION_STYLE)

        public string GetDocumentProperty(Word.Document doc, string name)
        {
            try
            {
                dynamic props = doc.CustomDocumentProperties;
                int count = props.Count;
                for (int i = 1; i <= count; i++)
                {
                    dynamic prop = props[i];
                    string key = prop.Name as string;
                    if (!string.Equals(key, name, StringComparison.OrdinalIgnoreCase)) continue;
                    object value = prop.Value;
                    return value == null ? null : value.ToString();
                }
            }
            catch (Exception e)
            {
                if (!(e is COMException)) Log.Write("GetDocumentProperty(" + name + "): " + e.Message);
            }
            return null;
        }

        public void SetDocumentProperty(Word.Document doc, string name, string value)
        {
            dynamic props = doc.CustomDocumentProperties;
            int count = props.Count;
            for (int i = 1; i <= count; i++)
            {
                dynamic prop = props[i];
                string key = prop.Name as string;
                if (string.Equals(key, name, StringComparison.OrdinalIgnoreCase))
                {
                    prop.Value = value;
                    return;
                }
            }
            props.Add(name, false, 4, value); // 4 = msoPropertyTypeString
        }

        public string EnsureSessionId(Word.Document doc)
        {
            string id = GetDocumentProperty(doc, FieldCodes.SessionProperty);
            if (!string.IsNullOrWhiteSpace(id)) return id.Trim();
            id = Guid.NewGuid().ToString("N");
            SetDocumentProperty(doc, FieldCodes.SessionProperty, id);
            return id;
        }

        public string GetStyle(Word.Document doc)
        {
            string style = GetDocumentProperty(doc, FieldCodes.StyleProperty);
            return string.IsNullOrWhiteSpace(style) ? null : style.Trim();
        }

        public void SetStyle(Word.Document doc, string raw)
        {
            if (!string.IsNullOrWhiteSpace(raw)) SetDocumentProperty(doc, FieldCodes.StyleProperty, raw.Trim());
        }

        // MARK: Fields

        public string FieldInstruction(Word.Field field)
        {
            try
            {
                var code = field.Code;
                string text = code != null ? code.Text : null;
                return text == null ? "" : text.Trim();
            }
            catch { return ""; }
        }

        public FieldSnapshot Snapshot(Word.Document doc)
        {
            var snapshot = new FieldSnapshot
            {
                Document = doc,
                SessionId = EnsureSessionId(doc),
                DocumentName = DocumentName(doc),
                Style = GetStyle(doc),
            };
            Word.Fields fields = null;
            try
            {
                fields = doc.Fields;
                int count = fields.Count;
                for (int i = 1; i <= count; i++)
                {
                    Word.Field field = null;
                    try
                    {
                        field = fields[i];
                        string code = FieldInstruction(field);
                        if (FieldCodes.IsCitation(code))
                            snapshot.Citations.Add(new WordFieldCluster { FieldIndex = i, Instruction = code });
                        else if (FieldCodes.IsBibliography(code) && snapshot.BibliographyFieldIndex == 0)
                            snapshot.BibliographyFieldIndex = i;
                    }
                    catch (Exception e) when (e is COMException || e is InvalidCastException) { }
                }
            }
            finally { Release(fields); }
            return snapshot;
        }

        public bool HasFolioFields(Word.Document doc)
        {
            Word.Fields fields = null;
            try
            {
                fields = doc.Fields;
                int count = fields.Count;
                for (int i = 1; i <= count; i++)
                {
                    try
                    {
                        if (FieldCodes.IsFolio(FieldInstruction(fields[i]))) return true;
                    }
                    catch (Exception e) when (e is COMException || e is InvalidCastException) { }
                }
            }
            catch { }
            finally { Release(fields); }
            return false;
        }

        public Word.Field FieldAt(Word.Document doc, int fieldIndex)
        {
            Word.Fields fields = null;
            try
            {
                fields = doc.Fields;
                if (fieldIndex < 1 || fieldIndex > fields.Count) return null;
                return fields[fieldIndex];
            }
            catch { return null; }
            finally { Release(fields); }
        }

        /// <summary>The citation field under (or around) a selection, or null when the caret is not inside one.</summary>
        public Word.Field FindCitationFieldAt(Word.Document doc, Word.Range range)
        {
            if (range == null) return null;
            int position = range.Start;
            Word.Fields fields = null;
            try
            {
                fields = doc.Fields;
                int count = fields.Count;
                for (int i = 1; i <= count; i++)
                {
                    try
                    {
                        var field = fields[i];
                        int start = field.Code.Start - 1;
                        int end = field.Result.End;
                        if (position < start || position > end) continue;
                        if (FieldCodes.IsCitation(FieldInstruction(field))) return field;
                    }
                    catch (Exception e) when (e is COMException || e is InvalidCastException) { }
                }
            }
            catch { }
            finally { Release(fields); }
            return null;
        }

        Word.Field FindCitationFieldInRange(Word.Document doc, Word.Range range)
        {
            Word.Fields fields = null;
            try
            {
                fields = doc.Fields;
                int count = fields.Count;
                for (int i = 1; i <= count; i++)
                {
                    try
                    {
                        var field = fields[i];
                        int start = field.Code.Start - 1;
                        int end = field.Result.End + 1;
                        if (start < range.Start - 1 || end > range.End + 1) continue;
                        if (FieldCodes.IsCitation(FieldInstruction(field))) return field;
                    }
                    catch (Exception e) when (e is COMException || e is InvalidCastException) { }
                }
            }
            catch { }
            finally { Release(fields); }
            return null;
        }

        // MARK: Bookmarks that remember where the picker's citation goes

        public string AddBookmark(Word.Document doc, Word.Range range, string requestId)
        {
            string name = FieldCodes.BookmarkName(requestId);
            if (doc.Bookmarks.Exists(name)) doc.Bookmarks[name].Delete();
            doc.Bookmarks.Add(name, range);
            return name;
        }

        public string AddBookmarkAroundField(Word.Document doc, Word.Field field, string requestId)
        {
            string name = FieldCodes.BookmarkName(requestId);
            if (doc.Bookmarks.Exists(name)) doc.Bookmarks[name].Delete();
            var range = doc.Range(field.Code.Start - 1, field.Result.End + 1);
            doc.Bookmarks.Add(name, range);
            return name;
        }

        public void DeleteBookmark(Word.Document doc, string name)
        {
            try
            {
                if (doc != null && doc.Bookmarks.Exists(name)) doc.Bookmarks[name].Delete();
            }
            catch { }
        }

        // MARK: Writing fields

        public Word.Field InsertCitationField(Word.Document doc, Word.Range range, string instruction) =>
            InsertAddinField(doc, range, instruction);

        public Word.Field InsertBibliographyField(Word.Document doc, Word.Range range) =>
            InsertAddinField(doc, range, FieldCodes.BibliographyInstruction);

        Word.Field InsertAddinField(Word.Document doc, Word.Range range, string instruction)
        {
            // Fields.Add cannot give an ADDIN field a result area: it creates { begin instruction end } without a
            // separator, so Field.Result.Text would land after the field. A PAGE field already has a result range;
            // rewriting its instruction and calling Update reclassifies it as our ADDIN field and keeps that range.
            Word.Field scaffold = doc.Fields.Add(range, Word.WdFieldType.wdFieldPage);
            int index = (int)scaffold.Index;
            scaffold.Code.Text = instruction;
            scaffold.Update();
            Word.Field field = doc.Fields[index];
            field.Result.Text = "";
            return field;
        }

        public void SetFieldInstruction(Word.Document doc, Word.Field field, string instruction)
        {
            string target = (instruction ?? "").Trim();
            if (string.Equals(FieldInstruction(field), target, StringComparison.Ordinal)) return;
            field.Code.Text = instruction;
            try { field.Update(); } catch { }
        }

        public bool ApplyCitationAtBookmark(Word.Document doc, string bookmarkName, string instruction, out string error)
        {
            error = null;
            try
            {
                if (!doc.Bookmarks.Exists(bookmarkName))
                {
                    error = "找不到引用位置，可能文档已关闭或位置已失效。";
                    return false;
                }
                var bookmarked = doc.Bookmarks[bookmarkName].Range;
                var range = doc.Range(bookmarked.Start, bookmarked.End);
                var existing = FindCitationFieldInRange(doc, range);
                if (string.IsNullOrEmpty(instruction))
                {
                    if (existing != null) existing.Delete();
                }
                else if (existing != null)
                {
                    SetFieldInstruction(doc, existing, instruction);
                }
                else
                {
                    InsertCitationField(doc, doc.Range(range.Start, range.Start), instruction);
                }
                DeleteBookmark(doc, bookmarkName);
                return true;
            }
            catch (Exception e)
            {
                Log.Write("ApplyCitationAtBookmark: " + e);
                error = e.Message;
                return false;
            }
        }

        public void WriteFieldResult(Word.Document doc, Word.Field field, string plainText, IList<WordTextRun> runs)
        {
            string text = plainText ?? "";
            field.Result.Text = text;
            if (text.Length == 0) return;
            int start = field.Result.Start;
            ClearFont(doc.Range(start, start + text.Length).Font);
            ApplyRuns(doc, start, text.Length, runs);
        }

        public void WriteBibliographyResult(Word.Document doc, Word.Field field, IList<WordFormattedText> entries)
        {
            if (entries == null || entries.Count == 0)
            {
                field.Result.Text = "";
                return;
            }
            string full = string.Join("\r", entries.Select(e => e.PlainText ?? ""));
            field.Result.Text = full;
            if (full.Length == 0) return;
            int start = field.Result.Start;
            ClearFont(doc.Range(start, start + full.Length).Font);
            int offset = 0;
            for (int i = 0; i < entries.Count; i++)
            {
                string entryText = entries[i].PlainText ?? "";
                if (entryText.Length > 0)
                {
                    ApplyRuns(doc, start + offset, entryText.Length, entries[i].Runs);
                    offset += entryText.Length;
                }
                if (i < entries.Count - 1) offset += 1; // paragraph separator
            }
        }

        static void ClearFont(Word.Font font)
        {
            font.Italic = 0;
            font.Bold = 0;
            font.Superscript = 0;
            font.Subscript = 0;
            font.SmallCaps = 0;
        }

        void ApplyRuns(Word.Document doc, int start, int limit, IList<WordTextRun> runs)
        {
            if (runs == null) return;
            int offset = 0;
            foreach (var run in runs)
            {
                int length = run.Text != null ? run.Text.Length : 0;
                if (length <= 0) continue;
                if (offset + length > limit) break;
                if (run.Italic || run.Bold || run.Superscript || run.Subscript || run.SmallCaps)
                {
                    var font = doc.Range(start + offset, start + offset + length).Font;
                    if (run.Italic) font.Italic = -1;
                    if (run.Bold) font.Bold = -1;
                    if (run.Superscript) font.Superscript = -1;
                    if (run.Subscript) font.Subscript = -1;
                    if (run.SmallCaps) font.SmallCaps = -1;
                }
                offset += length;
            }
        }

        static void Release(object comObject)
        {
            if (comObject != null && Marshal.IsComObject(comObject))
            {
                try { Marshal.ReleaseComObject(comObject); } catch { }
            }
        }
    }
}
