# MaterialMCP

An MCP server that controls the [Material Maker](https://www.materialmaker.org) window you have open. Edits show up
live and go through Material Maker's own undo history.

```
MCP client <-- stdio --> MaterialMCP (.NET) <-- loopback TCP --> mcp_bridge.gd (inside Material Maker)
```

Material Maker has no remote control interface, so a small script, `Bridge/mcp_bridge.gd`, runs inside it. Godot loads
it through an `override.cfg` next to the executable; Material Maker itself is not modified. Tested with Material Maker
1.8 on Linux.

## NixOS

The flake has Material Maker from nixpkgs with the bridge already in it, and the server. No `install` step is needed.

```sh
nix run .#material-maker      # Material Maker with the bridge
nix run .#material-mcp        # the server, normally started by the MCP client
nix profile install .         # both: material-maker and MaterialMCP
```

In a NixOS or Home Manager flake, use this instead of `pkgs.material-maker`:

```nix
inputs.material-mcp.url = "path:/path/to/MaterialMCP";

# in a module that gets `inputs`
environment.systemPackages = [ inputs.material-mcp.packages.x86_64-linux.default ];
```

Then register the server with the command `MaterialMCP` and no arguments:

```json
{ "mcpServers": { "material-maker": { "command": "MaterialMCP" } } }
```

After changing NuGet packages, run `nix build .#material-mcp.fetch-deps && ./result deps.json`.

## Setup without Nix

1. Build the server:

   ```sh
   dotnet build
   ```

2. Install the bridge, passing the folder that contains the Material Maker executable:

   ```sh
   dotnet bin/Debug/net11.0/linux-x64/MaterialMCP.dll install /path/to/material_maker_1_8_linux
   ```

3. Restart Material Maker. It prints `MCP bridge: listening on 127.0.0.1:<port>`.

4. Register the server with your MCP client:

   ```json
   {
     "mcpServers": {
       "material-maker": {
         "command": "dotnet",
         "args": ["/path/to/MaterialMCP/bin/Debug/net11.0/linux-x64/MaterialMCP.dll"]
       }
     }
   }
   ```

Run `install` again after changing or updating the bridge. To uninstall, delete `override.cfg` and `mcp_bridge.gd`.

### Sandboxed clients

The server needs to read `mcp_bridge.json` in Material Maker's user folder and to reach the host's loopback interface.
The folder is `~/.local/share/material_maker_2` on Linux, `%APPDATA%\material_maker_2` on Windows and
`~/Library/Application Support/material_maker_2` on macOS. Set `MATERIAL_MAKER_USER_DIR` if it is somewhere else.

## Tools

| Tool | |
| --- | --- |
| `get_status`, `select_tab` | Open tabs |
| `new_project`, `open_project`, `save_project` | `.ptex` projects |
| `search_nodes`, `describe_node` | Node library, parameters and ports |
| `get_graph` | Nodes, connections and export targets, subgraphs included |
| `edit_graph` | Batch of edits: one undo step, all or nothing |
| `undo`, `redo` | Material Maker's own history, shared with the user |
| `render_node`, `render_preview` | Images of a node output or the 3D preview panel |
| `export_material` | Texture maps for Godot, Unity, Unreal, Blender... |

Painting projects are not supported.

## Security

The bridge only listens on 127.0.0.1, on a random port, and drops requests without the token it generates at each start.
The token is in `mcp_bridge.json`, readable only by your user on Linux and macOS.
