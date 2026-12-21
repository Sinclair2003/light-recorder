using System.Windows;

namespace LightRecorder.Windows;

public partial class App : Application
{
    protected override void OnStartup(StartupEventArgs e)
    {
        base.OnStartup(e);
        // 全局异常兜底：写日志并继续，录音核心尽量不因 UI 异常而丢数据。
        DispatcherUnhandledException += (_, args) =>
        {
            System.Diagnostics.Debug.WriteLine($"未处理异常：{args.Exception}");
            args.Handled = true;
        };
    }
}
