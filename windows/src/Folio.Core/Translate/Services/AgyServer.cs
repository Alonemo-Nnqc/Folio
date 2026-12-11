using System.Collections.Concurrent;
using System.Diagnostics;
using System.Text;
using System.Text.Json.Nodes;
using System.Text.RegularExpressions;
using System.Threading.Channels;
using Folio.Core.Agent;
using Folio.Core.Chat;

namespace Folio.Core.Translate.Services;

// Port of macos/.../FolioTranslate/Services/AgyServer.swift.

/// <summary>The one `agy` process Folio runs (`agy acp`, Agent Client Protocol over stdio), shared by every translation
/// batch, every chat and the model list, each in a session of its own.
///
/// Every agy process signs in by itself: it reads the stored login, and an expired one is renewed and written back. Folio
/// used to start one process per batch, eight at a time, next to the chat's and `agy models`; several then renewed the same
/// login in the same second and wrote it back over each other, some ended by Folio while at it, and agy was signed out.
/// So: one process, one sign-in, and it is never killed. It ends by itself when its input closes, which is also what
/// happens when Folio quits (so it is not in AgentJob, which kills).</summary>
public sealed partial class AgyServer(AgyServer.Launcher launcher, double idleSeconds = 90)
{
    /// <summary>The pipe to the process; tests put a script in its place. Send must not block.</summary>
    public sealed record Link(Action<string> Send, Action CloseInput);
    /// <summary>Starts the process: <c>line</c> gets each line it writes, <c>end</c> its end with the tail of its stderr.</summary>
    public delegate Link Launcher(Action<string> line, Action<string> end);

    enum State { Stopped, Starting, Ready, Stopping }
    sealed record Pending(Client? Client, JsonNode Id, string Method, string? Session);

    /// <summary>Guards everything below; nothing under it waits.</summary>
    readonly object _lock = new();
    State _state = State.Stopped;
    Link? _link;
    /// <summary>Counts processes: what an ended one still says is not the next one's.</summary>
    int _run;
    JsonObject _initialized = [];
    int _nextId = 1;
    readonly Dictionary<int, Pending> _pending = [];
    readonly HashSet<Client> _clients = [];
    readonly Dictionary<string, Client> _sessions = [];
    /// <summary>What clients sent before the process was ready.</summary>
    List<(Client Client, JsonObject Message)> _waiting = [];
    /// <summary>Said about a session whose session/new has not been answered yet.</summary>
    readonly Dictionary<string, List<JsonObject>> _early = [];
    CancellationTokenSource? _idle;
    /// <summary>The sign-in was refused: a later client gets a new process, which reads the login again.</summary>
    bool _signInFailed;

    // One per executable

    static readonly ConcurrentDictionary<string, AgyServer> Servers = new(StringComparer.OrdinalIgnoreCase);
    static readonly ConcurrentDictionary<string, bool> Supported = new(StringComparer.OrdinalIgnoreCase);

    public static AgyServer Shared(string executable) =>
        Servers.GetOrAdd(Path.GetFullPath(executable), _ => new AgyServer(ProcessLauncher(executable)));

    /// <summary>This version of agy has `agy acp` (older ones answer one prompt per process). Asked of its help, which does
    /// not sign in, once per copy of the file.</summary>
    public static async Task<bool> IsSupported(string executable)
    {
        DateTime changed;
        try { changed = File.GetLastWriteTimeUtc(executable); } catch (Exception e) when (e is IOException or UnauthorizedAccessException) { changed = default; }
        var key = $"{Path.GetFullPath(executable)}|{changed.Ticks}";
        if (Supported.TryGetValue(key, out var known)) return known;
        // It prints its help to stderr.
        var found = await Task.Run(() => CommandProbe.Run(executable, ["acp", "--help"], 15)?.Output.Contains("Agent Client Protocol") == true);
        return Supported[key] = found;
    }

