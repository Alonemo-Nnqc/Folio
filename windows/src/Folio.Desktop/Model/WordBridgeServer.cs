using System.Net;
using System.Net.Sockets;
using System.Text.Json;
using System.Text.Json.Nodes;
using Folio.Core;
using Folio.Core.Citation;
using Folio.Core.Connector;
using Folio.Core.Word;
using static Folio.Core.Connector.ConnectorProtocol;

namespace Folio.App;

/// <summary>
/// The local service the Word add-in talks to: 127.0.0.1:23121, Folio's own token only. Formatting stays in Folio
/// (citeproc-js and the library live here); the add-in writes fields and reports the documents it has open.
/// </summary>
public sealed class WordBridgeServer(AppModel model)
{
    public enum ServerState { Stopped, Running, Failed }

    TcpListener? _listener;
    CancellationTokenSource? _cts;
    string? _token;
    long _lastClientSeen;

    public ServerState State { get; private set; } = ServerState.Stopped;
    public string? FailureReason { get; private set; }
    public string? Token => _token;
    public int Port => WordBridgeProtocol.PortNumber;
    public event Action? StateChanged;
    public WordCommandQueue Commands { get; } = new();

    static string TokenPath => Path.Combine(AppSettings.Folder, WordBridgeProtocol.TokenFileName);

    /// <summary>True while the add-in has polled recently; its long poll is renewed continuously while Word runs.</summary>
    public bool ClientConnected
    {
        get
        {
            long seen = Interlocked.Read(ref _lastClientSeen);
            return State == ServerState.Running && seen != 0 && Environment.TickCount64 - seen < 45_000;
        }
    }

    public void Start()
    {
        if (_listener != null) return;
        try
        {
            Directory.CreateDirectory(AppSettings.Folder);
            _token = Guid.NewGuid().ToString("N");
            File.WriteAllText(TokenPath, _token);
            var listener = new TcpListener(IPAddress.Loopback, Port);
            listener.Start();
            _listener = listener;
            _cts = new CancellationTokenSource();
            Interlocked.Exchange(ref _lastClientSeen, 0);
            State = ServerState.Running;
            FailureReason = null;
            AcceptLoop(listener, _cts.Token).Fire();
        }
        catch (SocketException e)
        {
            State = ServerState.Failed;
            FailureReason = e.SocketErrorCode == SocketError.AddressAlreadyInUse
                ? Loc.S("端口 %@ 已被占用（是否打开了另一个 Folio？）", Port.ToString())
                : e.Message;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            State = ServerState.Failed;
            FailureReason = e.Message;
        }
        StateChanged?.Invoke();
    }

    public void Stop()
    {
        if (_listener == null) return;
        _cts?.Cancel();
        _listener.Stop();
        _listener = null;
        State = ServerState.Stopped;
        Interlocked.Exchange(ref _lastClientSeen, 0);
        Commands.FailAll(Loc.S("Word 集成已停止"));
        try { if (File.Exists(TokenPath)) File.Delete(TokenPath); } catch { }
        StateChanged?.Invoke();
    }

    async Task AcceptLoop(TcpListener listener, CancellationToken ct)
    {
        while (!ct.IsCancellationRequested)
        {
            TcpClient client;
            try { client = await listener.AcceptTcpClientAsync(ct); }
            catch { return; }
            Handle(client, ct).Fire();
        }
    }

    async Task Handle(TcpClient client, CancellationToken ct)
    {
        using var _ = client;
        var stream = client.GetStream();
        var buffer = new byte[64 * 1024];
        int length = 0;
        Request? request = null;
        while (true)
        {
            if (length == buffer.Length) Array.Resize(ref buffer, Math.Min(buffer.Length * 2, MaxBodyBytes + 64 * 1024));
            int read;
            try { read = await stream.ReadAsync(buffer.AsMemory(length, buffer.Length - length), ct); }
            catch { return; }
            if (read == 0) return;
            length += read;
            var (state, parsed, error) = Parse(buffer, length);
            if (state == ParseState.Incomplete) continue;
            if (state == ParseState.Invalid)
            {
                await Send(stream, Response.Error(error!, error!.Contains("large") ? 413 : 400));
                return;
            }
            request = parsed;
            break;
        }
        Response response;
        try { response = await Route(request!, ct); }
        catch (Exception e) when (e is not OutOfMemoryException)
        {
            CrashLog.Write(e);
            response = Response.Error(e.Message, 500);
        }
        await Send(stream, response);
    }

    static async Task Send(NetworkStream stream, Response response)
    {
        try { await stream.WriteAsync(response.Serialized()); } catch { }
    }

