using System.Text.Json.Nodes;
using Folio.Core.Agent;
using Folio.Core.Chat;
using Folio.Core.Translate.Services;

namespace Folio.Core.Tests;

/// <summary>One agy process for everything (AgyServer): as on the Mac, agy is a script here that answers like `agy acp`
/// and counts how many of it run at once.</summary>
public class AgyServerTests
{
    sealed class FakeAgy
    {
        public int Launches, Alive, MostAlive, Prompting, MostPrompting, Sessions;
        public readonly List<string> Methods = [], Cancelled = [], ClosedSessions = [];
        public readonly List<JsonObject> Answers = [];
        /// <summary>How long it takes to leave after its input closes, and to answer, in milliseconds.</summary>
        public int ExitDelay, PromptDelay = 30;
        public bool AsksPermission, SignedOut;
        Action<string>? _end;

        public T Locked<T>(Func<T> read) { lock (this) return read(); }
        public void Crash(string errors) { lock (this) Alive--; _end!(errors); }

        public AgyServer Server(double idle = 0.05) => new((line, end) =>
        {
            lock (this) { Launches++; Alive++; MostAlive = Math.Max(MostAlive, Alive); }
            _end = end;
            return new AgyServer.Link(text => Task.Run(() => Receive((JsonObject)JsonNode.Parse(text)!, line)), () => Task.Run(async () =>
            {
                await Task.Delay(ExitDelay);
                lock (this) Alive--;
                end("");
            }));
        }, idle);

        async Task Receive(JsonObject message, Action<string> line)
        {
            void Say(string json) => line(json);
            if (message["method"].Str() is not { } method) { lock (this) Answers.Add(message); return; }
            lock (this) Methods.Add(method);
            var id = message["id"]?.ToJsonString();
            var session = message["params"].At("sessionId").Str();
            switch (method)
            {
                case "initialize": Say($$$$$$"""{"id":{{{{{{id}}}}}},"result":{"protocolVersion":1}}"""); break;
                case "session/new" when Locked(() => SignedOut): Say($$$$$$"""{"id":{{{{{{id}}}}}},"error":{"code":-32000,"message":"Authentication required"}}"""); break;
                case "session/new":
                {
                    var made = "s" + Locked(() => ++Sessions);
                    // Said before the answer, as agy does with its commands.
                    Say($$$$$$"""{"method":"session/update","params":{"sessionId":"{{{{{{made}}}}}}","update":{"sessionUpdate":"available_commands_update","availableCommands":[{"name":"hello"}]}}}""");
                    Say($$$$$$"""{"id":{{{{{{id}}}}}},"result":{"sessionId":"{{{{{{made}}}}}}","models":{"availableModels":[{"modelId":"m-low"},{"modelId":"m-high"}]},"configOptions":[{"id":"thought_level","category":"thought_level","options":[{"value":"low"},{"value":"xhigh"}]}]}}""");
                    break;
                }
                case "session/prompt":
                {
                    var text = message["params"].At("prompt").Items()[0].At("text").Str()!;
                    lock (this) { Prompting++; MostPrompting = Math.Max(MostPrompting, Prompting); }
                    if (AsksPermission) Say($$$$$$"""{"id":900,"method":"session/request_permission","params":{"sessionId":"{{{{{{session}}}}}}","options":[{"optionId":"yes","kind":"allow_once"},{"optionId":"no","kind":"reject_once"}]}}""");
                    await Task.Delay(PromptDelay);
                    foreach (var part in text) Say($$$$$$"""{"method":"session/update","params":{"sessionId":"{{{{{{session}}}}}}","update":{"sessionUpdate":"agent_message_chunk","content":{"type":"text","text":"{{{{{{part}}}}}}"}}}}""");
                    lock (this) Prompting--;
                    Say($$$$$$"""{"id":{{{{{{id}}}}}},"result":{"stopReason":"end_turn"}}""");
                    break;
                }
                case "session/cancel": lock (this) Cancelled.Add(session!); break;
                case "session/close": lock (this) ClosedSessions.Add(session!); Say($$$$$$"""{"id":{{{{{{id}}}}}},"result":{}}"""); break;
                default: Say($$$$$$"""{"id":{{{{{{id}}}}}},"result":{}}"""); break;
            }
        }

        public async Task Until(Func<bool> condition)
        {
            for (int i = 0; i < 500; i++)
            {
                if (Locked(condition)) return;
                await Task.Delay(10);
            }
            Assert.Fail("what was waited for did not happen");
        }
    }

    static CancellationToken Cancel => TestContext.Current.CancellationToken;
    static Task<string> Ask(AgyServer server, string text, string? model = null, string? effort = null) =>
        new AgyQuestion(server).Ask(text, model, effort, "/tmp", 10, Cancel);

    [Fact]
    public async Task ManyQuestionsAtOnceShareOneProcess()
    {
        var agy = new FakeAgy();
        var server = agy.Server(5);
        // Each gets its own answer, in order, though all come through one pipe.
        var replies = await Task.WhenAll(Enumerable.Range(0, 20).Select(k => Ask(server, $"question {k}", effort: "low")));
        Assert.Equal(Enumerable.Range(0, 20).Select(k => $"question {k}"), replies);
        Assert.Equal(1, agy.Launches);
        Assert.Equal(1, agy.Locked(() => agy.Methods.Count(m => m == "initialize")));
        Assert.InRange(agy.MostPrompting, 1, AgyQuestion.AtOnce);
        await agy.Until(() => agy.ClosedSessions.Count == 20);
    }