    /// <summary>`--dangerously-skip-permissions=false`: it asks before it writes or runs anything (its default here is not to).</summary>
    static Launcher ProcessLauncher(string executable) => (line, end) =>
    {
        var folder = Path.Combine(Path.GetTempPath(), "folio-agy");
        Directory.CreateDirectory(folder);
        var (file, arguments, shimEnvironment) = LocalProcess.Resolve([executable, "acp", "--dangerously-skip-permissions=false"]);
        var info = new ProcessStartInfo(file)
        {
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false,
            CreateNoWindow = true, WorkingDirectory = folder,
            StandardOutputEncoding = new UTF8Encoding(false), StandardErrorEncoding = new UTF8Encoding(false), StandardInputEncoding = new UTF8Encoding(false),
        };
        CommandLine.Apply(info, arguments);
        info.Environment.Clear();
        foreach (var (k, v) in ShellEnvironment.Environment_()) info.Environment[k] = v;
        foreach (var (k, v) in shimEnvironment) info.Environment[k] = v;
        var process = Process.Start(info) ?? throw new InvalidOperationException("no process");
        var errors = new StringBuilder();
        var output = Task.Run(async () =>
        {
            try { while (await process.StandardOutput.ReadLineAsync() is { } text) if (text.Length > 0) line(text); } catch (Exception e) when (e is IOException or ObjectDisposedException) { }
        });
        _ = Task.Run(async () =>
        {
            var buffer = new char[4096];
            try
            {
                int read;
                while ((read = await process.StandardError.ReadAsync(buffer)) > 0)
                    lock (errors)
                    {
                        errors.Append(buffer, 0, read);
                        if (errors.Length > 16_384) errors.Remove(0, errors.Length - 16_384);
                    }
            }
            catch (Exception e) when (e is IOException or ObjectDisposedException) { }
        });
        _ = Task.Run(async () =>
        {
            await process.WaitForExitAsync();
            // A helper it left running may hold the pipe open: its last words are not awaited for long.
            await Task.WhenAny(output, Task.Delay(1000));
            lock (errors) end(errors.ToString());
        });
        // Writes wait while the pipe is full: one after another, beside everything else.
        var input = Channel.CreateUnbounded<string>(new UnboundedChannelOptions { SingleReader = true });
        _ = Task.Run(async () =>
        {
            try
            {
                await foreach (var text in input.Reader.ReadAllAsync())
                {
                    await process.StandardInput.WriteAsync(text + "\n");
                    await process.StandardInput.FlushAsync();
                }
            }
            catch (Exception e) when (e is IOException or ObjectDisposedException) { }
            try { process.StandardInput.Close(); } catch (Exception e) when (e is IOException or ObjectDisposedException) { }
        });
        return new Link(text => input.Writer.TryWrite(text), () => input.Writer.TryComplete());
    };

    // Clients

    /// <summary>One user of the process: its own JSON-RPC ids and its own sessions, as if it had the process to itself.</summary>
    public sealed class Client
    {
        readonly AgyServer _server;
        internal readonly Channel<string> Output = Channel.CreateUnbounded<string>();
        internal bool Closed;
        volatile string _diagnostics = "";

        internal Client(AgyServer server) => _server = server;

        /// <summary>What the process says to this client, one JSON message each; completed with the process or by Close.</summary>
        public ChannelReader<string> Lines => Output.Reader;
        /// <summary>The end of the process's stderr, once it has ended.</summary>
        public string Diagnostics { get => _diagnostics; internal set => _diagnostics = value; }

        public void Send(string line)
        {
            if (Parse(line) is { } message) lock (_server._lock) _server.Receive(message, this);
        }

        /// <summary>Ends this client's sessions; the process goes on for the others.</summary>
        public void Close() { lock (_server._lock) _server.Leave(this); }
    }

    static JsonObject? Parse(string line)
    {
        try { return JsonNode.Parse(line) as JsonObject; } catch (System.Text.Json.JsonException) { return null; }
    }

    public Client Connect()
    {
        var client = new Client(this);
        lock (_lock)
        {
            _idle?.Cancel();
            _idle = null;
            _clients.Add(client);
            // Nobody else is using it, and it could not sign in: the user may have signed in since.
            if (_signInFailed && _clients.Count == 1 && _state == State.Ready) Stop();
            if (_state == State.Stopped) Start();
        }
        return client;
    }

    // The process (everything below runs under the lock)