    async Task<Response> Route(Request request, CancellationToken ct)
    {
        if (!IsLocalHost(request.HeaderValue("host"))) return Response.Error("Folio only answers requests to 127.0.0.1.", 403);
        if (request.HeaderValue("origin") != null) return Response.Error("Origin not allowed.", 403);
        if (_token == null || !string.Equals(request.HeaderValue(WordBridgeProtocol.TokenHeader), _token, StringComparison.Ordinal))
            return Response.Error("Invalid token.", 403);

        switch (request.Method, request.Path)
        {
            case ("GET", "/word/ping"):
                TouchClient();
                return Json(Ping());
            case ("POST", "/word/sync"):
                TouchClient();
                return Sync(request);
            case ("POST", "/word/active"):
                TouchClient();
                if (Deserialize<WordActiveRequest>(request) is { } active)
                    model.WordSessions.SetActive(string.IsNullOrEmpty(active.SessionId) ? null : active.SessionId);
                return Json(new JsonObject { ["ok"] = true });
            case ("POST", "/word/session/close"):
                TouchClient();
                if (Deserialize<WordSessionCloseRequest>(request) is { } closing)
                    model.WordSessions.Remove(closing.SessionId);
                return Json(new JsonObject { ["ok"] = true });
            case ("POST", "/word/cite"):
                TouchClient();
                return await Cite(request);
            case ("POST", "/word/quick-cite"):
                TouchClient();
                if (Deserialize<WordQuickCiteRequest>(request) is not { } quick) return Response.Error("Invalid JSON", 400);
                return Json(model.QuickCiteWord(quick));
            case ("GET", "/word/commands"):
                TouchClient();
                int seconds = int.TryParse(request.Query.GetValueOrDefault("wait"), out var parsed) ? Math.Clamp(parsed, 0, 30) : 25;
                var command = await Commands.NextAsync(TimeSpan.FromSeconds(seconds), ct);
                return Json(new WordCommandEnvelope { Command = command });
            case ("POST", "/word/commandResult"):
                TouchClient();
                if (Deserialize<WordCommandResult>(request) is { } result) Commands.Complete(result);
                return Json(new JsonObject { ["ok"] = true });
            default:
                return Response.Error("Not found", 404);
        }
    }

    JsonObject Ping()
    {
        var sessions = model.WordSessions.Sessions;
        return new JsonObject
        {
            ["ok"] = true,
            ["version"] = Updater.CurrentVersion,
            ["apiVersion"] = 1,
            ["defaultStyle"] = model.DefaultStyle.Raw(),
            ["library"] = Path.GetFileName(model.Library.Root.TrimEnd('\\', '/')),
            ["port"] = Port,
            ["activeSessionId"] = model.WordSessions.ActiveSessionId,
            ["styles"] = new JsonArray(WordFields.Styles.Select(s => (JsonNode)new JsonObject
            {
                ["raw"] = s.Raw(),
                ["name"] = s.DisplayName(),
            }).ToArray()),
            ["sessions"] = new JsonArray(sessions.Select(s => (JsonNode)new JsonObject
            {
                ["sessionId"] = s.SessionId,
                ["documentName"] = s.DocumentName,
                ["style"] = s.Style.Raw(),
                ["active"] = s.Active,
                ["itemCount"] = s.Items.Count,
            }).ToArray()),
        };
    }

    Response Sync(Request request)
    {
        var body = Deserialize<WordSyncRequest>(request);
        if (body == null) return Response.Error("Invalid JSON", 400);
        try
        {
            return Json(model.SyncWord(body));
        }
        catch (Exception e) when (e is not OutOfMemoryException)
        {
            CrashLog.Write(e);
            return Json(new WordSyncResponse { Ok = false, Error = e.Message, SessionId = body.SessionId, DocumentName = body.DocumentName });
        }
    }

    async Task<Response> Cite(Request request)
    {
        var body = Deserialize<WordCiteRequest>(request);
        if (body == null) return Response.Error("Invalid JSON", 400);
        if (string.IsNullOrWhiteSpace(body.RequestId)) return Response.Error("Missing requestId", 400);
        var opened = new TaskCompletionSource();
        model.RunOnUi(() =>
        {
            try
            {
                App.OpenWordPicker(body);
                opened.TrySetResult();
            }
            catch (Exception e)
            {
                CrashLog.Write(e);
                opened.TrySetException(e);
            }
        });
        try
        {
            await opened.Task.WaitAsync(TimeSpan.FromSeconds(10));
            return Json(new JsonObject { ["ok"] = true, ["requestId"] = body.RequestId });
        }
        catch (Exception e) when (e is TimeoutException or InvalidOperationException)
        {
            return Response.Error(e.Message, 500);
        }
    }

    void TouchClient() => Interlocked.Exchange(ref _lastClientSeen, Environment.TickCount64);

    /// <summary>Sends a command (the picker's citation or a quick citation) and waits for the add-in's result.</summary>
    public async Task<WordCommandResult> ExecuteAsync(WordCommand command, TimeSpan timeout)
    {
        var result = Commands.Enqueue(command);
        try { return await result.WaitAsync(timeout); }
        catch (TimeoutException)
        {
            string error = Loc.S("Word 未响应，请查看 Word 是否处于对话框中。");
            Commands.Abandon(command.Id, error);
            return new WordCommandResult { Id = command.Id, Ok = false, Error = error };
        }
    }

    public async Task<WordCommandResult> QuickCiteAsync(IReadOnlyList<string> itemIds)
    {
        if (!ClientConnected)
            return new WordCommandResult { Ok = false, Error = Loc.S("Word 加载项未连接。请在 Word 中打开文档，并确认已启用 Folio 加载项。") };
        var command = new WordCommand
        {
            Id = NewCommandId(),
            Type = WordCommandTypes.QuickCite,
            ItemIds = [.. itemIds],
        };
        return await ExecuteAsync(command, TimeSpan.FromSeconds(90));
    }

    public static string NewCommandId() => "cmd" + Guid.NewGuid().ToString("N")[..12];

    static Response Json<T>(T value) => Response.Json(JsonNode.Parse(JsonSerializer.Serialize(value, WordJson.Options))!);

    static T? Deserialize<T>(Request request) where T : class
    {
        try { return JsonSerializer.Deserialize<T>(request.Body, WordJson.Options); }
        catch (JsonException) { return null; }
    }
}
