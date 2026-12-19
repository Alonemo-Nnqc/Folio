using System.Threading.Channels;
using Folio.Core.Chat;
using Folio.Core.Translate.Services;

namespace Folio.Core.Tests;

/// <summary>A chat closes during an answer, and the agent's output has ended by the time Close() looks: the turn ends all
/// the same, not left waiting for ever. The same cases as macOS (DriverEndingTests.swift).</summary>
public sealed class DriverEndingTests
{
    sealed class EndingTransport : IChatTransport
    {
        readonly Channel<string> _lines = Channel.CreateUnbounded<string>();
        public readonly TaskCompletionSource Sent = new(TaskCreationOptions.RunContinuationsAsynchronously);
        public ChannelReader<string> Lines => _lines.Reader;
        public string Diagnostics => "";
        public void Send(string line) { if (line.Contains("Hello")) Sent.TrySetResult(); }
        /// <summary>The output ends, and the reader has time to see it before Close() goes on.</summary>
        public void CloseInput()
        {
            _lines.Writer.TryComplete();
            Thread.Sleep(300);
        }
        public void Terminate() => _lines.Writer.TryComplete();
    }

    [Theory]
    [InlineData(LocalAgent.Claude)]
    [InlineData(LocalAgent.Pi)]
    [InlineData(LocalAgent.Antigravity)]
    public async Task ClosingEndsTheTurnAfterTheOutputEnded(LocalAgent agent)
    {
        var transport = new EndingTransport();
        var setup = new ChatSetup(agent, "agent", Path.GetTempPath());
        ChatDriverBase driver = agent switch
        {
            LocalAgent.Claude => new ClaudeStreamDriver(setup, transport),
            LocalAgent.Pi => new PiRpcDriver(setup, transport),
            _ => new AgyStreamDriver(setup, _ => transport),
        };
        // The reader starts with the driver, whose start then waits for the agent's first answer.
        var starting = driver.Start();
        var turn = driver.Prompt([new PromptBlock.Text("Hello")]);
        await transport.Sent.Task.WaitAsync(TimeSpan.FromSeconds(10));
        await Task.Run(driver.Close);
        Task ended = await Task.WhenAny(turn, Task.Delay(10_000));
        Assert.Same(turn, ended);
        // pi's message is itself a command, which the closing may answer first.
        if (agent != LocalAgent.Pi) Assert.Equal(StopReason.Cancelled, await turn);
        await Task.WhenAny(starting, Task.Delay(10_000));
        Assert.True(starting.IsCompleted);
    }
}
