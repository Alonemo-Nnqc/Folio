using System;
using System.IO;
using System.Net;
using System.Threading;

namespace Folio.WordAddin
{
    /// <summary>
    /// HTTP client for Folio's Word bridge on 127.0.0.1 (23121 by default; FOLIO_WORD_PORT overrides it, matching the
    /// Folio side). Every request carries the shared token from %APPDATA%\Folio\word-bridge.token.
    /// </summary>
    internal sealed class WordBridgeClient
    {
        readonly string _baseUrl;
        int _lastStatus;
        static string _lastFailure;

        static void NoteFailure(string text)
        {
            if (text == _lastFailure) return;
            _lastFailure = text;
            Log.Write(text);
        }

        public WordBridgeClient()
        {
            int port = ParsePort(Environment.GetEnvironmentVariable("FOLIO_WORD_PORT"));
            _baseUrl = "http://127.0.0.1:" + (port > 0 ? port : 23121);
        }

        public int LastStatus => Volatile.Read(ref _lastStatus);

        static string TokenPath => Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Folio", "word-bridge.token");

        public PingResponse Ping() => Send<PingResponse>("GET", "/word/ping", null, 4000);
        public WordSyncResponse Sync(WordSyncRequest request) => Send<WordSyncResponse>("POST", "/word/sync", request, 150000);
        public CiteResponse Cite(WordCiteRequest request) => Send<CiteResponse>("POST", "/word/cite", request, 15000);
        public WordQuickCiteResponse QuickCite(WordQuickCiteRequest request) => Send<WordQuickCiteResponse>("POST", "/word/quick-cite", request, 30000);
        public WordCommandEnvelope NextCommand(int waitSeconds = 20) =>
            Send<WordCommandEnvelope>("GET", "/word/commands?wait=" + waitSeconds, null, (waitSeconds + 15) * 1000);

        public bool Active(string sessionId) =>
            Send<OkResponse>("POST", "/word/active", new WordActiveRequest { SessionId = sessionId }, 4000) != null;

        public bool CloseSession(string sessionId) =>
            Send<OkResponse>("POST", "/word/session/close", new WordSessionCloseRequest { SessionId = sessionId }, 4000) != null;

        public bool PostResult(WordCommandResult result) =>
            Send<OkResponse>("POST", "/word/commandResult", result, 6000) != null;

        T Send<T>(string method, string path, object body, int timeoutMs) where T : class
        {
            for (int attempt = 0; attempt < 2; attempt++)
            {
                string token = ReadToken();
                if (string.IsNullOrEmpty(token))
                {
                    Volatile.Write(ref _lastStatus, 0);
                    NoteFailure(path + ": token file missing at " + TokenPath);
                    return null;
                }

                HttpWebRequest request;
                try
                {
                    request = (HttpWebRequest)WebRequest.Create(_baseUrl + path);
                    request.Method = method;
                    request.Timeout = timeoutMs;
                    request.ReadWriteTimeout = timeoutMs;
                    request.Proxy = null;
                    request.KeepAlive = false;
                    request.ServicePoint.Expect100Continue = false;
                    request.Headers["x-folio-word-token"] = token;
                    if (body != null)
                    {
                        byte[] payload = Json.Serialize(body);
                        request.ContentType = "application/json; charset=utf-8";
                        request.ContentLength = payload.Length;
                        using (var stream = request.GetRequestStream()) stream.Write(payload, 0, payload.Length);
                    }
                    using (var response = (HttpWebResponse)request.GetResponse())
                    using (var stream = response.GetResponseStream())
                    using (var buffer = new MemoryStream())
                    {
                        if (stream != null) stream.CopyTo(buffer);
                        Volatile.Write(ref _lastStatus, (int)response.StatusCode);
                        _lastFailure = null;
                        return Json.Deserialize<T>(buffer.ToArray());
                    }
                }
                catch (WebException e)
                {
                    var response = e.Response as HttpWebResponse;
                    int status = response != null ? (int)response.StatusCode : 0;
                    if (response != null) response.Close();
                    Volatile.Write(ref _lastStatus, status);
                    // A 403 means Folio restarted with a new token: read the token file again and retry once.
                    if (attempt == 0 && status == 403)
                    {
                        Thread.Sleep(150);
                        continue;
                    }
                    NoteFailure(path + ": " + e.Status + " http=" + status + " " + e.Message);
                    return null;
                }
                catch (Exception e)
                {
                    Volatile.Write(ref _lastStatus, 0);
                    NoteFailure(path + ": " + e.GetType().Name + ": " + e.Message);
                    return null;
                }
            }
            return null;
        }

        static string ReadToken()
        {
            for (int attempt = 0; attempt < 3; attempt++)
            {
                try
                {
                    if (File.Exists(TokenPath))
                    {
                        string token = File.ReadAllText(TokenPath).Trim();
                        if (token.Length > 0) return token;
                    }
                }
                catch (IOException) { }
                if (attempt < 2) Thread.Sleep(50);
            }
            return null;
        }

        static int ParsePort(string value) => int.TryParse(value, out var port) && port > 0 ? port : 0;
    }
}
