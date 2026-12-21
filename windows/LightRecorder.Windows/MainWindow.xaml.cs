using System.Collections.ObjectModel;
using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using LightRecorder.Core;
using LightRecorder.Core.Capture;
using CaptureMode = LightRecorder.Core.Recording.CaptureMode;
using LightRecorder.Core.Recording;
using LightRecorder.Core.Transcription;
using LightRecorder.Windows.Services;

namespace LightRecorder.Windows;

public sealed record MicItem(string Id, string Name, bool IsBuiltIn);

public sealed record TranscriptLine(string Time, string Text, double StartSeconds);

public sealed record MarkLine(string Label, double Position);

public sealed record CaptureSessionItem(string Display, MeetingSession Session);

public partial class MainWindow : Window
{
    private readonly AppModel _model;
    private readonly ObservableCollection<TranscriptLine> _transcriptLines = [];
    private readonly ObservableCollection<MarkLine> _markLines = [];
    private readonly ObservableCollection<MicItem> _micSource = [];
    private readonly ObservableCollection<CaptureSessionItem> _sessionSource = [];
    private readonly System.Windows.Threading.DispatcherTimer _timer = new() { Interval = TimeSpan.FromMilliseconds(200) };
    private string _searchQuery = "";
    private HashSet<string> _transcriptHits = new(StringComparer.Ordinal);
    private readonly HashSet<string> _imported = new(StringComparer.Ordinal);
    private bool _seeking;
    private bool _suppressMicEvent;

    public MainWindow()
    {
        InitializeComponent();
        _model = new AppModel();
        _model.Changed += () => Dispatcher.InvokeAsync(OnModelChanged);
        _model.Capture.OnCaptured += _ => Dispatcher.InvokeAsync(() =>
        {
            _model.Capture.RefreshSessionList();
            _model.RefreshCaptureSessions();
        });
        _model.Playback.Volume = (float)VolumeSlider.Value;

        RecordingsList.ItemsSource = _model.Recordings;
        TranscriptList.ItemsSource = _transcriptLines;
        MarksList.ItemsSource = _markLines;
        ScreenshotGrid.ItemsSource = _model.Screenshots;
        MicBox.ItemsSource = _micSource;
        MicBox.DisplayMemberPath = nameof(MicItem.Name);
        CaptureSessionBox.ItemsSource = _sessionSource;
        CaptureSessionBox.DisplayMemberPath = nameof(CaptureSessionItem.Display);

        RefreshMics();
        RefreshTranscript();
        RefreshStatus();
        _timer.Tick += (_, _) => OnTimer();
        _timer.Start();
    }

    private void OnModelChanged()
    {
        RefreshStatus();
        RefreshTranscript();
        RefreshCapture();
        RefreshMaterials();
    }

    // ----- 状态刷新 -----

    private void OnTimer()
    {
        if (!_seeking)
        {
            var duration = _model.Playback.Duration;
            PositionSlider.Maximum = Math.Max(duration, 0.1);
            PositionSlider.Value = _model.Playback.Position;
        }
        PositionText.Text = $"{TimeText(_model.Playback.Position)} / {TimeText(_model.Playback.Duration)}";
        PlayButton.Content = _model.Playback.IsPlaying ? "⏸" : "▶";
        RefreshStatus();
        RefreshMaterials();
    }

    private static readonly SolidColorBrush Accent = new(Color.FromRgb(0x34, 0x5F, 0xEE));

