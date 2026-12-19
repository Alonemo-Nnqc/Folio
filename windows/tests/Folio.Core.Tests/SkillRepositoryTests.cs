using Folio.Core.Agent;
using Folio.Core.Chat;
using Folio.Core.Translate.Services;

namespace Folio.Core.Tests;

/// <summary>Skills from repositories and folders, kept in packs; a message that calls a skill; agents that do not read
/// their folder. The same cases as macOS (SkillRepositoryTests.swift, SharedInstructionsTests.swift).</summary>
public sealed class SkillRepositoryTests : IDisposable
{
    readonly string _root = Path.Combine(Path.GetTempPath(), "folio skills " + Guid.NewGuid().ToString("N"));
    string Skills => Path.Combine(_root, "Skills");

    public void Dispose() { try { Directory.Delete(_root, true); } catch (DirectoryNotFoundException) { } }

    string Skill(string path, string name, string text = "Do it.")
    {
        var folder = Directory.CreateDirectory(Path.Combine(_root, path)).FullName;
        File.WriteAllText(Path.Combine(folder, "SKILL.md"), $"---\nname: {name}\ndescription: About {name}\n---\n{text}");
        return folder;
    }

    SkillRepository.Checkout Checkout(string link)
    {
        var folder = Path.Combine(_root, "repo");
        return new SkillRepository.Checkout(new SkillRepository.Link(link), folder, SkillRepository.Find(folder));
    }

    [Theory]
    [InlineData("https://github.com/anthropics/skills", "github.com/anthropics/skills", "", "")]
    [InlineData("anthropics/skills", "github.com/anthropics/skills", "", "")]
    [InlineData("github.com/anthropics/skills.git", "github.com/anthropics/skills", "", "")]
    [InlineData("https://github.com/Anthropics/Skills/tree/main/skills/pdf?tab=readme", "github.com/anthropics/skills", "main", "skills/pdf")]
    [InlineData("https://github.com/a/b/blob/main/x/SKILL.md", "github.com/a/b", "main", "x")]
    [InlineData("https://raw.githubusercontent.com/a/b/refs/heads/main/x/SKILL.md", "github.com/a/b", "main", "x")]
    [InlineData("https://github.com/a/b/issues", "github.com/a/b", "", "")]
    [InlineData("git@github.com:a/b.git", "github.com/a/b", "", "")]
    [InlineData("https://gitlab.com/group/sub/repo/-/tree/dev/skills", "gitlab.com/group/sub/repo", "dev", "skills")]
    [InlineData("https://gitee.com/a/b/tree/master/x", "gitee.com/a/b", "master", "x")]
    [InlineData("https://codeberg.org/a/b/src/branch/main/x", "codeberg.org/a/b", "main", "x")]
    [InlineData("npx skills add a/b --skill quiz", "github.com/a/b", "", "")]
    [InlineData("https://skills.sh/a/b/quiz", "github.com/a/b", "", "")]
    public void AddressesAreUnderstood(string text, string repository, string branch, string path)
    {
        var link = new SkillRepository.Link(text);
        Assert.Equal(repository, link.Repository);
        Assert.Equal((branch, path), link.Places[0]);
        Assert.Equal(text.Contains("quiz"), link.Skill == "quiz");
        // What is kept of it leads to the same place.
        var kept = new SkillRepository.Link(link.Address);
        Assert.Equal((repository, path, link.Skill), (kept.Repository, kept.Places[0].Path, kept.Skill));
    }

    [Theory]
    [InlineData("")]
    [InlineData("hello")]
    [InlineData("two words")]
    [InlineData("https://github.com")]
    [InlineData("https://github.com/a")]
    [InlineData("ftp://github.com/a/b")]
    [InlineData("file:///etc/a/b")]
    [InlineData("https://u:p@github.com/a/b")]
    [InlineData("--upload-pack=x/y")]
    [InlineData("https://github.com/-x/../b")]
    [InlineData("https://github.com/a/b;rm")]
    [InlineData("ext::sh -c x")]
    public void OtherWordsAreRefused(string text) =>
        Assert.Equal(SkillRepository.FailureKind.NotALink, Assert.Throws<SkillRepository.Failure>(() => new SkillRepository.Link(text)).Kind);

