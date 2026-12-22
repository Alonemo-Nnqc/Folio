using System;

namespace Folio.WordAddin
{
    /// <summary>Field-code and document-property names shared with Folio's Core.Word.WordFields.</summary>
    internal static class FieldCodes
    {
        public const string CitationPrefix = "ADDIN FOLIO_CITATION";
        public const string BibliographyPrefix = "ADDIN FOLIO_BIBLIOGRAPHY";
        public const string BibliographyInstruction = "ADDIN FOLIO_BIBLIOGRAPHY {\"v\":1}";
        public const string SessionProperty = "FOLIO_SESSION_ID";
        public const string StyleProperty = "FOLIO_CITATION_STYLE";
        public const string BookmarkPrefix = "FOLIO_CITE_";

        public static bool IsCitation(string instruction) => Match(instruction, CitationPrefix);
        public static bool IsBibliography(string instruction) => Match(instruction, BibliographyPrefix);
        public static bool IsFolio(string instruction) => IsCitation(instruction) || IsBibliography(instruction);

        public static string BookmarkName(string requestId)
        {
            string clean = (requestId ?? "").Trim();
            if (clean.Length > 20) clean = clean.Substring(0, 20);
            return BookmarkPrefix + clean;
        }

        static bool Match(string instruction, string prefix)
        {
            if (string.IsNullOrEmpty(instruction)) return false;
            string text = instruction.Trim();
            if (!text.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) return false;
            return text.Length == prefix.Length || char.IsWhiteSpace(text[prefix.Length]);
        }
    }
}
