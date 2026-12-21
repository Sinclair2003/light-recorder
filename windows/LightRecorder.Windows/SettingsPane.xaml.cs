using System.IO;
using System.Windows;
using System.Windows.Controls;
using LightRecorder.Core.Recording;
using LightRecorder.Core.Settings;

namespace LightRecorder.Windows;

/// 设置面板：录音保存、素材导出、存储位置、转写环境、恢复。
public partial class SettingsPane : Window
{
    private readonly AppModel _model;

    public SettingsPane(AppModel model)
    {
        _model = model;
        InitializeComponent();
        Loaded += (_, _) => Load();
    }

    private void Load()
    {
        var settings = _model.Settings.Settings;
        RecordingPathText.Text = settings.Recording.Directory;
        ArchiveBox.SelectedIndex = settings.Recording.ArchiveDepth switch
        {
            ArchiveDepth.Year => 1,
            ArchiveDepth.YearMonth => 2,
            _ => 0
        };
        NameTemplateBox.Text = settings.Recording.NameTemplate;
        AutoExportToggle.IsChecked = settings.Materials.AutoGenerate;
        ExportPathText.Text = settings.Materials.ExportDirectory;
        ScreenshotActionBox.SelectedIndex = settings.Materials.ScreenshotAction == ScreenshotExportAction.Copy ? 0 : 1;
        TranscriptTemplateBox.Text = settings.Materials.TranscriptNameTemplate;
        ScreenshotTemplateBox.Text = settings.Materials.ScreenshotNameTemplate;
        TranscriptionStorageText.Text = settings.Transcription.StorageDirectory ?? "默认（应用数据目录）";
        ScreenshotStorageText.Text = settings.Screenshots.StorageDirectory ?? "默认（图片/轻录截图）";
        EngineText.Text = _model.Transcription.EngineAvailable ? "已安装" : "未安装";
        UpdateTemplatePreview();
        RefreshRecoveries();
    }

    private void RefreshRecoveries()
    {
        RecoveriesList.ItemsSource = null;
        RecoveriesList.ItemsSource = _model.Recoveries;
        RecoveriesList.DisplayMemberPath = nameof(RecoverableSession.Id);
    }

    private string? PickFolder()
    {
        var dialog = new Microsoft.Win32.OpenFolderDialog();
        return dialog.ShowDialog(this) == true ? dialog.FolderName : null;
    }

    private void OnChooseRecordingPath(object sender, RoutedEventArgs e)
    {
        if (PickFolder() is not { } path) return;
        _model.Settings.Update(s => s.Recording.Directory = path);
        RecordingPathText.Text = path;
        _model.RefreshLibrary();
    }

    private void OnArchiveChanged(object sender, SelectionChangedEventArgs e)
    {
        if (ArchiveBox.SelectedIndex < 0) return;
        var depth = ArchiveBox.SelectedIndex switch
        {
            1 => ArchiveDepth.Year,
            2 => ArchiveDepth.YearMonth,
            _ => ArchiveDepth.None
        };
        _model.Settings.Update(s => s.Recording.ArchiveDepth = depth);
    }

    private void UpdateTemplatePreview()
    {
        TemplatePreviewText.Text = NameTemplate.Render(NameTemplateBox.Text,
            DateTime.Now, "A1B2C3", CaptureMode.Both) + ".m4a";
    }

    private void OnNameTemplateChanged(object sender, TextChangedEventArgs e) => UpdateTemplatePreview();

    private void OnApplyTemplate(object sender, RoutedEventArgs e)
    {
        _model.Settings.Update(s => s.Recording.NameTemplate = NameTemplateBox.Text.Trim());
    }

    private void OnAutoExportToggled(object sender, RoutedEventArgs e)
    {
        if (AutoExportToggle.IsChecked is { } value)
            _model.Settings.Update(s => s.Materials.AutoGenerate = value);
    }

    private void OnChooseExportPath(object sender, RoutedEventArgs e)
    {
        if (PickFolder() is not { } path) return;
        _model.Settings.Update(s => s.Materials.ExportDirectory = path);
        ExportPathText.Text = path;
    }

    private void OnScreenshotActionChanged(object sender, SelectionChangedEventArgs e)
    {
        if (ScreenshotActionBox.SelectedIndex < 0) return;
        var action = ScreenshotActionBox.SelectedIndex == 0 ? ScreenshotExportAction.Copy : ScreenshotExportAction.Move;
        _model.Settings.Update(s => s.Materials.ScreenshotAction = action);
    }

    private void OnApplyMaterialTemplates(object sender, RoutedEventArgs e)
    {
        _model.Settings.Update(s =>
        {
            s.Materials.TranscriptNameTemplate = TranscriptTemplateBox.Text.Trim();
            s.Materials.ScreenshotNameTemplate = ScreenshotTemplateBox.Text.Trim();
        });
    }

    private void OnChooseTranscriptionStorage(object sender, RoutedEventArgs e)
    {
        if (PickFolder() is not { } path) return;
        _model.Settings.Update(s => s.Transcription.StorageDirectory = path);
        TranscriptionStorageText.Text = path;
    }

    private void OnResetTranscriptionStorage(object sender, RoutedEventArgs e)
    {
        _model.Settings.Update(s => s.Transcription.StorageDirectory = null);
        TranscriptionStorageText.Text = "默认（应用数据目录）";
    }

    private void OnChooseScreenshotStorage(object sender, RoutedEventArgs e)
    {
        if (PickFolder() is not { } path) return;
        _model.Settings.Update(s => s.Screenshots.StorageDirectory = path);
        ScreenshotStorageText.Text = path;
    }

    private void OnResetScreenshotStorage(object sender, RoutedEventArgs e)
    {
        _model.Settings.Update(s => s.Screenshots.StorageDirectory = null);
        ScreenshotStorageText.Text = "默认（图片/轻录截图）";
    }

    private async void OnDownloadEngine(object sender, RoutedEventArgs e)
    {
        await _model.Transcription.DownloadEngineAsync();
        EngineText.Text = _model.Transcription.EngineAvailable ? "已安装" : "未安装";
        MessageBox.Show(this, _model.Transcription.Error ?? "转写环境已安装，可以开始转写。", "轻录");
    }

    private void OnSelectEngine(object sender, RoutedEventArgs e)
    {
        if (PickFolder() is not { } path) return;
        _model.Transcription.SelectEngine(path);
        EngineText.Text = _model.Transcription.EngineAvailable ? "已安装" : "未安装";
        if (_model.Transcription.Error is { } error) MessageBox.Show(this, error, "轻录");
    }

    private async void OnRecover(object sender, RoutedEventArgs e)
    {
        if (RecoveriesList.SelectedItem is not RecoverableSession candidate) return;
        await _model.Recorder.RecoverAsync(candidate);
        _model.RefreshLibrary();
        _model.RefreshRecoveries();
        RefreshRecoveries();
        MessageBox.Show(this, _model.Recorder.Message, "轻录");
    }

    private void OnClose(object sender, RoutedEventArgs e) => Close();
}
