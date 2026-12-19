using System.Text.Json.Nodes;
using Folio.Core.Agent;
using static Folio.Core.Agent.MemoryDocument;

namespace Folio.Core.Tests;

/// <summary>The rules and the memory all agents share (AgentMemoryTests.swift).</summary>
public sealed class AgentMemoryTests : IDisposable
{
    readonly AgentMemory _memory = new(Path.Combine(Path.GetTempPath(), $"folio memory {Guid.NewGuid()}"));
    public void Dispose() { if (Directory.Exists(_memory.Folder)) Directory.Delete(_memory.Folder, true); }

    [Fact]
    public void EntriesAreAddedChangedAndRemoved()
    {
        Assert.Equal("", _memory.Text(Memory));
        _memory.Update(Memory, "研究视网膜血管分割");
        _memory.Update(Memory, "喜欢先看图\n再看公式");
        _memory.Update(Memory, "研究视网膜血管分割");
        Assert.Equal("- 研究视网膜血管分割\n- 喜欢先看图\n  再看公式\n", _memory.Text(Memory));
        _memory.Update(Memory, "医学图像分割", "视网膜血管分割");
        _memory.Update(Memory, "", "喜欢先看图\r\n  再看公式");
        Assert.Equal("- 研究医学图像分割\n", _memory.Text(Memory));
        _memory.Update(Memory, "", "- 研究医学图像分割");
        Assert.Equal("", _memory.Text(Memory) + _memory.Text(Rules));
    }

    [Fact]
    public void WordsThatAreNotThereOrNotAloneAreRefused()
    {
        _memory.Update(Memory, "one paper");
        _memory.Update(Memory, "two papers");
        Assert.Throws<ToolError>(() => _memory.Update(Memory, "x", "three"));
        Assert.Throws<ToolError>(() => _memory.Update(Memory, "x", "paper"));
        Assert.Throws<ToolError>(() => _memory.Update(Memory, "  "));
        Assert.Equal("- one paper\n- two papers\n", _memory.Text(Memory));
    }

    [Fact]
    public void AFullMemoryTakesNoMoreButCanBeShortened()
    {
        _memory.Save(string.Concat(Enumerable.Repeat("- 记忆\n", 1_500)), "", Memory);
        Assert.Throws<ToolError>(() => _memory.Update(Memory, "more"));
        var text = _memory.Instructions(true);
        Assert.Contains("get_memory` gives all of it", text);
        Assert.True(System.Text.Encoding.UTF8.GetByteCount(text) < 16_000);
        _memory.Save("- 记忆\n", _memory.Text(Memory), Memory);
        _memory.Update(Memory, "more");
    }

    [Fact]
    public void WhatAnAgentAddsWhileTheUserWritesIsKept()
    {
        _memory.Save("- a\n", "", Memory);
        _memory.Update(Memory, "from an agent");
        Assert.Equal("- a, edited\n- from an agent\n", _memory.Save("- a, edited", "- a\n", Memory));
        Assert.Equal("- b", _memory.Save("- b", _memory.Text(Memory), Memory));
    }

    [Fact]
    public void ChangesMadeAtOnceAllArrive()
    {
        Parallel.For(0, 40, i => _memory.Update(Memory, $"entry {i}."));
        Assert.Equal(40, _memory.Text(Memory).Split('\n', StringSplitOptions.RemoveEmptyEntries).Length);
    }

    [Fact]
    public async Task TheToolsReadAndChangeIt()
    {
        using var library = Library.Temporary();
        // Not a change to the library: possible while those are off.
        var configuration = new AgentConfiguration(library.Root, AllowWrites: false) { Memory = _memory };
        var box = new LibraryToolbox(library, configuration);
        Assert.Contains(box.Tools, t => t.Name == "update_memory");
        await box.Call("update_memory", new JsonObject { ["text"] = "用中文回答", ["document"] = "rules" });
        var read = await box.Call("get_memory", null);
        Assert.Equal("- 用中文回答\n", read["rules"]!.GetValue<string>());
        var closed = new LibraryToolbox(library, configuration with { AllowsMemoryUpdates = false });
        await Assert.ThrowsAsync<ToolError>(() => closed.Call("update_memory", new JsonObject { ["text"] = "x" }));
        Assert.DoesNotContain("update_memory", _memory.Instructions(false));
    }
}
