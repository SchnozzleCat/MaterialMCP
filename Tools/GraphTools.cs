using System.ComponentModel;
using System.Text.Json;
using ModelContextProtocol.Server;

[McpServerToolType]
internal sealed class GraphTools(MaterialMakerClient materialMaker)
{
    [McpServerTool(Name = "search_nodes", ReadOnly = true)]
    [Description("Searches the node library, like the Add Node popup. Returns library items (e.g. 'Noise/Perlin') and their node types.")]
    public async Task<string> SearchNodes(
        CancellationToken cancellationToken,
        [Description("Words to search for; empty lists everything")] string query = "",
        [Description("Maximum number of items to return")] int limit = 50) =>
        (await materialMaker.CallAsync("search_nodes", new { query, limit }, cancellationToken)).GetRawText();

    [McpServerTool(Name = "describe_node", ReadOnly = true)]
    [Description("Parameters (with ranges and options), inputs and outputs. Describes either a library item or node type, or a node in the graph with its current values.")]
    public async Task<string> DescribeNode(
        CancellationToken cancellationToken,
        [Description("Library item (e.g. 'Noise/Perlin') or node type (e.g. 'perlin')")] string? node = null,
        [Description("Name of a node in the graph, instead of node")] string? name = null,
        [Description("Path of the subgraph that contains the named node; defaults to the graph on screen")] string? graph = null,
        [Description("Tab handle; defaults to the current tab")] string? tab = null) =>
        (await materialMaker.CallAsync("describe_node", new { node, name, graph, tab }, cancellationToken)).GetRawText();

    [McpServerTool(Name = "get_graph", ReadOnly = true)]
    [Description("The nodes of a graph with their positions and non-default parameters, its connections, and the material's export targets.")]
    public async Task<string> GetGraph(
        CancellationToken cancellationToken,
        [Description("Subgraph path from a node's 'subgraph' field, or \"\" for the top level; defaults to the graph on screen")] string? graph = null,
        [Description("Tab handle; defaults to the current tab")] string? tab = null) =>
        (await materialMaker.CallAsync("get_graph", new { graph, tab }, cancellationToken)).GetRawText();

    [McpServerTool(Name = "edit_graph")]
    [Description(
        """
        Applies edits in order, as a single undo step. If one fails, none are applied. Each edit has an op:
        - add: type (library item or node type), optional name, parameters, x, y, generic_size; title and text for comments
        - set: name, parameters, generic_size
        - move: name, x, y
        - remove: name
        - connect, disconnect: from, from_port, to, to_port. Connecting replaces what was connected to that input.
        Later edits can refer to added nodes by the name they asked for. The results have the actual names.
        """)]
    public async Task<string> EditGraph(
        GraphEdit[] edits,
        CancellationToken cancellationToken,
        [Description("Subgraph path to edit, or \"\" for the top level; defaults to the graph on screen")] string? graph = null,
        [Description("Tab handle; defaults to the current tab")] string? tab = null) =>
        (await materialMaker.CallAsync("edit_graph", new { edits, graph, tab }, cancellationToken)).GetRawText();

    [McpServerTool(Name = "undo")]
    [Description("Undoes the last step in a tab. That can be a change the user made, so check the returned action.")]
    public async Task<string> Undo(
        CancellationToken cancellationToken,
        [Description("Tab handle; defaults to the current tab")] string? tab = null) =>
        (await materialMaker.CallAsync("undo", new { tab }, cancellationToken)).GetRawText();

    [McpServerTool(Name = "redo")]
    [Description("Redoes the last undone step in a tab.")]
    public async Task<string> Redo(
        CancellationToken cancellationToken,
        [Description("Tab handle; defaults to the current tab")] string? tab = null) =>
        (await materialMaker.CallAsync("redo", new { tab }, cancellationToken)).GetRawText();
}

internal sealed record GraphEdit
{
    [Description("add, set, move, remove, connect or disconnect")]
    public required string Op { get; init; }

    [Description("add: library item (e.g. 'Noise/Perlin') or node type (e.g. 'perlin')")]
    public string? Type { get; init; }

    [Description("Name of the node; for add, the name to give it")]
    public string? Name { get; init; }

    [Description("Values by parameter name, see describe_node. Enums take the option's name, colors \"#rrggbb\", gradients {\"points\": [{\"pos\": 0, \"color\": \"#000000\"}, ...]}, sizes the exponent (10 is 1024 pixels).")]
    public Dictionary<string, JsonElement>? Parameters { get; init; }

    public double? X { get; init; }
    public double? Y { get; init; }

    [Description("Number of layers of nodes with a variable number of inputs, such as Blend")]
    [System.Text.Json.Serialization.JsonPropertyName("generic_size")]
    public int? GenericSize { get; init; }

    [Description("Title of a comment node")]
    public string? Title { get; init; }

    [Description("Text of a comment node")]
    public string? Text { get; init; }

    public string? From { get; init; }

    [System.Text.Json.Serialization.JsonPropertyName("from_port")]
    public int? FromPort { get; init; }

    public string? To { get; init; }

    [System.Text.Json.Serialization.JsonPropertyName("to_port")]
    public int? ToPort { get; init; }
}