    void Start()
    {
        _state = State.Starting;
        _signInFailed = false;
        int run = ++_run;
        try
        {
            _link = launcher(line => { if (Parse(line) is { } message) lock (_lock) Handle(message, run); },
                             errors => { lock (_lock) Ended(errors, run); });
        }
        catch (Exception e)
        {
            Ended(e.Message, run);
            return;
        }
        // Folio's own: the clients' are answered from its result. agy reads files itself.
        Write(new JsonObject
        {
            ["jsonrpc"] = "2.0", ["id"] = 0, ["method"] = "initialize",
            ["params"] = new JsonObject
            {
                ["protocolVersion"] = 1,
                ["clientCapabilities"] = new JsonObject { ["fs"] = new JsonObject { ["readTextFile"] = false, ["writeTextFile"] = false }, ["terminal"] = false },
                ["clientInfo"] = new JsonObject { ["name"] = "folio", ["title"] = "Folio", ["version"] = "1" },
            },
        });
    }

    void Stop()
    {
        if (_state is not (State.Ready or State.Starting)) return;
        _state = State.Stopping;
        _link?.CloseInput();
    }

    void Ended(string errors, int run)
    {
        if (run != _run || _state == State.Stopped) return;
        bool expected = _state == State.Stopping, lost = _sessions.Count > 0;
        _state = State.Stopped;
        _link = null;
        _pending.Clear();
        _early.Clear();
        _sessions.Clear();
        // Asked to end, and a client came meanwhile: the next process starts only now that this one has gone.
        if (expected && _clients.Count > 0 && !lost) { Start(); return; }
        _waiting = [];
        foreach (var client in _clients)
        {
            client.Diagnostics = errors;
            client.Closed = true;
            client.Output.Writer.TryComplete();
        }
        _clients.Clear();
    }

    void Write(JsonObject message) => _link?.Send(Json.WireLine(message));

    static void Deliver(JsonObject message, Client client)
    {
        if (!client.Closed) client.Output.Writer.TryWrite(Json.WireLine(message));
    }

    // From a client

    void Receive(JsonObject message, Client client)
    {
        if (client.Closed) return;
        if (_state != State.Ready) _waiting.Add((client, message));
        else Forward(message, client);
    }

    void Forward(JsonObject message, Client client)
    {
        // An answer to agy's question, or a notification.
        if (message["method"].Str() is not { } method || message["id"] is not { } id) { Write(message); return; }
        id = id.DeepClone();
        if (method == "initialize")
        {
            var answer = (JsonObject)_initialized.DeepClone();
            answer["id"] = id;
            Deliver(answer, client);
            return;
        }
        var session = message["params"].At("sessionId").Str();
        if (session != null && method is "session/load" or "session/resume") _sessions[session!] = client;
        int own = _nextId++;
        _pending[own] = new Pending(client, id, method, session);
        message["id"] = own;
        Write(message);
    }

    void Leave(Client client)
    {
        if (client.Closed) return;
        client.Closed = true;
        client.Output.Writer.TryComplete();
        _clients.Remove(client);
        _waiting.RemoveAll(w => w.Client == client);
        foreach (var session in _sessions.Where(s => s.Value == client).Select(s => s.Key).ToList())
        {
            _sessions.Remove(session);
            if (_pending.Values.Any(p => p.Session == session && p.Method == "session/prompt"))
                Write(new JsonObject { ["jsonrpc"] = "2.0", ["method"] = "session/cancel", ["params"] = new JsonObject { ["sessionId"] = session } });
            End(session);
        }
        if (_clients.Count > 0) return;
        var idle = _idle = new CancellationTokenSource();
        // After a failed sign-in there is nothing to keep it for.
        _ = Task.Delay(TimeSpan.FromSeconds(_signInFailed ? 0 : idleSeconds), idle.Token).ContinueWith(t =>
        {
            if (t.IsCanceled) return;
            lock (_lock) if (!idle.IsCancellationRequested && _clients.Count == 0) Stop();
        }, TaskScheduler.Default);
    }

    void End(string session)
    {
        int own = _nextId++;
        _pending[own] = new Pending(null, own, "session/close", session);
        Write(new JsonObject { ["jsonrpc"] = "2.0", ["id"] = own, ["method"] = "session/close", ["params"] = new JsonObject { ["sessionId"] = session } });
    }

    // From the process

