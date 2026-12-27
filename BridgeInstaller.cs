/// <summary>
/// Installs the bridge without modifying Material Maker itself: Godot reads an override.cfg next to
/// the executable, which adds the bridge script from Material Maker's user folder as an autoload.
/// </summary>
internal static class BridgeInstaller
{
    private const string OverrideContent =
        """
        [autoload]

        mcp_bridge="*user://mcp_bridge.gd"

        """;

    public static int Run(string[] args)
    {
        if (args.Length > 1)
        {
            Console.Error.WriteLine("Usage: MaterialMCP install [Material Maker folder or executable]");
            return 2;
        }

        try
        {
            return Install(args.FirstOrDefault());
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            Console.Error.WriteLine(e.Message);
            return 1;
        }
    }

    private static int Install(string? target)
    {
        var script = Path.Combine(MaterialMakerPaths.UserDirectory, "mcp_bridge.gd");
        Directory.CreateDirectory(MaterialMakerPaths.UserDirectory);
        using (var source = typeof(BridgeInstaller).Assembly.GetManifestResourceStream("mcp_bridge.gd")!)
        using (var destination = File.Create(script))
            source.CopyTo(destination);
        Console.WriteLine($"Installed {script}");

        if (target is null)
        {
            Console.WriteLine($"Now put this into override.cfg next to the Material Maker executable:\n\n{OverrideContent}");
            return 0;
        }

        // Launchers are often symlinks, but Godot looks next to the real executable
        var executable = new FileInfo(target);
        var folder = Directory.Exists(target)
            ? Path.GetFullPath(target)
            : executable.Exists
                ? Path.GetDirectoryName((executable.ResolveLinkTarget(returnFinalTarget: true) ?? executable).FullName)!
                : throw new FileNotFoundException($"There is no file or folder {target}");
        if (!File.Exists(Path.Combine(folder, "library", "base.json")))
            throw new IOException($"{folder} is not a Material Maker folder (it has no library/base.json)");

        var overrideFile = Path.Combine(folder, "override.cfg");
        if (folder.StartsWith("/nix/store/", StringComparison.Ordinal) && !File.Exists(overrideFile))
            throw new IOException($"{folder} is read-only. Use Material Maker from the flake instead, see \"NixOS\" in the README.");
        if (File.Exists(overrideFile))
        {
            if (!File.ReadAllText(overrideFile).Contains("mcp_bridge=\"*user://mcp_bridge.gd\""))
                throw new IOException($"{overrideFile} already exists. Add this to it by hand:\n\n{OverrideContent}");
        }
        else
        {
            File.WriteAllText(overrideFile, OverrideContent);
        }

        Console.WriteLine($"Enabled in {overrideFile}\nRestart Material Maker to load the bridge.");
        return 0;
    }
}