    [Fact]
    public async Task TheNextProcessWaitsForTheLastOneToLeave()
    {
        var agy = new FakeAgy { ExitDelay = 300 };
        var server = agy.Server(0);
        await Ask(server, "a");
        await Task.Delay(100, Cancel); // asked to leave, still there
        Assert.Equal("b", await Ask(server, "b"));
        Assert.Equal(2, agy.Launches);
        Assert.Equal(1, agy.MostAlive);
        await agy.Until(() => agy.Alive == 0);
    }

    [Fact]
    public async Task ACancelledQuestionEndsItsSessionNotTheProcess()
    {
        var agy = new FakeAgy { PromptDelay = 3000 };
        using var stop = new CancellationTokenSource();
        var asked = new AgyQuestion(agy.Server(5)).Ask("slow", null, null, "/tmp", 10, stop.Token);
        await agy.Until(() => agy.Prompting == 1);
        stop.Cancel();
        Assert.Equal(ProviderError.Kinds.Cancelled, (await Assert.ThrowsAsync<ProviderError>(() => asked)).Kind);
        await agy.Until(() => agy.Cancelled.SequenceEqual(["s1"]) && agy.ClosedSessions.SequenceEqual(["s1"]));
        Assert.Equal(1, agy.Alive);
    }

    [Fact]
    public async Task ATranslationMayNotTouchAnything()
    {
        var agy = new FakeAgy { AsksPermission = true };
        await Ask(agy.Server(5), "t");
        Assert.Equal("no", agy.Locked(() => agy.Answers[0])["result"].At("outcome").At("optionId").Str());
    }

    [Fact]
    public async Task TheModelOrTheLevelIsSet()
    {
        var agy = new FakeAgy();
        var server = agy.Server(5);
        await Ask(server, "t", "m-high", "low");
        Assert.True(agy.Locked(() => agy.Methods.Contains("session/set_model") && !agy.Methods.Contains("session/set_config_option")));
        await Ask(server, "t", null, "max");
        Assert.True(agy.Locked(() => agy.Methods.Contains("session/set_config_option")));
        Assert.Equal(["m-low", "m-high"], await new AgyQuestion(server).Models("/tmp", Cancel));
    }

    [Fact]
    public async Task ARefusedSignInIsReadAgainNextTime()
    {
        var agy = new FakeAgy { SignedOut = true };
        var server = agy.Server(60);
        Assert.Contains("authentication required", (await Assert.ThrowsAsync<ProviderError>(() => Ask(server, "t"))).Detail);
        agy.SignedOut = false;
        await agy.Until(() => agy.Alive == 0);
        Assert.Equal("t", await Ask(server, "t"));
        Assert.Equal(2, agy.Launches);
        Assert.Equal(1, agy.MostAlive);
    }

    [Fact]
    public async Task AnEndedProcessFailsWhatWaitsAndTheNextStartsAnew()
    {
        var agy = new FakeAgy { PromptDelay = 3000 };
        var server = agy.Server(5);
        var asked = Ask(server, "t");
        await agy.Until(() => agy.Prompting == 1);
        agy.Crash("out of memory");
        Assert.Contains("out of memory", (await Assert.ThrowsAsync<ProviderError>(() => asked)).Detail);
        agy.PromptDelay = 1;
        Assert.Equal("again", await Ask(server, "again"));
    }

    /// <summary>A chat and a translation side by side: the chat's end leaves the process to the translation.</summary>
    [Fact]
    public async Task AChatSharesTheProcessWithATranslation()
    {
        var agy = new FakeAgy { PromptDelay = 200 };
        var server = agy.Server(5);
        var driver = new AcpDriver(new ChatSetup(LocalAgent.Antigravity, "agy", "/tmp"), new AgyTransport(server));
        var said = new System.Text.StringBuilder();
        driver.Events += e => { if (e is ChatEvent.MessageChunk chunk) said.Append(chunk.Text); };
        await driver.Start();
        var translation = Ask(server, "translated");
        Assert.Equal(StopReason.EndTurn, await driver.Prompt([new PromptBlock.Text("hi")]));
        Assert.Equal("hi", said.ToString());
        await driver.Close();
        Assert.Equal("translated", await translation);
        Assert.Equal(1, agy.Launches);
        Assert.Equal(1, agy.Alive);
    }

    [Fact]
    public void AModelNamedWithItsLevelIsFoundInListsThatKeepThemApart()
    {
        var option = new ConfigOption("model", "Model", OptionCategory.Model, null, [new OptionChoice("gemini-4-neon", "Neon"), new OptionChoice("gemini-4-low", "Low")]);
        Assert.Equal(("gemini-4-neon", "high"), AcpDriver.ModelAndLevel("gemini-4-neon-high", option));
        Assert.Null(AcpDriver.ModelAndLevel("gemini-4-low", option));
        Assert.Null(AcpDriver.ModelAndLevel("other-high", option));
    }
}
