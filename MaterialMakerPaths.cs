internal static class MaterialMakerPaths
{
    /// <summary>Material Maker's Godot user:// folder.</summary>
    public static string UserDirectory =>
        Environment.GetEnvironmentVariable("MATERIAL_MAKER_USER_DIR") is { Length: > 0 } custom
            ? custom
            : Path.Combine(
                Environment.GetFolderPath(
                    // Godot uses XDG_DATA_HOME on Linux, %APPDATA% on Windows and Application Support on macOS
                    OperatingSystem.IsLinux() ? Environment.SpecialFolder.LocalApplicationData : Environment.SpecialFolder.ApplicationData,
                    Environment.SpecialFolderOption.DoNotVerify),
                "material_maker_2");
}
