using System.Windows;
using System.Windows.Controls;

namespace LightRecorder.Windows;

/// 简单文本输入对话框。
public partial class PromptDialog : Window
{
    public string Value { get; private set; } = "";

    public PromptDialog(string title, string label, string initial)
    {
        InitializeComponent();
        Title = title;
        LabelText.Text = label;
        InputBox.Text = initial;
        Loaded += (_, _) => { InputBox.Focus(); InputBox.SelectAll(); };
    }

    private void OnOk(object sender, RoutedEventArgs e)
    {
        Value = InputBox.Text;
        DialogResult = true;
    }

    private void OnInputKeyDown(object sender, System.Windows.Input.KeyEventArgs e)
    {
        if (e.Key == System.Windows.Input.Key.Enter)
        {
            Value = InputBox.Text;
            DialogResult = true;
        }
        else if (e.Key == System.Windows.Input.Key.Escape)
        {
            DialogResult = false;
        }
    }

    private void OnCancel(object sender, RoutedEventArgs e) => DialogResult = false;
}
