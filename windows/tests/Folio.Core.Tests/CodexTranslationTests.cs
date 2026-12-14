using System.Diagnostics;
using Folio.Core.Translate;
using Folio.Core.Translate.Services;

namespace Folio.Core.Tests;

public class CodexTranslationTests
{
    public static bool IsUnix => !OperatingSystem.IsWindows();

    [Theory]
    [InlineData("HTTP 429: usage_limit_reached", 402, false)]
    [InlineData("unexpected status 429: {\"error\":{\"code\":\"insufficient_quota\",\"message\":\"check your plan\"}}", 402, false)]
    [InlineData("HTTP 429: Too many requests; try again in 3800ms", 429, true)]
    public void QuotaAndRateLimitAreDifferent(string line, int status, bool retry)
    {
        var error = AgentFailure.Classify("exit 1: OpenAI Codex\nprompt: {\"message\":\"translate this\"}\nERROR: " + line, LocalAgent.Codex);
        Assert.Equal(status, error.Status);
        Assert.Equal(retry, error.IsRetryable);
        Assert.DoesNotContain("translate this", error.Detail);
        if (status == 429) Assert.Equal(3.8, error.RetryAfter);
    }

    [Fact(SkipUnless = nameof(IsUnix), Skip = "This test uses a POSIX shell stub in place of Codex.")]
    public async Task UsesFinalFileAndReportsTerminalEvents()
    {
        var cancel = TestContext.Current.CancellationToken;
        using var good = new FakeCodex("echo 'using default settings' >&2");
        var result = await good.Provider.Complete("translate", "text", cancel);
        Assert.Contains("translated", result);
        using var failed = new FakeCodex("""
            printf '%s\n' '{"type":"notice","message":"not an error"}' '{"type":"turn.failed","error":{"message":"HTTP 429: usage_limit_reached"}}'
            exit 1
            """);
        var error = await Assert.ThrowsAsync<ProviderError>(() => failed.Provider.Complete("translate", "text", cancel));
        Assert.Equal(402, error.Status);
        Assert.False(error.IsRetryable);
        using var empty = new FakeCodex("echo '{\"type\":\"turn.completed\"}'; exit 0");
        error = await Assert.ThrowsAsync<ProviderError>(() => empty.Provider.Complete("translate", "text", cancel));
        Assert.Equal(ProviderError.Kinds.Process, error.Kind);
        Assert.Contains("without a final reply", error.Detail);
    }

    [Fact(SkipUnless = nameof(IsUnix), Skip = "This test uses a POSIX shell stub in place of Codex.")]
    public async Task LimitsProcessesAcrossPapersAndKeepsOtherJobsRunningOnCancel()
    {
        var cancel = TestContext.Current.CancellationToken;
        using var stopper = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        using var waiting = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        using var a = new FakeCodex();
        using var b = new FakeCodex();
        using var queued = new FakeCodex();
        var first = a.Provider.Complete("translate", "first", stopper.Token);
        var second = b.Provider.Complete("translate", "second", cancel);
        try
        {
            await a.WaitUntilStarted(cancel);
            await b.WaitUntilStarted(cancel);
            var third = queued.Provider.Complete("translate", "queued", waiting.Token);
            await Task.Delay(120, cancel);
            Assert.False(queued.Started);
            waiting.Cancel();
            await Assert.ThrowsAnyAsync<OperationCanceledException>(() => third);
            new TranslationJob(new TranslationRequest { Input = queued.Script, OutputDirectory = queued.Folder, ServiceId = "codex" }).Cancel();
            stopper.Cancel();
            await Assert.ThrowsAsync<ProviderError>(() => first);
            b.Release();
            Assert.Contains("translated", await second.WaitAsync(TimeSpan.FromSeconds(5), cancel));
            queued.Release();
            Assert.Contains("translated", await queued.Provider.Complete("translate", "next", cancel));
        }
        finally
        {
            stopper.Cancel();
            waiting.Cancel();
            b.Release();
            try { await Task.WhenAll(first, second).WaitAsync(TimeSpan.FromSeconds(5), cancel); } catch { }
        }
    }

    [Fact(SkipUnless = nameof(IsUnix), Skip = "This test uses a POSIX shell stub in place of Codex.")]
    public async Task RateLimitPausesOtherPapersAndTimeoutIsNotRetried()
    {
        var cancel = TestContext.Current.CancellationToken;
        using var limited = new FakeCodex("echo '{\"type\":\"turn.failed\",\"error\":{\"message\":\"HTTP 429: retry-after: 1\"}}'; exit 1");
        var error = await Assert.ThrowsAsync<ProviderError>(() => limited.Provider.Complete("translate", "limited", cancel));
        Assert.Equal(429, error.Status);
        Assert.Equal(2.0, error.RetryAfter);
        using var next = new FakeCodex("true");
        var start = Stopwatch.GetTimestamp();
        Assert.Contains("translated", await next.Provider.Complete("translate", "next", cancel));
        Assert.True(Stopwatch.GetElapsedTime(start) >= TimeSpan.FromSeconds(1.5));
        error = await Assert.ThrowsAsync<ProviderError>(() => LocalProcess.Run(["/bin/sleep", "20"], "", .15, cancel, codexOutput: Path.Combine(next.Folder, "unused")));
        Assert.Equal(ProviderError.Kinds.Network, error.Kind);
        Assert.False(error.IsRetryable);
    }

    [Theory]
    [InlineData(1, 1)]
    [InlineData(12, 2)]
    public void SettingsCannotRaiseCap(int choice, int effective)
    {
        var provider = ProviderFactory.Make(LocalAgent.Codex.ServiceId(), new Dictionary<string, string> { ["--codex-path"] = Environment.ProcessPath! },
            new Dictionary<string, string>(), choice);
        Assert.Equal(effective, provider.Limits.Concurrency);
    }

    sealed class FakeCodex : IDisposable
    {
        public string Folder { get; } = Directory.CreateTempSubdirectory("folio-fake-codex-").FullName;
        public string Script => Path.Combine(Folder, "codex");
        public bool Started => File.Exists(Path.Combine(Folder, "started"));
        public AgentProvider Provider => new(LocalAgent.Codex, Script, null, null);
        public FakeCodex(string? body = null)
        {
            // The loop stands in for an in-flight translation without contacting a real service.
            body ??= $"while [ ! -e '{Folder}/release' ]; do sleep .02; done";
            File.WriteAllText(Script, $$"""
                #!/bin/sh
                while [ "$#" -gt 0 ]; do
                    if [ "$1" = -o ]; then shift; result="$1"; fi
                    shift
                done
                cat >/dev/null
                touch '{{Folder}}/started'
                {{body}}
                printf '%s\n' '{"1":"translated"}' > "$result"
                """);
            if (!OperatingSystem.IsWindows()) File.SetUnixFileMode(Script, UnixFileMode.UserRead | UnixFileMode.UserWrite | UnixFileMode.UserExecute);
        }
        public void Release() => File.WriteAllText(Path.Combine(Folder, "release"), "");
        public async Task WaitUntilStarted(CancellationToken cancel)
        {
            for (int i = 0; !Started && i < 200; i++) await Task.Delay(25, cancel);
            Assert.True(Started, "fake Codex process never started");
        }
        public void Dispose() => Directory.Delete(Folder, true);
    }
}
