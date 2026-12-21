using System.Windows;
using System.Windows.Controls;
using LightRecorder.Windows.Capture;
using LightRecorder.Windows.Services;

namespace LightRecorder.Windows;

/// 窗口选择器：列出可截图窗口，默认高亮腾讯会议候选。
public partial class WindowPicker : Window
{
    private readonly CaptureService _capture;

    public WindowPicker(CaptureService capture)
    {
        _capture = capture;
        InitializeComponent();
        Loaded += (_, _) => Refresh();
    }

    private void Refresh()
    {
        WindowsList.Items.Clear();
        foreach (var window in _capture.Windows)
        {
            var visible = window.IsOnScreen ? "" : "（不可见）";
            var item = new ListBoxItem { Content = $"{window.Title} — {window.AppName}{visible}", Tag = window };
            WindowsList.Items.Add(item);
        }
        var selected = _capture.SelectedWindow;
        if (selected is not null)
        {
            var match = WindowsList.Items.OfType<ListBoxItem>()
                .FirstOrDefault(i => i.Tag is CapturableWindow w && w.Handle == selected.Handle);
            if (match is not null) { match.IsSelected = true; WindowsList.ScrollIntoView(match); }
        }
    }

    private async void OnRefresh(object sender, RoutedEventArgs e)
    {
        await _capture.RefreshWindowsAsync();
        Refresh();
    }

    private async void OnStart(object sender, RoutedEventArgs e)
    {
        var selected = _capture.SelectedWindow;
        if (WindowsList.SelectedItem is ListBoxItem { Tag: CapturableWindow window })
        {
            _capture.SelectWindow(window);
            await _capture.StartMonitoringAsync(window);
            _capture.Recorder?.RememberFolder(_capture.Engine.CurrentSessionDirectory ?? "");
        }
        else if (selected is not null)
        {
            await _capture.StartMonitoringAsync(selected);
        }
        Close();
    }

    private void OnCancel(object sender, RoutedEventArgs e) => Close();
}
