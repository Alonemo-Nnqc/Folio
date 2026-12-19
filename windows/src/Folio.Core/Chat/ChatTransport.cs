using System.Collections.Concurrent;
using System.Diagnostics;
using System.Text;
using System.Text.Json.Nodes;
using System.Threading.Channels;
using Folio.Core.Agent;
using Folio.Core.Translate.Services;

namespace Folio.Core.Chat;

// Port of macos/.../FolioChat/ChatTransport.swift and JSONRPCPeer.swift.

/// <summary>The pipe to one agent process; tests replace it with a script.</summary>
public interface IChatTransport
{
    /// <summary>Lines the agent writes (LF / CRLF only), completed when it exits.</summary>
    ChannelReader<string> Lines { get; }
    void Send(string line);
    void CloseInput();
    void Terminate();
    string Diagnostics { get; }
}

public sealed record ChatLaunch(string Executable, IReadOnlyList<string> Arguments, string WorkingDirectory,
                                IReadOnlyDictionary<string, string>? Environment = null);

/// <summary>A running agent process. npm shims run through what they start (LocalProcess.Resolve), and the process tree
/// ends with it.</summary>
public sealed class ChatProcess : IChatTransport
{
    static readonly ConcurrentDictionary<int, ChatProcess> Running = new();
    readonly Process _process;
    readonly object _writing = new();
    readonly Channel<string> _lines = Channel.CreateUnbounded<string>(new UnboundedChannelOptions { SingleReader = true });
    readonly StringBuilder _stderr = new();
    readonly object _lock = new();
    bool _ended;

    public ChannelReader<string> Lines => _lines.Reader;

    public ChatProcess(ChatLaunch launch)
    {
        var (file, arguments, shimEnvironment) = LocalProcess.Resolve([launch.Executable, .. launch.Arguments]);
        var info = new ProcessStartInfo(file)
        {
            RedirectStandardInput = true, RedirectStandardOutput = true, RedirectStandardError = true, UseShellExecute = false,
            CreateNoWindow = true, WorkingDirectory = launch.WorkingDirectory,
            StandardOutputEncoding = new UTF8Encoding(false), StandardErrorEncoding = new UTF8Encoding(false), StandardInputEncoding = new UTF8Encoding(false),
        };
        CommandLine.Apply(info, arguments);
        info.Environment.Clear();
        foreach (var (k, v) in ShellEnvironment.Environment_()) info.Environment[k] = v;
        foreach (var (k, v) in shimEnvironment) info.Environment[k] = v;
        foreach (var (k, v) in launch.Environment ?? new Dictionary<string, string>()) info.Environment[k] = v;
        try { _process = Process.Start(info) ?? throw new InvalidOperationException("no process"); }
        catch (Exception e) { throw new ChatFailure(FailureKind.NotInstalled, $"{Path.GetFileName(launch.Executable)}: {e.Message}"); }
        // It ends with Folio, whatever ends Folio (AgentJob).
        AgentJob.Add(_process);
        _process.StandardInput.AutoFlush = true;
        Running[_process.Id] = this;
        _ = Task.Run(async () =>
        {
            try
            {
                while (await _process.StandardOutput.ReadLineAsync() is { } line)
                    if (line.Length > 0) _lines.Writer.TryWrite(line);
            }
            catch { }
            lock (_lock) _ended = true;
            _lines.Writer.TryComplete();
            Running.TryRemove(_process.Id, out _);
        });
        _ = Task.Run(async () =>
        {
            var buffer = new char[4096];
            try
            {
                int read;
                while ((read = await _process.StandardError.ReadAsync(buffer)) > 0)
                    lock (_lock)
                    {
                        _stderr.Append(buffer, 0, read);
                        if (_stderr.Length > 16_384) _stderr.Remove(0, _stderr.Length - 16_384);
                    }
            }
            catch { }
        });
    }

    public string Diagnostics { get { lock (_lock) return _stderr.ToString(); } }

    public void Send(string line)
    {
        lock (_lock) if (_ended) throw new ChatFailure(FailureKind.Crashed, "the agent has ended");
        // One line at a time: a chat's title and its first message may be sent at the same moment.
        try { lock (_writing) _process.StandardInput.Write(line + "\n"); }
        catch (Exception e) when (e is IOException or ObjectDisposedException or InvalidOperationException)
        {
            throw new ChatFailure(FailureKind.Crashed, "the agent has ended");
        }
    }

    public void CloseInput()
    {
        try { _process.StandardInput.Close(); } catch { }
    }

    public void Terminate()
    {
        try { if (!_process.HasExited) _process.Kill(entireProcessTree: true); } catch { }
    }

