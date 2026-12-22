using System.Text;
using Folio.Core.Connector;
using Xunit;

namespace Folio.Core.Tests;

/// <summary>Who may use the browser extension's service (127.0.0.1:23120).</summary>
public class ConnectorProtocolTests
{
    static ConnectorProtocol.Request Parse(string head)
    {
        var data = Encoding.UTF8.GetBytes(head.Replace("\n", "\r\n") + "\r\n");
        return ConnectorProtocol.Parse(data, data.Length).Request!;
    }

    [Theory]
    [InlineData("GET /ping HTTP/1.1\nHost: localhost:23120\nOrigin: moz-extension://y\n", null)]
    [InlineData("GET /collections HTTP/1.1\nHost: 127.0.0.1:23120\n", null)]
    [InlineData("GET /collections HTTP/1.1\nHost: 127.0.0.1:23120\nOrigin: https://evil.example\n", 403)]
    // A page in a sandboxed frame, or opened from a file, says "null".
    [InlineData("GET /collections HTTP/1.1\nHost: 127.0.0.1:23120\nOrigin: null\n", 403)]
    [InlineData("GET /collections HTTP/1.1\nHost: evil.example:23120\n", 403)]
    [InlineData("POST /save HTTP/1.1\nHost: 127.0.0.1:23120\nOrigin: chrome-extension://x\n", 403)]
    public void OnlyExtensionsAndLocalProgramsMayCall(string head, int? status) => Assert.Equal(status, ConnectorProtocol.Reject(Parse(head))?.Status);

    [Fact]
    public void WebPagesGetNoCorsHeaders()
    {
        Assert.Empty(ConnectorProtocol.CorsHeaders("null"));
        Assert.Empty(ConnectorProtocol.CorsHeaders("https://evil.example"));
        Assert.Equal("chrome-extension://abc", ConnectorProtocol.CorsHeaders("chrome-extension://abc")["Access-Control-Allow-Origin"]);
    }
}
