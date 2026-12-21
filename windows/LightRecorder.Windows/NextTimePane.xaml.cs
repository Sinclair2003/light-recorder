using System.Windows;
using System.Windows.Controls;
using LightRecorder.Core.Settings;

namespace LightRecorder.Windows;

/// 「仅下次」面板：一次性覆盖下一次录音的保存目录与自动转写，启动成功后清除。
public partial class NextTimePane : Window
{
    private readonly AppModel _model;

    public NextTimePane(AppModel model)
    {
        _model = model;
        InitializeComponent();
        Loaded += (_, _) => Load();
    }

    private void Load()
    {
        var over = _model.Settings.Settings.NextSessionOverride;
        DirectoryText.Text = over?.Directory ?? "跟随默认设置";
        AutoChoiceBox.SelectedIndex = over?.AutoGenerate switch
        {
            null => 0,
            true => 1,
            false => 2
        };
    }

    private void OnChooseDirectory(object sender, RoutedEventArgs e)
    {
        var dialog = new Microsoft.Win32.OpenFolderDialog();
        if (dialog.ShowDialog(this) != true) return;
        _model.Settings.SetOverride(o => o.Directory = dialog.FolderName);
        DirectoryText.Text = dialog.FolderName;
    }

    private void OnClearDirectory(object sender, RoutedEventArgs e)
    {
        _model.Settings.SetOverride(o => o.Directory = null);
        DirectoryText.Text = "跟随默认设置";
    }

    private void OnAutoChoiceChanged(object sender, SelectionChangedEventArgs e)
    {
        if (AutoChoiceBox.SelectedIndex < 0) return;
        _model.Settings.SetOverride(o => o.AutoGenerate = AutoChoiceBox.SelectedIndex switch
        {
            1 => true,
            2 => false,
            _ => null
        });
    }

    private void OnClose(object sender, RoutedEventArgs e) => Close();
}