    /// <summary>Folio is quitting: every agent the chat started ends.</summary>
    public static void TerminateAll()
    {
        foreach (var process in Running.Values) process.Terminate();
    }
}

public sealed class RpcError(int code, string message, JsonNode? data = null) : Exception(message)
{
    public int Code { get; } = code;
    public JsonNode? Payload { get; } = data;
    public string Description => Payload.At("details").Str() ?? Payload.At("message").Str() ?? Message;
    public static RpcError Closed => new(-32099, "the agent has ended");
    public static RpcError MethodNotFound => new(-32601, "Method not found");
    public bool IsClosed => Code == -32099;
}

/// <summary>JSON-RPC 2.0 in both directions over one newline-delimited stream. Requests from the agent are answered
/// concurrently; notifications are handled in order.</summary>
public sealed class JsonRpcPeer(IChatTransport transport)
{
    readonly ConcurrentDictionary<int, TaskCompletionSource<JsonNode?>> _pending = new();
    int _nextId;
    bool _closed;
    Task _notifications = Task.CompletedTask;
    readonly object _lock = new();

    public void Start(Func<string, JsonNode?, Task<JsonNode?>> onRequest, Func<string, JsonNode?, Task> onNotification, Func<Task>? onEnd = null)
    {
        _ = Task.Run(async () =>
        {
            await foreach (var line in transport.Lines.ReadAllAsync())
            {
                JsonNode? message;
                try { message = JsonNode.Parse(line); } catch { continue; }
                if (message is not JsonObject o) continue;
                var method = o["method"].Str();
                if (method != null)
                {
                    var parameters = o["params"];
                    if (o["id"] is { } id)
                    {
                        var idCopy = id.DeepClone();
                        _ = Task.Run(async () =>
                        {
                            JsonObject reply;
                            try
                            {
                                var result = await onRequest(method, parameters);
                                reply = new JsonObject { ["jsonrpc"] = "2.0", ["id"] = idCopy, ["result"] = result?.DeepClone() };
                            }
                            catch (RpcError e)
                            {
                                var error = new JsonObject { ["code"] = e.Code, ["message"] = e.Message };
                                if (e.Payload != null) error["data"] = e.Payload.DeepClone();
                                reply = new JsonObject { ["jsonrpc"] = "2.0", ["id"] = idCopy, ["error"] = error };
                            }
                            catch (Exception e)
                            {
                                reply = new JsonObject { ["jsonrpc"] = "2.0", ["id"] = idCopy, ["error"] = new JsonObject { ["code"] = -32603, ["message"] = e.Message } };
                            }
                            try { transport.Send(Json.WireLine(reply)); } catch { }
                        });
                    }
                    else
                    {
                        lock (_lock)
                        {
                            var previous = _notifications;
                            _notifications = Task.Run(async () => { await previous; try { await onNotification(method, parameters); } catch { } });
                        }
                    }
                    continue;
                }
                if (o["id"].Int() is { } number && _pending.TryRemove(number, out var waiting))
                {
                    if (o["error"] is JsonObject error)
                        waiting.TrySetException(new RpcError(error["code"].Int() ?? -32603, error["message"].Str() ?? "error", error["data"]?.DeepClone()));
                    else
                        waiting.TrySetResult(o["result"]?.DeepClone());
                }
            }
            Close();
            if (onEnd != null) await onEnd();
        });
    }

    public Task<JsonNode?> Request(string method, JsonNode? parameters = null)
    {
        if (_closed) return Task.FromException<JsonNode?>(RpcError.Closed);
        var id = Interlocked.Increment(ref _nextId);
        var waiting = new TaskCompletionSource<JsonNode?>(TaskCreationOptions.RunContinuationsAsynchronously);
        _pending[id] = waiting;
        try
        {
            transport.Send(Json.WireLine(new JsonObject { ["jsonrpc"] = "2.0", ["id"] = id, ["method"] = method, ["params"] = parameters ?? new JsonObject() }));
        }
        catch (Exception e)
        {
            _pending.TryRemove(id, out _);
            waiting.TrySetException(e is ChatFailure ? RpcError.Closed : e);
        }
        return waiting.Task;
    }

    public void Notify(string method, JsonNode? parameters = null)
    {
        if (_closed) return;
        try { transport.Send(Json.WireLine(new JsonObject { ["jsonrpc"] = "2.0", ["method"] = method, ["params"] = parameters ?? new JsonObject() })); } catch { }
    }

    public void Close()
    {
        if (_closed) return;
        _closed = true;
        foreach (var id in _pending.Keys.ToList())
            if (_pending.TryRemove(id, out var waiting)) waiting.TrySetException(RpcError.Closed);
    }

    /// <summary>Waits until every notification received so far has been handled.</summary>
    public Task Drain() { lock (_lock) return _notifications; }
}
