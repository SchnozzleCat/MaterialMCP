using System.ComponentModel;
using ModelContextProtocol.Server;

[McpServerToolType]
internal sealed class ProjectTools(MaterialMakerClient materialMaker)
{
    [McpServerTool(Name = "get_status", ReadOnly = true)]
    [Description("Material Maker's version, its open tabs with their handles, and the number of renders in progress.")]
    public async Task<string> GetStatus(CancellationToken cancellationToken) =>
        (await materialMaker.CallAsync("status", new { }, cancellationToken)).GetRawText();

    [McpServerTool(Name = "select_tab", Destructive = false, Idempotent = true)]
    [Description("Shows a tab in the window.")]
    public async Task<string> SelectTab(
        [Description("Tab handle from get_status")] string tab,
        CancellationToken cancellationToken) =>
        (await materialMaker.CallAsync("select_tab", new { tab }, cancellationToken)).GetRawText();

    [McpServerTool(Name = "new_project", Destructive = false)]
    [Description("Opens a new tab with an empty material.")]
    public async Task<string> NewProject(CancellationToken cancellationToken) =>
        (await materialMaker.CallAsync("new_project", new { }, cancellationToken)).GetRawText();

    [McpServerTool(Name = "open_project", Destructive = false, Idempotent = true)]
    [Description("Opens a .ptex project in a tab, or shows its tab if it is open already.")]
    public async Task<string> OpenProject(
        [Description("Absolute path of the .ptex file")] string path,
        CancellationToken cancellationToken) =>
        (await materialMaker.CallAsync("open_project", new { path }, cancellationToken)).GetRawText();

    [McpServerTool(Name = "save_project")]
    [Description("Saves a tab as a .ptex project.")]
    public async Task<string> SaveProject(
        CancellationToken cancellationToken,
        [Description("Absolute path to save to; defaults to the project's own file")] string? path = null,
        [Description("Allow replacing a different existing file")] bool overwrite = false,
        [Description("Tab handle; defaults to the current tab")] string? tab = null) =>
        (await materialMaker.CallAsync("save_project", new { path, overwrite, tab }, cancellationToken)).GetRawText();
}
