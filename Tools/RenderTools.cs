using System.ComponentModel;
using System.Text.Json;
using ModelContextProtocol.Protocol;
using ModelContextProtocol.Server;

[McpServerToolType]
internal sealed class RenderTools(MaterialMakerClient materialMaker)
{
    [McpServerTool(Name = "render_node", ReadOnly = true)]
    [Description("Renders an output of a node and returns the image.")]
    public async Task<IEnumerable<ContentBlock>> RenderNode(
        [Description("Name of the node in the graph")] string name,
        CancellationToken cancellationToken,
        [Description("Output port")] int output = 0,
        [Description("Edge length in pixels, 16 to 2048")] int size = 512,
        [Description("Path of the subgraph that contains the node; defaults to the graph on screen")] string? graph = null,
        [Description("Tab handle; defaults to the current tab")] string? tab = null) =>
        ToImage(await materialMaker.CallAsync("render_node", new { name, output, size, graph, tab }, cancellationToken));

    [McpServerTool(Name = "render_preview", ReadOnly = true)]
    [Description("Returns the 3D preview panel as the user sees it: the lit material on the mesh, camera and environment they chose.")]
    public async Task<IEnumerable<ContentBlock>> RenderPreview(
        CancellationToken cancellationToken,
        [Description("Tab handle; defaults to the current tab. Shows that tab.")] string? tab = null) =>
        ToImage(await materialMaker.CallAsync("render_preview", new { tab }, cancellationToken));

    [McpServerTool(Name = "export_material")]
    [Description("Exports the material's texture maps for a game engine or renderer and returns the files written. Replaces existing maps with the same names.")]
    public async Task<string> ExportMaterial(
        [Description("Absolute path prefix, e.g. /home/me/textures/rock writes rock_albedo.png and so on")]
        string path_prefix,
        [Description("One of the export_targets from get_graph, e.g. 'Godot/Godot 4 Standard'")] string target,
        CancellationToken cancellationToken,
        [Description("Edge length in pixels; defaults to the material's size")] int? size = null,
        [Description("Tab handle; defaults to the current tab")] string? tab = null) =>
        (await materialMaker.CallAsync("export_material", new { path_prefix, target, size, tab }, cancellationToken)).GetRawText();

    private static IEnumerable<ContentBlock> ToImage(JsonElement result)
    {
        yield return ImageContentBlock.FromBytes(result.GetProperty("png").GetBytesFromBase64(), "image/png");
        // Buffers whose shader does not compile stay pending forever
        if (result.GetProperty("pending_renders").GetInt32() is > 0 and var pending)
            yield return new TextContentBlock { Text = $"{pending} buffers had not finished rendering, so the image may be incomplete." };
    }
}
