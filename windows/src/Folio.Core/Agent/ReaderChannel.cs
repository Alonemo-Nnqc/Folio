using System.Net.Http.Headers;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace Folio.Core.Agent;

// Port of macos/.../FolioAgent/ReaderChannel.swift.

/// <summary>How folio-cli reaches the running app's reader (CHAT-12): a local HTTP channel on 127.0.0.1 with a random
/// port and a token, chosen when Folio starts and written to reader-channel.json; a reading chat also passes them in the
/// environment, with the chat's id.</summary>
public static class ReaderChannel
{
    public const string TokenHeader = "x-folio-reader-token";
    public const string PortVariable = "FOLIO_READER_PORT";
    public const string TokenVariable = "FOLIO_READER_TOKEN";
    public const string ChatVariable = "FOLIO_CHAT_SESSION";

    public sealed record Endpoint(int Port, string Token);

    /// <summary>%APPDATA%\Folio\reader-channel.json</summary>
    public static string FilePath => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Folio", "reader-channel.json");

    public static void Publish(Endpoint endpoint)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(FilePath)!);
        File.WriteAllText(FilePath, Json.Encode(new JsonObject { ["port"] = endpoint.Port, ["token"] = endpoint.Token }));
    }

    public static void Withdraw()
    {
        try { File.Delete(FilePath); } catch { }
    }

    public static Endpoint? Current(IReadOnlyDictionary<string, string?>? environment = null)
    {
        string? Get(string name) => environment != null ? environment.GetValueOrDefault(name) : Environment.GetEnvironmentVariable(name);
        if (int.TryParse(Get(PortVariable), out var port) && Get(TokenVariable) is { Length: > 0 } token) return new Endpoint(port, token);
        try
        {
            var o = JsonNode.Parse(File.ReadAllText(FilePath));
            return o["port"].Int() is { } p && o["token"].Str() is { } t ? new Endpoint(p, t) : null;
        }
        catch { return null; }
    }

    /// <summary>Calls the reader: state, goto, highlight.</summary>
    public static async Task<JsonNode> Call(string path, JsonObject body, CancellationToken cancel = default)
    {
        var endpoint = Current() ?? throw new ToolError("Folio is not running, so its reader cannot be reached. Open Folio and the paper first.");
        if (Environment.GetEnvironmentVariable(ChatVariable) is { Length: > 0 } chat) body["chat"] = chat;
        using var http = new HttpClient { Timeout = TimeSpan.FromSeconds(10) };
        using var request = new HttpRequestMessage(HttpMethod.Post, $"http://127.0.0.1:{endpoint.Port}/reader/{path}")
        {
            Content = new StringContent(Json.Encode(body), Encoding.UTF8, "application/json"),
        };
        request.Headers.Add(TokenHeader, endpoint.Token);
        HttpResponseMessage response;
        try { response = await http.SendAsync(request, cancel); }
        catch (Exception e) when (e is HttpRequestException or TaskCanceledException)
        {
            throw new ToolError($"Folio's reader did not answer (is Folio running?): {e.Message}");
        }
        var text = await response.Content.ReadAsStringAsync(cancel);
        JsonNode? value = null;
        try { value = JsonNode.Parse(text); } catch (JsonException) { }
        if (!response.IsSuccessStatusCode) throw new ToolError(value?["error"].Str() ?? "Folio's reader refused the request.");
        return value ?? new JsonObject();
    }
}
