using System.Net;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using ModelContextProtocol;

/// <summary>Talks to the bridge script running inside the open Material Maker window.</summary>
internal sealed class MaterialMakerClient
{
    private const int SupportedProtocol = 1;

    private static readonly TimeSpan ConnectTimeout = TimeSpan.FromSeconds(3);

    // Just above the bridge's own limits, so that its more specific error arrives first
    private static readonly TimeSpan CallTimeout = TimeSpan.FromSeconds(120);
    private static readonly TimeSpan ExportTimeout = TimeSpan.FromSeconds(600);

    private static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web)
    {
        DefaultIgnoreCondition = JsonIgnoreCondition.WhenWritingNull,
    };

    private sealed record Discovery(int Protocol, int Port, string Token);

    public async Task<JsonElement> CallAsync(string method, object parameters, CancellationToken cancellationToken)
    {
        var bridge = await ReadDiscoveryAsync(cancellationToken);
        using var client = new TcpClient();

        using (var connecting = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken))
        {
            connecting.CancelAfter(ConnectTimeout);
            try
            {
                await client.ConnectAsync(IPAddress.Loopback, bridge.Port, connecting.Token);
            }
            catch (Exception e) when (e is SocketException || (e is OperationCanceledException && !cancellationToken.IsCancellationRequested))
            {
                throw new McpException("Material Maker is not running. Ask the user to start it.", e);
            }
        }

        using var calling = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        calling.CancelAfter(method == "export_material" ? ExportTimeout : CallTimeout);
        try
        {
            await using var stream = client.GetStream();
            var request = JsonSerializer.SerializeToUtf8Bytes(new { token = bridge.Token, method, @params = parameters }, Json);
            await stream.WriteAsync((byte[])[.. request, (byte)'\n'], calling.Token);

            using var reader = new StreamReader(stream, Encoding.UTF8);
            var line = await reader.ReadLineAsync(calling.Token)
                ?? throw new McpException("Material Maker closed the connection. It may have been closed or restarted; try again.");

            using var response = JsonDocument.Parse(line);
            if (response.RootElement.TryGetProperty("error", out var error))
                throw new McpException(error.GetString() ?? "Unknown Material Maker error");
            return response.RootElement.GetProperty("result").Clone();
        }
        catch (IOException e)
        {
            throw new McpException("Lost the connection to Material Maker. It may have been closed or have crashed.", e);
        }
        catch (OperationCanceledException e) when (!cancellationToken.IsCancellationRequested)
        {
            throw new McpException("Material Maker did not answer in time. It may be busy or showing a dialog.", e);
        }
    }

    private static async Task<Discovery> ReadDiscoveryAsync(CancellationToken cancellationToken)
    {
        var path = Path.Combine(MaterialMakerPaths.UserDirectory, "mcp_bridge.json");
        Discovery? discovery;
        try
        {
            discovery = JsonSerializer.Deserialize<Discovery>(await File.ReadAllTextAsync(path, cancellationToken), Json);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException or JsonException)
        {
            throw new McpException(
                $"Material Maker is not running, or its MCP bridge is not installed ({path} is missing). " +
                "Ask the user to start Material Maker (on NixOS, the one from the MaterialMCP flake), or to run " +
                "'MaterialMCP install <Material Maker folder>' and restart it.", e);
        }

        if (discovery is not { Protocol: SupportedProtocol })
            throw new McpException("The bridge in Material Maker does not match this server. Run 'MaterialMCP install' again and restart Material Maker.");
        return discovery;
    }
}