    void Handle(JsonObject message, int run)
    {
        if (run != _run) return;
        if (message["method"].Str() is { } method)
        {
            var session = message["params"].At("sessionId").Str();
            if (session != null && _sessions.TryGetValue(session, out var owner)) { Deliver(message, owner); return; }
            if (message["id"] != null) { Refuse(message, method); return; } // A question nobody is there to answer.
            if (session == null || _pending.Values.All(p => p.Method != "session/new")) return;
            if (!_early.TryGetValue(session, out var said)) _early[session] = said = [];
            if (said.Count < 64) said.Add(message);
            return;
        }
        if (message["id"].Int() is not { } id) return;
        if (id == 0 && _state == State.Starting)
        {
            _initialized = message;
            _state = State.Ready;
            var held = _waiting;
            _waiting = [];
            foreach (var (client, waiting) in held) if (!client.Closed) Forward(waiting, client);
            return;
        }
        if (!_pending.Remove(id, out var asked)) return;
        if (message["error"] is JsonObject error && IsSignIn(error)) _signInFailed = true;
        var created = asked.Method == "session/new" ? message["result"].At("sessionId").Str() : null;
        if (asked.Client is not { Closed: false } to)
        {
            if (created != null) End(created);
        }
        else
        {
            if (created != null) _sessions[created] = to;
            message["id"] = asked.Id.DeepClone();
            Deliver(message, to);
            if (created != null && _early.Remove(created, out var said)) foreach (var early in said) Deliver(early, to);
        }
        // What was said about sessions nobody is waiting for any more is dropped.
        if (_pending.Values.All(p => p.Method != "session/new")) _early.Clear();
    }

    void Refuse(JsonObject message, string method)
    {
        var answer = new JsonObject { ["jsonrpc"] = "2.0", ["id"] = message["id"]!.DeepClone() };
        if (method == "session/request_permission") answer["result"] = new JsonObject { ["outcome"] = new JsonObject { ["outcome"] = "cancelled" } };
        else answer["error"] = new JsonObject { ["code"] = -32601, ["message"] = "Method not found" };
        Write(answer);
    }

    [GeneratedRegex(@"authenticat|sign(ed)? ?in|log(ged)? ?in|oauth|unauthori[sz]ed|\b401\b", RegexOptions.IgnoreCase)]
    private static partial Regex SignIn();

    static bool IsSignIn(JsonObject error) => error["code"].Int() == -32000 || SignIn().IsMatch(error["message"].Str() ?? "");
}

/// <summary>A session for one question: what a translation batch needs. Nothing it might ask permission for is allowed.</summary>
public sealed class AgyQuestion(AgyServer server)
{
    /// <summary>At most this many questions at once, over every paper being translated: one account answers them all.</summary>
    public const int AtOnce = 4;
    static readonly SemaphoreSlim Room = new(AtOnce);

    public async Task<string> Ask(string prompt, string? model, string? effort, string folder, double timeout, CancellationToken cancel)
    {
        try { await Room.WaitAsync(cancel); }
        catch (OperationCanceledException) { throw new ProviderError(ProviderError.Kinds.Cancelled, "cancelled"); }
        var client = server.Connect();
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        limit.CancelAfter(TimeSpan.FromSeconds(timeout));
        try { return await Converse(client, prompt, model, effort, folder, limit.Token); }
        catch (OperationCanceledException)
        {
            if (cancel.IsCancellationRequested) throw new ProviderError(ProviderError.Kinds.Cancelled, "cancelled");
            throw new ProviderError(ProviderError.Kinds.Network, $"timed out after {(int)timeout} s");
        }
        finally
        {
            client.Close();
            Room.Release();
        }
    }

    /// <summary>The models the account offers, by the ids `agy models` prints.</summary>
    public async Task<List<string>> Models(string folder, CancellationToken cancel)
    {
        var client = server.Connect();
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(cancel);
        limit.CancelAfter(TimeSpan.FromSeconds(30));
        try
        {
            var session = await new Talk(client, limit.Token).Request("session/new", NewSession(folder));
            var list = session.At("models").At("availableModels").Items().Select(m => m.At("modelId").Str()).OfType<string>().ToList();
            return list.Count > 0 ? list : Option("model", session).Values;
        }
        finally { client.Close(); }
    }

    static JsonObject NewSession(string folder) => new() { ["cwd"] = folder, ["mcpServers"] = new JsonArray() };

