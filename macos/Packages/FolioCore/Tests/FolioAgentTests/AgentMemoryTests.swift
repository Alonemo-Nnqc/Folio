import Foundation
import FolioCore
import Testing
@testable import FolioAgent

/// The rules and the memory all agents share.
@Suite struct AgentMemoryTests {
    private let memory = AgentMemory(folder: FileManager.default.temporaryDirectory.appending(path: "folio memory \(UUID().uuidString)", directoryHint: .isDirectory))
    private func clean() { try? FileManager.default.removeItem(at: memory.folder) }

    @Test func entriesAreAddedChangedAndRemoved() throws {
        defer { clean() }
        #expect(memory.text(.memory).isEmpty)
        try memory.update(.memory, with: "研究视网膜血管分割")
        try memory.update(.memory, with: "喜欢先看图\n再看公式")
        try memory.update(.memory, with: "研究视网膜血管分割")
        #expect(memory.text(.memory) == "- 研究视网膜血管分割\n- 喜欢先看图\n  再看公式\n", "the same entry is not added twice")
        try memory.update(.memory, replacing: "视网膜血管分割", with: "医学图像分割")
        try memory.update(.memory, replacing: "喜欢先看图\n  再看公式", with: "")
        #expect(memory.text(.memory) == "- 研究医学图像分割\n")
        try memory.update(.memory, replacing: "- 研究医学图像分割", with: "")
        #expect(memory.text(.memory).isEmpty && memory.text(.rules).isEmpty)
    }

    @Test func wordsThatAreNotThereOrNotAloneAreRefused() throws {
        defer { clean() }
        try memory.update(.memory, with: "one paper")
        try memory.update(.memory, with: "two papers")
        #expect(throws: ToolError.self) { try memory.update(.memory, replacing: "three", with: "x") }
        #expect(throws: ToolError.self) { try memory.update(.memory, replacing: "paper", with: "x") }
        #expect(throws: ToolError.self) { try memory.update(.memory, with: "  ") }
        #expect(memory.text(.memory) == "- one paper\n- two papers\n")
    }

    @Test func aFullMemoryTakesNoMoreButCanBeShortened() throws {
        defer { clean() }
        try memory.save(String(repeating: "- 记忆\n", count: 1_500), shown: "", to: .memory)
        #expect(throws: ToolError.self) { try memory.update(.memory, with: "more") }
        let text = memory.instructions(canUpdate: true)
        #expect(text.contains("get_memory` gives all of it") && text.utf8.count < 16_000)
        try memory.save("- 记忆\n", shown: memory.text(.memory), to: .memory)
        try memory.update(.memory, with: "more")
    }

    @Test func whatAnAgentAddsWhileTheUserWritesIsKept() throws {
        defer { clean() }
        try memory.save("- a\n", shown: "", to: .memory)
        try memory.update(.memory, with: "from an agent")
        #expect(try memory.save("- a, edited", shown: "- a\n", to: .memory) == "- a, edited\n- from an agent\n")
        #expect(try memory.save("- b", shown: memory.text(.memory), to: .memory) == "- b")
    }

    @Test func changesMadeAtOnceAllArrive() async throws {
        defer { clean() }
        let memory = memory
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<40 { group.addTask { _ = try? memory.update(.memory, with: "entry \(i).") } }
        }
        #expect(memory.text(.memory).split(separator: "\n").count == 40)
    }

    @Test func theToolsReadAndChangeIt() async throws {
        defer { clean() }
        let library = try Library.temporary()
        // Not a change to the library: possible while those are off.
        var configuration = AgentConfiguration(libraryRoot: library.root, allowWrites: false, memory: memory)
        let box = LibraryToolbox(library: library, configuration: configuration)
        #expect(await box.tools.contains { $0.name == "update_memory" })
        _ = try await box.call("update_memory", arguments: ["text": "用中文回答", "document": "rules"])
        let read = try await box.call("get_memory", arguments: [:])
        #expect(read["rules"]?.stringValue == "- 用中文回答\n" && read["memory"]?.stringValue == "")
        configuration.allowsMemoryUpdates = false
        let closed = LibraryToolbox(library: library, configuration: configuration)
        await #expect(throws: ToolError.self) { try await closed.call("update_memory", arguments: ["text": "x"]) }
        #expect(!memory.instructions(canUpdate: false).contains("update_memory"))
    }
}

@Test func theSettingsCountAndShowTheEntries() {
    #expect(AgentMemory.entries(of: "").isEmpty && AgentMemory.entries(of: "# 阅读\n\n").isEmpty && AgentMemory.entries(of: "- \n-\n").isEmpty)
    #expect(AgentMemory.entries(of: "# 阅读\n\n- 先看图\n  再看公式\n\n* 英文术语\nplain line\n```\n- not one\n```\n1. one\n#tag") == ["先看图", "英文术语", "plain line", "1. one", "#tag"])
}
