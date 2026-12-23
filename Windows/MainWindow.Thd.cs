using System.Windows;
using System.Windows.Media;

namespace APTool;

public partial class MainWindow
{
    private static readonly Brush ThdIdleBackground = MakeBrush(36, 48, 65);
    private static readonly Brush ThdActiveBackground = MakeBrush(74, 42, 49);
    private static readonly Brush ThdCoralBrush = MakeBrush(255, 120, 138);
    private static readonly Brush ThdActiveDotBrush = MakeBrush(255, 225, 229);
    private static readonly Brush ThdIdleTextBrush = MakeBrush(224, 233, 247);
    private static readonly Brush ThdActiveTextBrush = MakeBrush(255, 209, 216);

    private readonly ThdRecorder thdRecorder = new();
    private ThdTrendWindow? thdTrend;
    private Reading?[]? lastResults;

    private static Brush MakeBrush(byte r, byte g, byte b)
    {
        var brush = new SolidColorBrush(Color.FromRgb(r, g, b));
        brush.Freeze();
        return brush;
    }

    internal bool CanRecordThd => input?.Input is { Length: > 0 } && InChannel.Selected.Length > 0;
    internal bool IsLatencyBusy => latency?.Busy == true || updating;
    internal string ThdUnit => thdUnit switch { 0 => "%", 1 => "ppm", _ => "dB" };
    internal int ThdUnitIndex => thdUnit;

    internal void SetThdUnit(int index)
    {
        thdUnit = Math.Clamp(index, 0, 2);
        if (ThdPage.IsChecked == true)
        {
            if (Unit.SelectedIndex != thdUnit) Unit.SelectedIndex = thdUnit;
            Chart.Display(ThdUnit);
        }
    }

    internal bool StartThdRecording()
    {
        if (latency?.Busy == true || updating)
        {
            Message("往返延迟测试期间无法录制 THD+N。");
            return false;
        }
        var device = input;
        var selected = InChannel.Selected;
        if (device?.Input is not { Length: > 0 } || selected.Length == 0 || device.Input.Length != selected.Length)
        {
            Message("请先选择输入驱动和通道。");
            return false;
        }
        var channels = selected.Select((channel, row) => (channel, row, device.Inputs[channel])).ToArray();
        thdRecorder.Start(channels);
        var seeded = new double[selected.Length];
        for (int i = 0; i < selected.Length; i++)
            seeded[i] = ThdFormat.Db(i < lastResults?.Length ? lastResults[i] : null);
        thdRecorder.Append(0, seeded);
        Message();
        return true;
    }

    internal void StopThdRecording(string reason = "")
    {
        if (!thdRecorder.IsRecording) return;
        thdRecorder.Stop(reason);
        if (!updating) Message();
    }

    private void FeedThdRecorder(Reading?[] results)
    {
        if (!thdRecorder.IsRecording) return;
        var selected = InChannel.Selected;
        if (input?.Input is not { Length: > 0 } || selected.Length != results.Length ||
            !thdRecorder.ChannelIDs.SequenceEqual(selected))
        {
            StopThdRecording("输入通道或设置已变更，录制已停止。");
            return;
        }
        double time = (DateTime.UtcNow - thdRecorder.StartedAt).TotalSeconds;
        var values = new double[results.Length];
        for (int i = 0; i < results.Length; i++) values[i] = ThdFormat.Db(results[i]);
        thdRecorder.Append(time, values);
    }

    private void UpdateThdButton()
    {
        if (ThdRecord == null || ThdRecordLabel == null || ThdRecordDot == null || ThdTrendButton == null) return;
        bool recording = thdRecorder.IsRecording;
        bool show = ThdPage.IsChecked == true;
        ThdRecord.Visibility = ThdTrendButton.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
        ThdRecordLabel.Text = recording ? "停止录制" : "录制 THD+N";
        ThdRecordDot.Fill = recording ? ThdActiveDotBrush : ThdCoralBrush;
        ThdRecordLabel.Foreground = recording ? ThdActiveTextBrush : ThdIdleTextBrush;
        ThdRecord.Background = recording ? ThdActiveBackground : ThdIdleBackground;
        bool enabled = recording || (CanRecordThd && !IsLatencyBusy);
        ThdRecord.IsEnabled = enabled;
        ThdRecord.Opacity = enabled ? 1 : .45;
        ThdRecord.ToolTip = recording ? "停止录制 THD+N 并保留已记录的趋势"
            : enabled ? "录制一段时间内各输入通道的 THD+N 变化，并打开趋势窗口"
            : IsLatencyBusy ? "往返延迟测试期间无法录制 THD+N"
            : "请先选择输入驱动和通道";
        ThdTrendButton.IsEnabled = true;
    }

    private void ThdRecordClick(object sender, RoutedEventArgs e)
    {
        if (thdRecorder.IsRecording)
        {
            StopThdRecording();
            return;
        }
        if (StartThdRecording()) OpenThdTrend();
    }

    private void ThdTrendClick(object sender, RoutedEventArgs e) => OpenThdTrend();

    private void OpenThdTrend()
    {
        if (thdTrend != null)
        {
            if (thdTrend.WindowState == WindowState.Minimized) thdTrend.WindowState = WindowState.Normal;
            thdTrend.Activate();
            return;
        }
        thdTrend = new ThdTrendWindow(this, thdRecorder) { Owner = this };
        thdTrend.Closed += (_, _) => { thdTrend = null; UpdateThdButton(); };
        thdTrend.Show();
    }
}
