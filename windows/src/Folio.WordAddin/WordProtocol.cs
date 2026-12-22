using System.Collections.Generic;
using System.Runtime.Serialization;

namespace Folio.WordAddin
{
    // Wire contract with Folio's Core.Word.WordProtocol (camelCase JSON). DataContractJsonSerializer only touches
    // members marked [DataMember] and ignores fields added on the Folio side.

    [DataContract]
    public sealed class WordTextRun
    {
        [DataMember(Name = "text")] public string Text { get; set; }
        [DataMember(Name = "italic")] public bool Italic { get; set; }
        [DataMember(Name = "bold")] public bool Bold { get; set; }
        [DataMember(Name = "superscript")] public bool Superscript { get; set; }
        [DataMember(Name = "subscript")] public bool Subscript { get; set; }
        [DataMember(Name = "smallCaps")] public bool SmallCaps { get; set; }
    }

    [DataContract]
    public sealed class WordFormattedText
    {
        [DataMember(Name = "plainText")] public string PlainText { get; set; }
        [DataMember(Name = "runs")] public List<WordTextRun> Runs { get; set; }
    }

    [DataContract]
    public sealed class WordFieldCluster
    {
        [DataMember(Name = "fieldIndex")] public int FieldIndex { get; set; }
        [DataMember(Name = "instruction")] public string Instruction { get; set; }
    }

    [DataContract]
    public sealed class WordSyncRequest
    {
        [DataMember(Name = "sessionId")] public string SessionId { get; set; }
        [DataMember(Name = "documentName")] public string DocumentName { get; set; }
        [DataMember(Name = "style")] public string Style { get; set; }
        [DataMember(Name = "clusters")] public List<WordFieldCluster> Clusters { get; set; }
        [DataMember(Name = "includeBibliography")] public bool IncludeBibliography { get; set; }
    }

    [DataContract]
    public sealed class WordFieldClusterResult
    {
        [DataMember(Name = "fieldIndex")] public int FieldIndex { get; set; }
        [DataMember(Name = "clusterId")] public string ClusterId { get; set; }
        [DataMember(Name = "plainText")] public string PlainText { get; set; }
        [DataMember(Name = "runs")] public List<WordTextRun> Runs { get; set; }
    }

    [DataContract]
    public sealed class WordSyncResponse
    {
        [DataMember(Name = "ok")] public bool Ok { get; set; }
        [DataMember(Name = "error")] public string Error { get; set; }
        [DataMember(Name = "style")] public string Style { get; set; }
        [DataMember(Name = "clusters")] public List<WordFieldClusterResult> Clusters { get; set; }
        [DataMember(Name = "bibliography")] public List<WordFormattedText> Bibliography { get; set; }
    }

    [DataContract]
    public sealed class WordCiteRequest
    {
        [DataMember(Name = "requestId")] public string RequestId { get; set; }
        [DataMember(Name = "sessionId")] public string SessionId { get; set; }
        [DataMember(Name = "documentName")] public string DocumentName { get; set; }
        [DataMember(Name = "style")] public string Style { get; set; }
        [DataMember(Name = "instruction")] public string Instruction { get; set; }
    }

    [DataContract]
    public sealed class WordActiveRequest
    {
        [DataMember(Name = "sessionId")] public string SessionId { get; set; }
    }

    [DataContract]
    public sealed class WordSessionCloseRequest
    {
        [DataMember(Name = "sessionId")] public string SessionId { get; set; }
    }

    [DataContract]
    public sealed class WordQuickCiteRequest
    {
        [DataMember(Name = "sessionId")] public string SessionId { get; set; }
        [DataMember(Name = "existingInstruction")] public string ExistingInstruction { get; set; }
        [DataMember(Name = "itemIds")] public List<string> ItemIds { get; set; }
    }

    [DataContract]
    public sealed class WordQuickCiteResponse
    {
        [DataMember(Name = "ok")] public bool Ok { get; set; }
        [DataMember(Name = "error")] public string Error { get; set; }
        [DataMember(Name = "instruction")] public string Instruction { get; set; }
    }

    [DataContract]
    public sealed class WordCommand
    {
        [DataMember(Name = "id")] public string Id { get; set; }
        [DataMember(Name = "type")] public string Type { get; set; }
        [DataMember(Name = "requestId")] public string RequestId { get; set; }
        [DataMember(Name = "instruction")] public string Instruction { get; set; }
        [DataMember(Name = "style")] public string Style { get; set; }
        [DataMember(Name = "itemIds")] public List<string> ItemIds { get; set; }
    }

    [DataContract]
    public sealed class WordCommandEnvelope
    {
        [DataMember(Name = "command")] public WordCommand Command { get; set; }
    }

    [DataContract]
    public sealed class WordCommandResult
    {
        [DataMember(Name = "id")] public string Id { get; set; }
        [DataMember(Name = "ok")] public bool Ok { get; set; }
        [DataMember(Name = "error")] public string Error { get; set; }
    }

    [DataContract]
    public sealed class PingStyle
    {
        [DataMember(Name = "raw")] public string Raw { get; set; }
        [DataMember(Name = "name")] public string Name { get; set; }
    }

    [DataContract]
    public sealed class PingResponse
    {
        [DataMember(Name = "ok")] public bool Ok { get; set; }
        [DataMember(Name = "defaultStyle")] public string DefaultStyle { get; set; }
        [DataMember(Name = "styles")] public List<PingStyle> Styles { get; set; }
    }

    [DataContract]
    public sealed class CiteResponse
    {
        [DataMember(Name = "ok")] public bool Ok { get; set; }
        [DataMember(Name = "requestId")] public string RequestId { get; set; }
        [DataMember(Name = "error")] public string Error { get; set; }
    }

    [DataContract]
    public sealed class OkResponse
    {
        [DataMember(Name = "ok")] public bool Ok { get; set; }
    }

    internal static class CommandTypes
    {
        public const string ApplyCitation = "applyCitation";
        public const string CancelCite = "cancelCite";
        public const string Refresh = "refresh";
        public const string SetStyle = "setStyle";
        public const string QuickCite = "quickCite";
    }
}