    static async Task<string> Converse(AgyServer.Client client, string prompt, string? model, string? effort, string folder, CancellationToken cancel)
    {
        var talk = new Talk(client, cancel);
        var session = await talk.Request("session/new", NewSession(folder));
        if (session.At("sessionId").Str() is not { } id) throw new ProviderError(ProviderError.Kinds.Process, "agy opened no session");
        if (model != null) await talk.Request("session/set_model", new JsonObject { ["sessionId"] = id, ["modelId"] = model });
        else if (!string.IsNullOrEmpty(effort))
        {
            var (option, levels) = Option("thought_level", session);
            // A level this version does not have ("max"): the highest it has.
            if (option != null && (levels.Contains(effort) ? effort : levels.LastOrDefault()) is { } level)
                await talk.Request("session/set_config_option", new JsonObject { ["sessionId"] = id, ["configId"] = option, ["value"] = level });
        }
        talk.Text.Clear();
        var answer = await talk.Request("session/prompt", new JsonObject
        {
            ["sessionId"] = id, ["prompt"] = new JsonArray(new JsonObject { ["type"] = "text", ["text"] = prompt }),
        });
        var text = talk.Text.ToString();
        if (answer.At("stopReason").Str() == "refusal") throw new ProviderError(ProviderError.Kinds.Refused, "declined: " + text[..Math.Min(300, text.Length)]);
        return text;
    }

    static (string? Id, List<string> Values) Option(string category, JsonNode? session)
    {
        var option = session.At("configOptions").Items().FirstOrDefault(o => o.At("category").Str() == category);
        return (option.At("id").Str(), option.At("options").Items().Select(o => o.At("value").Str()).OfType<string>().ToList());
    }

    /// <summary>Requests one after another; the answer's text gathers in Text meanwhile.</summary>
    sealed class Talk(AgyServer.Client client, CancellationToken cancel)
    {
        int _next = 1;
        public readonly StringBuilder Text = new();

        public async Task<JsonNode?> Request(string method, JsonObject parameters)
        {
            int id = _next++;
            client.Send(Json.WireLine(new JsonObject { ["jsonrpc"] = "2.0", ["id"] = id, ["method"] = method, ["params"] = parameters }));
            await foreach (var line in client.Lines.ReadAllAsync(cancel))
            {
                JsonNode? message;
                try { message = JsonNode.Parse(line); } catch (System.Text.Json.JsonException) { continue; }
                if (message.At("method").Str() is { } asked)
                {
                    if (message.At("id") is { } question) client.Send(Json.WireLine(Refusal(asked, message.At("params"), question)));
                    else if (message.At("params").At("update") is { } update && update.At("sessionUpdate").Str() == "agent_message_chunk")
                        Text.Append(update.At("content").At("text").Str());
                    continue;
                }
                if (message.At("id").Int() != id) continue;
                if (message.At("error") is { } error)
                {
                    var said = string.Join(": ", new[] { error.At("message").Str(), error.At("data").At("details").Str() }.OfType<string>());
                    throw new ProviderError(ProviderError.Kinds.Process, (error.At("code").Int() == -32000 ? "authentication required: " : "") + said);
                }
                return message.At("result");
            }
            var end = client.Diagnostics;
            throw new ProviderError(ProviderError.Kinds.Process, "agy ended: " + (end.Length > 1500 ? end[^1500..] : end));
        }

        /// <summary>A translation needs no tools: the option that says no, else the question is cancelled.</summary>
        static JsonObject Refusal(string method, JsonNode? parameters, JsonNode id)
        {
            if (method != "session/request_permission")
                return new JsonObject { ["jsonrpc"] = "2.0", ["id"] = id.DeepClone(), ["error"] = new JsonObject { ["code"] = -32601, ["message"] = "Method not found" } };
            var no = parameters.At("options").Items().FirstOrDefault(o => o.At("kind").Str()?.StartsWith("reject") == true).At("optionId").Str();
            var outcome = no == null ? new JsonObject { ["outcome"] = "cancelled" } : new JsonObject { ["outcome"] = "selected", ["optionId"] = no };
            return new JsonObject { ["jsonrpc"] = "2.0", ["id"] = id.DeepClone(), ["result"] = new JsonObject { ["outcome"] = outcome } };
        }
    }
}