    private void RefreshStatus()
    {
        var recorder = _model.Recorder;
        PhaseText.Text = recorder.Phase switch
        {
            RecorderPhase.Idle => "准备就绪",
            RecorderPhase.Starting => "正在准备",
            RecorderPhase.Recording => "正在录音",
            RecorderPhase.Pausing => "正在暂停",
            RecorderPhase.Paused => "已暂停",
            RecorderPhase.Resuming => "正在继续录音",
            RecorderPhase.Stopping => "正在结束采集",
            _ => "正在保存"
        };
        PhaseText.Foreground = recorder.Paused ? Brushes.DarkOrange
            : recorder.Recording ? Brushes.IndianRed : Brushes.Black;
        DurationText.Text = recorder.HasSession ? TimeText(recorder.Duration) : "";
        SystemLevelFill.Width = Math.Min(110, Math.Max(0, recorder.SystemLevel) * 110);
        MicLevelFill.Width = Math.Min(110, Math.Max(0, recorder.MicLevel) * 110);
        StatusText.Text = recorder.Message;
        ErrorText.Text = recorder.ErrorMessage ?? "";
        MarkButton.Visibility = recorder.Recording ? Visibility.Visible : Visibility.Collapsed;
        PauseResumeButton.Visibility = recorder.HasSession ? Visibility.Visible : Visibility.Collapsed;
        PauseResumeButton.Content = recorder.Paused ? "继续" : "暂停";
        StartStopButton.Content = recorder.HasSession ? "结束录音" : "开始录音";
        StartStopButton.IsEnabled = recorder.HasSession || !recorder.Busy;
        CaptureStatus.Text = _model.Capture.StatusText + (_model.Capture.Reconnecting ? "（自动恢复中）" : "");
        PairScreensToggle.IsChecked = _model.PairScreens;
    }

    private static string TimeText(double seconds)
    {
        var total = Math.Max(0, (int)Math.Round(seconds));
        return $"{total / 3600:00}:{total % 3600 / 60:00}:{total % 60:00}";
    }

    private void RefreshMics()
    {
        _suppressMicEvent = true;
        _micSource.Clear();
        _micSource.Add(new MicItem("", "自动（优先内置麦克风）", false));
        foreach (var device in _model.Recorder.Microphones())
            _micSource.Add(new MicItem(device.Id, device.Name, device.IsBuiltIn));
        MicBox.SelectedIndex = 0;
        _suppressMicEvent = false;
    }

    private void RefreshMaterials()
    {
        var parts = new List<string>();
        if (_model.MaterialsStatus.Length > 0) parts.Add(_model.MaterialsStatus);
        if (_model.Transcription.IsRunning && _model.Transcription.CurrentWorker is { } worker)
            parts.Add($"转写：{worker.Status}");
        if (_model.Transcription.Error is { } problem) parts.Add(problem);
        if (_model.Transcription.InstallingEngine) parts.Add(_model.Transcription.InstallStatus);
        if (!_model.Recorder.Busy && _model.Recoveries.Count > 0)
            parts.Add($"有 {_model.Recoveries.Count} 段录音可恢复（设置 → 可恢复的录音）");
        MaterialsText.Text = string.Join("  ·  ", parts);
    }

    // ----- 录音控制 -----

    private async void OnStartStopClicked(object sender, RoutedEventArgs e)
    {
        if (_model.Recorder.HasSession) await _model.StopAsync();
        else await _model.StartAsync();
    }

    private async void OnPauseResume(object sender, RoutedEventArgs e)
    {
        if (_model.Recorder.Paused)
        {
            await _model.Recorder.ResumeAsync();
            if (_model.PairScreens) await _model.StartScreensAsync();
        }
        else
        {
            if (_model.PairScreens) _model.Capture.StopMonitoring();
            await _model.Recorder.PauseAsync();
        }
    }

