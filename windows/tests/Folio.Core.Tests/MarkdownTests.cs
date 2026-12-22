using System.Runtime.CompilerServices;
using System.Text;
using System.Text.Json;
using Folio.Core;
using Xunit;

namespace Folio.Core.Tests;

/// <summary>Notes read and merged by the same cases as the editor's (markdown.test.mjs) and the Mac app's.</summary>
public class MarkdownTests
{
    static JsonElement Cases(string name, [CallerFilePath] string here = "") =>
        JsonDocument.Parse(File.ReadAllText(Path.Combine(Path.GetDirectoryName(here)!, "../../../shared/markdown", name + ".json"))).RootElement;

    [Fact]
    public void LinesReadAsInTheEditor()
    {
        // What other lines of a document define is the editor's to know.
        foreach (var one in Cases("inline-cases").EnumerateArray().Where(c => !new[] { "links", "notes", "breaks" }.Any(key => c.TryGetProperty(key, out _))))
            Assert.Equal(one.GetProperty("plain").GetString(), MarkdownInline.Plain(one.GetProperty("line").GetString()!));
    }

    [Fact]
    public void BothChangesAreKept()
    {
        foreach (var one in Cases("merge-cases").EnumerateArray())
        {
            string Text(string key) => one.GetProperty(key).GetString()!;
            Assert.Equal(Text("merged"), TextMerge.Merged(Text("base"), Text("mine"), Text("theirs")));
        }
    }

    [Fact]
    public void WhatAnAgentWroteMeanwhileStays()
    {
        using var library = Library.Temporary();
        var (item, file) = library.CreateMarkdownDocument("未命名文档", null, "第一行\n");
        library.WriteText("第一行\n\n智能体写的\n", file);
        library.WriteText("第一行，改过\n", file, "第一行\n");
        Assert.Equal("第一行，改过\n\n智能体写的\n", library.Text(file));
        library.SetNote("甲\n乙\n", item);
        library.SetNote("甲甲\n", item, "甲\n");
        Assert.Equal("甲甲\n乙\n", library.Note(item));
    }

    [Fact]
    public void FilesOfOtherEncodingsAreRead()
    {
        const string text = "# 笔记\n中文内容";
        Encoding.RegisterProvider(CodePagesEncodingProvider.Instance);
        Assert.Equal(text, TextFile.Decode(Encoding.UTF8.GetBytes(text)));
        Assert.Equal(text, TextFile.Decode([0xEF, 0xBB, 0xBF, .. Encoding.UTF8.GetBytes(text)]));
        Assert.Equal(text, TextFile.Decode(Encoding.GetEncoding("GB18030").GetBytes(text)));
        Assert.Equal(text, TextFile.Decode([0xFF, 0xFE, .. Encoding.Unicode.GetBytes(text)]));
        Assert.Equal("", TextFile.Decode([]));
    }
}
