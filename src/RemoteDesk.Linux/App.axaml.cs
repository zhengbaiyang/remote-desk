using Avalonia;
using Avalonia.Controls.ApplicationLifetimes;
using Avalonia.Markup.Xaml;
using Avalonia.Markup.Xaml.Styling;
using Avalonia.Styling;
using RemoteDesk.Linux.Views;

namespace RemoteDesk.Linux;

public partial class App : Application
{
    private static readonly Uri BaseUri = new("avares://remotedesk/App.axaml");
    private static readonly Uri LightThemeUri = new("avares://remotedesk/Themes/LightTheme.axaml");
    private static readonly Uri DarkThemeUri = new("avares://remotedesk/Themes/DarkTheme.axaml");

    public override void Initialize()
    {
        AvaloniaXamlLoader.Load(this);
    }

    public override void OnFrameworkInitializationCompleted()
    {
        if (ApplicationLifetime is IClassicDesktopStyleApplicationLifetime desktop)
        {
            desktop.MainWindow = new MainWindow();
        }

        base.OnFrameworkInitializationCompleted();
    }

    public static void ApplyTheme(bool isDark)
    {
        if (Current is not App app)
            return;

        app.RequestedThemeVariant = isDark ? ThemeVariant.Dark : ThemeVariant.Light;
        var targetUri = isDark ? DarkThemeUri : LightThemeUri;
        var merged = app.Resources.MergedDictionaries;
        if (merged.Count > 0 &&
            merged[0] is ResourceInclude existing &&
            existing.Source == targetUri)
        {
            return;
        }

        var include = new ResourceInclude(BaseUri) { Source = targetUri };
        if (merged.Count > 0)
            merged[0] = include;
        else
            merged.Add(include);
    }
}
