using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Hosting;
using Microsoft.Extensions.Logging;

if (args is ["install", .. var installArgs])
    return BridgeInstaller.Run(installArgs);

var builder = Host.CreateApplicationBuilder(args);

// Configure all logs to go to stderr (stdout is used for the MCP protocol messages).
builder.Logging.AddConsole(o => o.LogToStandardErrorThreshold = LogLevel.Trace);

builder.Services
    .AddSingleton<MaterialMakerClient>()
    .AddMcpServer(o => o.ServerInstructions =
        """
        Controls the Material Maker window the user has open, for building procedural PBR materials from node graphs.
        The user sees every edit live and can undo it. Tools act on the current tab unless given a tab handle.

        Workflow: get_graph to see what is there, search_nodes and describe_node to find nodes and their exact
        parameter names and ports, edit_graph to build, then render_node and render_preview to look at the result.
        Connect the final maps to the inputs of the node called "Material" (describe_node with name "Material" lists them).
        Ports count from 0. Only save or export when the user wants files.
        """)
    .WithStdioServerTransport()
    .WithTools<ProjectTools>()
    .WithTools<GraphTools>()
    .WithTools<RenderTools>();

await builder.Build().RunAsync();
return 0;