    [Fact]
    public void CopiesForSeveralAgentsCountOnce()
    {
        Skill("repo/.claude/skills/pdf", "pdf");
        Skill("repo/skills/pdf", "pdf");
        Skill("repo/skills/pdf/examples/inner", "inner");
        Skill("repo/skills/quiz", "quiz");
        File.WriteAllText(Path.Combine(_root, "repo/skills/quiz/run.ps1"), "echo");
        Skill("repo/node_modules/x", "x");
        var found = SkillRepository.Find(Path.Combine(_root, "repo"));
        Assert.Equal(["pdf", "quiz"], found.Select(f => f.Id));
        Assert.Equal([false, true], found.Select(f => f.HasPrograms));
        Assert.DoesNotContain(".claude", found[0].Folder);
    }

    /// <summary>What a repository links to outside itself does not come in; inside it, the files themselves do.</summary>
    [Fact]
    public void LinksBringNothingInFromOutside()
    {
        if (OperatingSystem.IsWindows()) return; // Links need developer mode there.
        var folder = Skill("repo/skills/a", "a");
        File.WriteAllText(Path.Combine(_root, "secret.txt"), "secret");
        Directory.CreateDirectory(Path.Combine(_root, "repo/shared"));
        File.WriteAllText(Path.Combine(_root, "repo/shared/s.md"), "shared");
        File.CreateSymbolicLink(Path.Combine(folder, "out.txt"), "../../../secret.txt");
        Directory.CreateSymbolicLink(Path.Combine(folder, "home"), Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));
        Directory.CreateSymbolicLink(Path.Combine(folder, "shared"), "../../shared");
        Directory.CreateSymbolicLink(Path.Combine(folder, "loop"), "..");
        var repository = Checkout("a/b");
        ChatSkillLibrary.AddFound(repository.Skills, repository, Skills);
        var copied = Directory.EnumerateFileSystemEntries(Path.Combine(Skills, "a"), "*", SearchOption.AllDirectories)
            .Select(p => Path.GetRelativePath(Path.Combine(Skills, "a"), p).Replace('\\', '/')).Order(StringComparer.Ordinal);
        Assert.Equal(["SKILL.md", "shared", "shared/s.md"], copied);
    }

    [Fact]
    public void WhatWasAddedTogetherStaysTogether()
    {
        Skill("repo/skills/one", "one");
        Skill("repo/skills/two", "two");
        Skill("repo/skills/explain-paper", "explain-paper");
        Skill("Skills/older", "Older");
        var repository = Checkout("https://github.com/a/b/tree/main/skills");
        // Never in the place of Folio's own.
        Assert.Equal(["my-explain-paper", "one", "two"], repository.Skills.Select(s => s.Id));
        ChatSkillLibrary.AddFound(repository.Skills.Where(s => s.Id == "one").ToList(), repository, Skills);
        ChatSkillLibrary.AddFound(repository.Skills.Where(s => s.Id == "two").ToList(), repository, Skills);
        var packs = ChatSkillLibrary.Packs(Skills);
        Assert.Equal(["a/b", "Older"], packs.Select(p => p.Pack.Title));
        Assert.Equal(["one", "two"], packs[0].Skills.Select(s => s.Id));
        // A newer version of one of them.
        Skill("repo/skills/two", "two", "Do it better.");
        Assert.Equal(["two"], ChatSkillLibrary.Update(packs[0].Pack, repository, Skills));
        Assert.Empty(ChatSkillLibrary.Update(packs[0].Pack, repository, Skills));
        // The same skill from a folder is that folder's now.
        ChatSkillLibrary.AddFolder(Skill("mine/one", "one"), Skills);
        packs = ChatSkillLibrary.Packs(Skills);
        Assert.Equal([["two"], ["one"], ["older"]], packs.Select(p => p.Skills.Select(s => s.Id).ToArray()));
        ChatSkillLibrary.RemovePack(packs[0].Pack, Skills);
        ChatSkillLibrary.RemovePack(packs[2].Pack, Skills);
        Assert.Equal(["one"], ChatSkillLibrary.Packs(Skills).Select(p => p.Pack.Title));
        Assert.Equal(["one"], ChatSkillLibrary.List(Skills).Select(s => s.Id));
    }

    /// <summary>The folder the user chose may be a link, as skill managers make them.</summary>
    [Fact]
    public void ALinkedFolderIsCopied()
    {
        if (OperatingSystem.IsWindows()) return;
        var real = Skill("store/quiz-v2", "quiz");
        Directory.CreateDirectory(Path.Combine(_root, "mine"));
        Directory.CreateSymbolicLink(Path.Combine(_root, "mine/quiz"), real);
        ChatSkillLibrary.AddFolder(Path.Combine(_root, "mine"), Skills);
        Directory.Delete(real, true);
        Assert.Equal(["quiz"], ChatSkillLibrary.List(Skills).Select(s => s.Id));
    }

    [Fact]
    public void ADescriptionMayRunOverSeveralLines()
    {
        var folder = Directory.CreateDirectory(Path.Combine(_root, "quiz")).FullName;
        File.WriteAllText(Path.Combine(folder, "SKILL.md"), "---\r\nname: paper-quiz\r\ndescription: >\r\n  Asks the reader\r\n  three questions.\r\nlicense: MIT\r\n---\r\nAsk.");
        Assert.Equal(("paper-quiz", "Asks the reader three questions."), ChatSkillLibrary.Describe(folder));
    }

    [Fact]
    public void AMessageCallsASkillByItsName()
    {
        string Make(string name, string text)
        {
            var folder = Directory.CreateDirectory(Path.Combine(_root, name)).FullName;
            File.WriteAllText(Path.Combine(folder, "SKILL.md"), text);
            return folder;
        }
        List<string> folders = [Make("quiz", "Ask three questions."), Make("long", new string('x', 50_000))];
        string? Prompt(string text) => ReadingSkills.PromptCalling(text, folders);
        Assert.Contains("Ask three questions.", Prompt("/quiz"));
        Assert.EndsWith("\n\nthree", Prompt("/quiz\nthree"));
        Assert.Equal("Use the long skill: read .agents/skills/long/SKILL.md and follow it.", Prompt("/long"));
        Assert.Null(Prompt("/compact"));
        Assert.Null(Prompt("quiz"));
    }

    /// <summary>Over the network: FOLIO_LIVE_SKILLS=1.</summary>
    [Fact]
    public async Task RepositoriesOnTheWeb()
    {
        if (Environment.GetEnvironmentVariable("FOLIO_LIVE_SKILLS") == null) return;
        foreach (var (address, least) in new[] { ("anthropics/skills", 5), ("https://github.com/anthropics/skills/tree/main/skills/pdf", 1),
                                                 ("https://github.com/anthropics/skills/blob/main/skills/pdf/SKILL.md", 1), ("npx skills add https://github.com/anthropics/skills --skill pdf", 1) })
        {
            var checkout = await SkillRepository.Fetch(address);
            Assert.True(checkout.Skills.Count >= least && (least > 1 || checkout.Skills.Count == 1), address);
            checkout.Discard();
            Assert.False(Directory.Exists(checkout.Folder));
        }
        foreach (var (address, kind) in new[] { ("https://github.com/anthropics/no-such-repository-x", SkillRepository.FailureKind.NotFound),
                                                ("https://github.com/octocat/Hello-World", SkillRepository.FailureKind.NoSkill) })
            Assert.Equal(kind, (await Assert.ThrowsAsync<SkillRepository.Failure>(() => SkillRepository.Fetch(address))).Kind);
    }

    /// <summary>Stands in for any agent that speaks ACP and reads no files; writes down the prompts it gets.</summary>
    string StandIn(string log)
    {
        var script = Path.Combine(_root, "agent");
        Directory.CreateDirectory(_root);
        File.WriteAllText(script, """
            #!/bin/sh
            while IFS= read -r line; do
              id=$(printf '%s' "$line" | sed -n 's/.*"id" *: *\([0-9]*\).*/\1/p')
              case "$line" in
                *'initialize"'*) echo '{"jsonrpc":"2.0","id":'$id',"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true}}}';;
                *session*new*) echo '{"jsonrpc":"2.0","id":'$id',"result":{"sessionId":"s1"}}';;
                *session*load*) echo '{"jsonrpc":"2.0","id":'$id',"result":{}}';;
                *session*prompt*) printf '%s\n' "$line" >> "LOG"; echo '{"jsonrpc":"2.0","id":'$id',"result":{"stopReason":"end_turn"}}';;
                *) [ -n "$id" ] && echo '{"jsonrpc":"2.0","id":'$id',"result":{}}';;
              esac
            done

            """.Replace("LOG", log));
        File.SetUnixFileMode(script, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        return script;
    }

    public static TheoryData<LocalAgent> NotReading => [.. LocalAgents.All.Where(a => !ChatCatalog.Entry(a).ReadsInstructions && ChatCatalog.Entry(a).Driver == DriverKind.Acp)];

    /// <summary>Whatever the agent, it gets the user's rules, memory and skills: once, with the session's first message.</summary>
    [Theory]
    [MemberData(nameof(NotReading))]
    public async Task AgentsThatMayNotReadTheFolderAreToldOnce(LocalAgent agent)
    {
        if (OperatingSystem.IsWindows()) return; // A shell script stands in for the agent.
        string log = Path.Combine(_root, "log"), script = StandIn(log);
        var memory = new AgentMemory(Path.Combine(_root, "memory"));
        memory.Update(MemoryDocument.Rules, "Answer briefly");
        memory.Update(MemoryDocument.Memory, "Works on segmentation");
        var source = Directory.CreateDirectory(Path.Combine(_root, "quiz")).FullName;
        File.WriteAllText(Path.Combine(source, "SKILL.md"), "---\nname: paper-quiz\ndescription: >\n  Asks the reader\n  three questions.\n---\nAsk.");
        var own = ChatSkillLibrary.Import(source, Path.Combine(_root, "skills")).Select(s => s.Folder).ToList();
        var environment = new ChatEnvironment(Path.Combine(_root, "chats"))
        {
            CustomSkills = own, Memory = memory, CustomPaths = new Dictionary<LocalAgent, string> { [agent] = script },
        };
        using var library = new Library(Path.Combine(_root, "library"));
        var session = new ChatSession(library, environment, agent, null, null, []);
        await session.Send("One");
        await session.Send("/paper-quiz about section 3");
        await session.Close();
        var again = new ChatSession(library, environment, session.Conversation);
        await again.Send("Three");
        await again.Close();
        var prompts = File.ReadAllLines(log);
        Assert.Equal(3, prompts.Length);
        Assert.Equal([true, false, false], prompts.Select(p => p.Contains("Answer briefly") && p.Contains("Works on segmentation")));
        Assert.Contains("`paper-quiz`: Asks the reader three questions.", prompts[0]);
        // The skill itself goes along.
        Assert.Contains("\\nAsk.", prompts[1]);
        Assert.Contains("about section 3", prompts[1]);
        // Shown as it was typed.
        Assert.Equal("/paper-quiz about section 3", session.Messages[2].Blocks.OfType<ChatBlock.Text>().Single().Value);
    }
}
