{
  description = "Material Maker with a built-in MCP bridge, and the MCP server that controls it";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      system = "x86_64-linux"; # the only platform nixpkgs packages Material Maker for
      pkgs = nixpkgs.legacyPackages.${system};
      inherit (pkgs) lib;
    in
    {
      packages.${system} = {
        # Material Maker from nixpkgs, plus the bridge. Copied rather than overridden, so that Material Maker
        # itself still comes from the binary cache.
        material-maker =
          pkgs.runCommand "material-maker-mcp-${pkgs.material-maker.version}"
            {
              meta = pkgs.material-maker.meta // {
                description = "Material Maker with the MaterialMCP bridge";
              };
            }
            ''
              cp -r --no-preserve=ownership ${pkgs.material-maker} $out
              chmod -R u+w $out
              ln -sf $out/share/material-maker/material-maker $out/bin/material-maker

              # Godot reads override.cfg next to the real executable
              cp ${./Bridge/mcp_bridge.gd} $out/share/material-maker/mcp_bridge.gd
              cat > $out/share/material-maker/override.cfg <<EOF
              [autoload]

              mcp_bridge="*$out/share/material-maker/mcp_bridge.gd"
              EOF
            '';

        material-mcp = pkgs.buildDotnetModule {
          pname = "material-mcp";
          version = "0.1.0";

          src = lib.fileset.toSource {
            root = ./.;
            fileset = lib.fileset.unions [
              ./MaterialMCP.csproj
              ./README.md
              ./Bridge
              ./Tools
              ./BridgeInstaller.cs
              ./MaterialMakerClient.cs
              ./MaterialMakerPaths.cs
              ./Program.cs
            ];
          };

          projectFile = "MaterialMCP.csproj";
          nugetDeps = ./deps.json; # regenerate with: nix build .#material-mcp.fetch-deps && ./result deps.json
          dotnet-sdk = pkgs.dotnetCorePackages.sdk_11_0;
          dotnet-runtime = pkgs.dotnetCorePackages.runtime_11_0;
          runtimeId = "linux-x64";

          # The project builds standalone executables for NuGet; here it uses the runtime from nixpkgs
          dotnetFlags = [
            "-p:RuntimeIdentifiers=linux-x64"
            "-p:SelfContained=false"
            "-p:PublishSelfContained=false"
            "-p:PublishSingleFile=false"
          ];

          executables = [ "MaterialMCP" ];
          meta = {
            description = "MCP server that controls a running Material Maker window";
            mainProgram = "MaterialMCP";
            platforms = [ system ];
          };
        };

        # Both, for installing in one go
        default = pkgs.symlinkJoin {
          name = "material-maker-with-mcp";
          paths = [
            self.packages.${system}.material-maker
            self.packages.${system}.material-mcp
          ];
          meta.mainProgram = "material-maker";
        };
      };

      formatter.${system} = pkgs.nixfmt;
    };
}
