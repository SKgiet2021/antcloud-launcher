using AntcloudClone.Core.Services;

namespace AntcloudClone.Core.Tests;

public class AppPathsTests
{
    [Fact]
    public void Data_directory_sits_under_local_application_data()
    {
        var expected = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            "Antcloud");

        Assert.Equal(expected, AppPaths.DataDirectory);
    }

    [Fact]
    public void Log_directory_sits_under_library_logs()
    {
        var expected = Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
            "Library",
            "Logs",
            "Antcloud");

        Assert.Equal(expected, AppPaths.LogDirectory);
    }

    [Fact]
    public void Data_combines_parts_under_the_data_directory()
    {
        Assert.Equal(AppPaths.DataDirectory, AppPaths.Data());
        Assert.Equal(
            Path.Combine(AppPaths.DataDirectory, "games", "games.json"),
            AppPaths.Data("games", "games.json"));
    }

    [Fact]
    public void Log_combines_name_under_the_log_directory()
    {
        Assert.Equal(
            Path.Combine(AppPaths.LogDirectory, "client.log"),
            AppPaths.Log("client.log"));
    }
}