    private void OnModeChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_model is null || ModeBox.SelectedItem is not ComboBoxItem item || _model.Recorder is null) return;
        var mode = item.Content?.ToString() switch
        {
            "仅系统声音" => CaptureMode.System,
            "仅麦克风" => CaptureMode.Microphone,
            _ => CaptureMode.Both
        };
        if (_model.Recorder.Mode != mode) _model.Recorder.ChangeMode(mode);
    }

    private void OnMicChanged(object sender, SelectionChangedEventArgs e)
    {
        if (_suppressMicEvent || MicBox.SelectedItem is not MicItem item) return;
        _model.Recorder.ChangeMicrophone(item.Id, item.Name);
    }

    private async void OnPairScreensToggled(object sender, RoutedEventArgs e)
    {
        _model.PairScreens = PairScreensToggle.IsChecked == true;
        if (!_model.PairScreens) _model.Capture.StopMonitoring();
        else if (_model.Recorder.Recording) await _model.StartScreensAsync();
    }

    private void OnAddMark(object sender, RoutedEventArgs e) => _model.Recorder.AddMark();

    // ----- 录音库 -----

    private void OnSearchChanged(object sender, TextChangedEventArgs e)
    {
        _searchQuery = SearchBox.Text.Trim();
        FilterRecordings();
        if (_searchQuery.Length > 0 && !_model.Transcription.IsRunning)
        {
            _ = Task.Run(() =>
            {
                var hits = _model.Transcription.SearchLibrary(_searchQuery, _model.Recordings.Select(r => r.Url));
                Dispatcher.Invoke(() => { _transcriptHits = hits; FilterRecordings(); });
            });
        }
    }

    private void FilterRecordings()
    {
        RecordingsList.Items.Filter = item => item is RecordingEntry entry
            && (_searchQuery.Length == 0
                || entry.Title.Contains(_searchQuery, StringComparison.OrdinalIgnoreCase)
                || entry.CreatedAt.ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss").Contains(_searchQuery, StringComparison.OrdinalIgnoreCase)
                || _transcriptHits.Contains(entry.Url)
                || _imported.Contains(entry.Url));
    }

    private void OnRecordingSelected(object sender, SelectionChangedEventArgs e)
    {
        if (RecordingsList.SelectedItem is not RecordingEntry entry) return;
        _model.SelectRecording(entry);
        PlayTitle.Text = entry.Title;
        RefreshTranscript();
        RefreshCapture();
    }

    private void OnImportAudio(object sender, RoutedEventArgs e)
    {
        var dialog = new Microsoft.Win32.OpenFileDialog
        {
            Filter = "音频文件|*.m4a;*.wav;*.mp3;*.aif;*.aiff;*.caf|所有文件|*.*"
        };
        if (dialog.ShowDialog(this) == true)
        {
            _imported.Add(dialog.FileName);
            var entry = _model.Recordings.FirstOrDefault(r => r.Url == dialog.FileName);
            if (entry is null)
            {
                var file = new FileInfo(dialog.FileName);
                entry = new RecordingEntry { Url = file.FullName, CreatedAt = file.CreationTimeUtc, Bytes = file.Length };
                _model.Recordings.Insert(0, entry);
            }
            RecordingsList.SelectedItem = entry;
        }
    }

    private void OnRefreshLibrary(object sender, RoutedEventArgs e)
    {
        _model.RefreshLibrary();
        _model.RefreshRecoveries();
    }

    // ----- 转写 / 重点 / 笔记 -----

    private int _tab;

    private void SwitchTab(int tab)
    {
        _tab = tab;
        TranscriptList.Visibility = tab == 0 ? Visibility.Visible : Visibility.Collapsed;
        MarksList.Visibility = tab == 1 ? Visibility.Visible : Visibility.Collapsed;
        NotesBox.Visibility = tab == 2 ? Visibility.Visible : Visibility.Collapsed;
        TabTranscript.Foreground = tab == 0 ? Accent : Brushes.Gray;
        TabMarks.Foreground = tab == 1 ? Accent : Brushes.Gray;
        TabNotes.Foreground = tab == 2 ? Accent : Brushes.Gray;
        if (tab == 2 && _model.SelectedReview is { } review) NotesBox.Text = review.Notes;
    }

    private void OnTabTranscript(object sender, RoutedEventArgs e) => SwitchTab(0);
    private void OnTabMarks(object sender, RoutedEventArgs e) => SwitchTab(1);
    private void OnTabNotes(object sender, RoutedEventArgs e) => SwitchTab(2);

    private void RefreshTranscript()
    {
        var audio = _model.SelectedAudio;
        TranscriptTitle.Text = audio is null
            ? "选择一段录音"
            : Path.GetFileNameWithoutExtension(audio);
        _transcriptLines.Clear();
        _markLines.Clear();
        var transcript = _model.Transcription.Transcript;
        if (audio is not null && transcript is not null &&
            string.Equals(transcript.AudioFile, audio, StringComparison.OrdinalIgnoreCase))
        {
            foreach (var sentence in transcript.Sentences)
            {
                _transcriptLines.Add(new TranscriptLine(
                    TranscriptDocument.TimeText(sentence.StartMs / 1000.0),
                    sentence.Text,
                    sentence.StartMs / 1000.0));
            }
            if (_transcriptLines.Count == 0 && transcript.Text.Length > 0)
            {
                foreach (var line in transcript.Text.Split('\n'))
                    _transcriptLines.Add(new TranscriptLine("", line, -1));
            }
        }
        if (_model.SelectedReview is { } review)
        {
            foreach (var mark in review.Marks)
                _markLines.Add(new MarkLine($"{TimeText(mark)}  录音重点", mark));
        }
        if (audio is not null && _transcriptLines.Count == 0 && !_model.Transcription.IsRunning)
        {
            _transcriptLines.Add(new TranscriptLine("",
                _model.Transcription.EngineAvailable
                    ? "暂无转写。可在「⋯」菜单里开始转写。"
                    : "首次使用转写需在设置中下载运行环境和模型，完成后可离线转写。", -1));
        }
    }

    private void OnFindInTranscript(object sender, RoutedEventArgs e)
    {
        var dialog = new PromptDialog("搜索当前转写", "查找", "") { Owner = this };
        if (dialog.ShowDialog() == true && dialog.Value.Length > 0)
        {
            var hit = _transcriptLines.FirstOrDefault(l => l.Text.Contains(dialog.Value, StringComparison.OrdinalIgnoreCase));
            if (hit is not null) TranscriptList.ScrollIntoView(hit);
        }
    }

    private void OnTranscriptLineClicked(object sender, MouseButtonEventArgs e)
    {
        if (_model.Recorder.Busy) return;
        if (TranscriptList.SelectedItem is not TranscriptLine line || line.StartSeconds < 0) return;
        _model.Playback.Seek(line.StartSeconds);
        _model.Playback.Play();
    }

    private void OnMarkClicked(object sender, MouseButtonEventArgs e)
    {
        if (MarksList.SelectedItem is not MarkLine mark) return;
        _model.Playback.Seek(mark.Position);
        _model.Playback.Play();
    }

    private void OnNotesLostFocus(object sender, RoutedEventArgs e) => _model.SaveNotes(NotesBox.Text);

    private void OnTranscriptMenu(object sender, RoutedEventArgs e)
    {
        var menu = new ContextMenu();
        var copy = new MenuItem { Header = "复制文字" };
        copy.Click += (_, _) =>
        {
            try { Clipboard.SetText(_model.Transcription.Transcript?.Text ?? ""); } catch { }
        };
        var rerun = new MenuItem { Header = "开始/重新转写" };
        rerun.Click += (_, _) =>
        {
            if (_model.SelectedAudio is not null)
                _model.Transcription.Start(_model.SelectedAudio, _model.Recorder.Busy);
        };
        var export = new MenuItem { Header = "导出 TXT…" };
        export.Click += (_, _) =>
        {
            if (_model.Transcription.Transcript is not { } document) return;
            var dialog = new Microsoft.Win32.SaveFileDialog
            {
                Filter = "文本文件|*.txt",
                FileName = Path.GetFileNameWithoutExtension(_model.SelectedAudio ?? "转写") + "-转写.txt"
            };
            if (dialog.ShowDialog(this) == true)
                File.WriteAllText(dialog.FileName, document.DisplayText());
        };
        menu.Items.Add(copy);
        menu.Items.Add(rerun);
        menu.Items.Add(export);
        menu.PlacementTarget = sender as Button;
        menu.IsOpen = true;
    }

    // ----- 截图视图 -----

    private void RefreshCapture()
    {
        if (_sessionSource.Count == _model.CaptureSessions.Count &&
            _sessionSource.Select(item => item.Session).SequenceEqual(_model.CaptureSessions)) return;
        _sessionSource.Clear();
        foreach (var session in _model.CaptureSessions)
            _sessionSource.Add(new CaptureSessionItem(
                $"{session.Metadata.StartedAt.ToLocalTime():yyyy-MM-dd HH:mm}（{session.Screenshots.Count} 张）", session));
        if (_sessionSource.Count > 0)
            CaptureSessionBox.SelectedIndex = Math.Max(0, _model.CaptureSessions.IndexOf(_model.SelectedScreenshotSession!));
    }

    private void OnCaptureSessionSelected(object sender, SelectionChangedEventArgs e)
    {
        if (CaptureSessionBox.SelectedItem is CaptureSessionItem item && item.Session != _model.SelectedScreenshotSession)
            _model.LoadScreenshotsOf(item.Session);
    }

    private async void OnCaptureNow(object sender, RoutedEventArgs e) => await _model.Capture.CaptureNowAsync();

    private void OnScreenshotClicked(object sender, MouseButtonEventArgs e)
    {
        if (sender is not Image { DataContext: MeetingScreenshot shot } image) return;
        if (_model.SelectedReview is not { } review) return;
        // 时间轴联动：截图时刻 → 音频内秒数 → 回听。
        var offset = review.OffsetFor(shot.CapturedAt, _model.Playback.Duration);
        if (offset is null) return;
        _model.Playback.Seek(offset.Value);
        _model.Playback.Play();
        var preview = new Window
        {
            Title = "截图预览（点击关联回听中）",
            Owner = this,
            WindowStartupLocation = WindowStartupLocation.CenterOwner,
            Width = 720, Height = 540,
            Content = new Image { Source = image.Source, Stretch = Stretch.Uniform }
        };
        preview.Show();
    }

    private void OnCaptureSettings(object sender, RoutedEventArgs e)
    {
        var menu = new ContextMenu();
        var auto = new MenuItem { Header = "自动截图（画面变化时）", IsChecked = _model.Capture.AutoCapture };
        auto.Click += (_, _) => { _model.SetAutoCapture(!_model.Capture.AutoCapture); auto.IsChecked = _model.Capture.AutoCapture; };
        var select = new MenuItem { Header = "选择并监测窗口…" };
        select.Click += async (_, _) =>
        {
            await _model.Capture.RefreshWindowsAsync();
            var picker = new WindowPicker(_model.Capture) { Owner = this };
            picker.ShowDialog();
        };
        var stop = new MenuItem { Header = _model.Capture.Reconnecting ? "取消重连" : _model.Capture.IsMonitoring ? "停止监测" : "开始监测当前窗口", IsEnabled = true };
        stop.Click += async (_, _) =>
        {
            if (_model.Capture.IsMonitoring || _model.Capture.Reconnecting) _model.Capture.StopMonitoring();
            else await _model.Capture.StartMonitoringAsync();
        };
        menu.Items.Add(auto);
        menu.Items.Add(select);
        menu.Items.Add(stop);
        menu.PlacementTarget = sender as Button;
        menu.IsOpen = true;
    }

    // ----- 播放器 -----

    private void OnPlayClicked(object sender, RoutedEventArgs e) => _model.Playback.Toggle();

    private void OnSeekStarted(object sender, RoutedEventArgs e) => _seeking = true;

    private void OnSeekDelta(object sender, DragDeltaEventArgs e) => _seeking = true;

    private void OnSeekCompleted(object sender, DragCompletedEventArgs e)
    {
        _seeking = false;
        _model.Playback.Seek(PositionSlider.Value);
    }

    private void OnVolumeChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
        { if (_model is not null) _model.Playback.Volume = (float)e.NewValue; }

    // ----- 设置 / 仅下次 -----

    private void OnSettingsClicked(object sender, RoutedEventArgs e)
        => new SettingsPane(_model) { Owner = this }.ShowDialog();

    private void OnNextTimeClicked(object sender, RoutedEventArgs e)
        => new NextTimePane(_model) { Owner = this }.ShowDialog();

    private bool _closing;
    private async void OnClosing(object? sender, System.ComponentModel.CancelEventArgs e)
    {
        if (_closing) { e.Cancel = true; return; }
        if (_model.Recorder.Busy)
        {
            e.Cancel = true;
            if (!_model.Recorder.HasSession || MessageBox.Show(this, "结束并保存录音后退出吗？", "轻录",
                MessageBoxButton.YesNo, MessageBoxImage.Question) != MessageBoxResult.Yes) return;
            _closing = true;
            try { await _model.StopAsync(); }
            finally { _closing = false; }
            if (_model.Recorder.ErrorMessage is null) _ = Dispatcher.InvokeAsync(Close);
            return;
        }
        if (_model.Transcription.IsRunning || _model.Transcription.HasPending || _model.Transcription.InstallingEngine)
        {
            e.Cancel = MessageBox.Show(this, "退出将中止后台转写或下载，仍要退出吗？", "轻录",
                MessageBoxButton.YesNo, MessageBoxImage.Question) != MessageBoxResult.Yes;
            if (e.Cancel) return;
        }
        _timer.Stop();
        _model.Shutdown();
    }
}
