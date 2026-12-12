using System.Threading.Channels;
using Folio.Core.Translate.Services;

namespace Folio.Core.Chat;

/// <summary>A chat's line to the one agy process Folio runs (see AgyServer): to the driver, an agent of its own. Closing or
/// ending it ends the chat's session, never the process, which other chats and translations may be using.</summary>
public sealed class AgyTransport(AgyServer server) : IChatTransport
{
    readonly AgyServer.Client _client = server.Connect();

    public ChannelReader<string> Lines => _client.Lines;
    public string Diagnostics => _client.Diagnostics;
    public void Send(string line) => _client.Send(line);
    public void CloseInput() => _client.Close();
    public void Terminate() => _client.Close();
}
