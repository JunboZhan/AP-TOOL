using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;

namespace APTool;

public partial class ThdTrendWindow : Window
{
    private static readonly string[] Units = ["%", "ppm", "dB"];
    private static readonly Brush ActiveBrush = Frozen(255, 120, 138);
    private static readonly Brush ActiveSoftBrush = Frozen(255, 225, 229);
    private static readonly Brush ActiveTextBrush = Frozen(255, 209, 216);
    private static readonly Brush IdleBrush = Frozen(112, 129, 152);
    private static readonly Brush TextBrush = Frozen(240, 244, 250);
    private static readonly Brush ActiveBackground = Frozen(74, 42, 49);
    private static readonly Brush StartBackground = Frozen(22, 67, 63);

    private readonly MainWindow host;
    private readonly ThdRecorder recorder;
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(100) };
    private readonly List<TextBlock> latestLabels = [];
    private bool updatingUnit;
    private int lastRevision = -1;
    private int lastSession = -1;
    private string lastSignature = "";

    internal ThdTrendWindow(MainWindow host, ThdRecorder recorder)
    {
        this.host = host;
        this.recorder = recorder;
        InitializeComponent();
        Width = Math.Min(Width, SystemParameters.WorkArea.Width);
        Height = Math.Min(Height, SystemParameters.WorkArea.Height);

        UnitBox.ItemsSource = Units;
        updatingUnit = true;
        UnitBox.SelectedIndex = host.ThdUnitIndex;
        updatingUnit = false;
        Plot.Unit = host.ThdUnit;
        Plot.Bind(recorder);

        timer.Tick += (_, _) => Refresh();
        Loaded += (_, _) => { Refresh(); timer.Start(); };
        Closing += (_, _) =>
        {
            timer.Stop();
            if (recorder.IsRecording) host.StopThdRecording("趋势窗口已关闭，录制已停止。");
        };
        Closed += (_, _) => timer.Stop();
        Refresh();
    }

    private static Brush Frozen(byte r, byte g, byte b)
    {
        var brush = new SolidColorBrush(Color.FromRgb(r, g, b));
        brush.Freeze();
        return brush;
    }

    private string ChannelSignature() =>
        $"{recorder.SessionId}|{string.Join(",", recorder.Series.Select(s => s.Channel))}|{string.Join(",", recorder.Hidden.OrderBy(x => x))}";

    private void Refresh()
    {
        string unit = host.ThdUnit;
        if (Plot.Unit != unit)
        {
            Plot.Unit = unit;
            Plot.InvalidateVisual();
        }
        if (!updatingUnit && !string.Equals(UnitBox.SelectedItem as string, unit, StringComparison.Ordinal))
        {
            updatingUnit = true;
            int index = Array.IndexOf(Units, unit);
            if (index >= 0) UnitBox.SelectedIndex = index;
            updatingUnit = false;
        }

        if (recorder.SessionId != lastSession || recorder.Revision != lastRevision)
        {
            lastSession = recorder.SessionId;
            lastRevision = recorder.Revision;
            Plot.Refresh();
        }
        string signature = ChannelSignature();
        if (signature != lastSignature) RebuildChannels();
        else UpdateChannelValues();

        bool recording = recorder.IsRecording;
        StateDot.Fill = recording ? ActiveBrush : IdleBrush;
        StateText.Text = recording ? "录制中" : (recorder.HasData ? "已停止" : "未录制");
        StateText.Foreground = recording ? ActiveBrush : (Brush)FindResource("Dim");
        DurationText.Text = ThdFormat.Duration(recorder.Elapsed);
        DurationInfo.Text = DurationText.Text;
        SampleInfo.Text = recorder.SampleCount.ToString("N0", CultureInfo.InvariantCulture);
        VisibleInfo.Text = $"{recorder.VisibleCount} / {recorder.Series.Count}";

        bool canStart = host.CanRecordThd && !host.IsLatencyBusy;
        bool enabled = recording || canStart;
        RecordLabel.Text = recording ? "停止录制" : "开始录制";
        RecordDot.Fill = recording ? ActiveSoftBrush : ActiveBrush;
        RecordLabel.Foreground = recording ? ActiveTextBrush : TextBrush;
        RecordButton.Background = recording ? ActiveBackground : StartBackground;
        RecordButton.IsEnabled = enabled;
        RecordButton.Opacity = enabled ? 1 : 0.45;
        RecordButton.ToolTip = recording ? "停止录制并保留已记录的趋势"
            : enabled ? "开始一段新的 THD+N 录制（会清除上一次曲线）"
            : host.IsLatencyBusy ? "往返延迟测试进行中，暂时无法开始录制"
            : "请先在主窗口选择输入驱动和通道";

        ClearButton.IsEnabled = !recording && recorder.HasData;
        ResetButton.IsEnabled = recorder.HasData;
        ShowAllButton.IsEnabled = HideAllButton.IsEnabled = recorder.Series.Count > 0;
        bool showReason = !recording && recorder.HasData && recorder.StopReason.Length > 0;
        StopReasonText.Visibility = showReason ? Visibility.Visible : Visibility.Collapsed;
        if (showReason) StopReasonText.Text = recorder.StopReason;

        StatusText.Text = recording
            ? "正在录制 THD+N，约每 200 ms 记录一次 · 输入变化或关闭窗口时自动停止"
            : recorder.HasData
                ? (recorder.StopReason.Length > 0 ? recorder.StopReason : "已停止，曲线保留；再次开始录制会清除当前曲线")
                : "点击「开始录制」记录一段时间内的 THD+N 变化";
    }

    private void RebuildChannels()
    {
        lastSignature = ChannelSignature();
        Channels.Children.Clear();
        latestLabels.Clear();
        for (int i = 0; i < recorder.Series.Count; i++)
        {
            var series = recorder.Series[i];
            var brush = Meter.Palette[((series.Row % Meter.Palette.Length) + Meter.Palette.Length) % Meter.Palette.Length];
            var grid = new Grid { Width = 168, Margin = new Thickness(0, 2, 0, 2) };
            grid.ColumnDefinitions.Add(new ColumnDefinition());
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });

            var name = new TextBlock
            {
                Text = $"CH {series.Channel + 1}", Foreground = brush,
                FontWeight = FontWeights.SemiBold, FontSize = 12
            };
            var latest = new TextBlock
            {
                Foreground = TextBrush, FontFamily = new FontFamily("Consolas"), FontSize = 11,
                HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(6, 0, 0, 0)
            };
            Grid.SetColumn(latest, 1);
            latestLabels.Add(latest);
            var subtitle = new TextBlock
            {
                Text = series.Name, Foreground = new SolidColorBrush(Color.FromRgb(162, 177, 198)),
                FontSize = 10, TextTrimming = TextTrimming.CharacterEllipsis, ToolTip = series.Name
            };
            Grid.SetRow(subtitle, 1);
            Grid.SetColumnSpan(subtitle, 2);
            grid.Children.Add(name);
            grid.Children.Add(latest);
            grid.Children.Add(subtitle);

            int channel = series.Channel;
            var check = new CheckBox
            {
                Content = grid, IsChecked = recorder.IsVisible(channel), Foreground = brush,
                Padding = new Thickness(6, 0, 0, 0), VerticalContentAlignment = VerticalAlignment.Center,
                ToolTip = series.Name, Margin = new Thickness(0, 2, 0, 2)
            };
            check.Click += (_, _) =>
            {
                recorder.ToggleVisible(channel);
                lastSignature = ChannelSignature();
                Plot.Refresh();
                Refresh();
            };
            Channels.Children.Add(check);
        }
        UpdateChannelValues();
    }

    private void UpdateChannelValues()
    {
        string unit = host.ThdUnit;
        int count = Math.Min(latestLabels.Count, recorder.Series.Count);
        for (int i = 0; i < count; i++)
            latestLabels[i].Text = ThdFormat.ValueText(recorder.Latest(i), unit);
    }

    private void RecordClick(object sender, RoutedEventArgs e)
    {
        if (recorder.IsRecording)
        {
            host.StopThdRecording();
            Refresh();
            return;
        }
        if (host.IsLatencyBusy)
        {
            StatusText.Text = "往返延迟测试进行中，暂时无法开始录制。";
            return;
        }
        if (!host.StartThdRecording())
        {
            StatusText.Text = "无法开始录制：请先在主窗口选择输入驱动和通道。";
            return;
        }
        Refresh();
    }

    private void ClearClick(object sender, RoutedEventArgs e)
    {
        if (recorder.IsRecording) return;
        recorder.Clear();
        lastSession = recorder.SessionId;
        lastRevision = recorder.Revision;
        RebuildChannels();
        Plot.Refresh();
        Refresh();
    }

    private void UnitChanged(object sender, SelectionChangedEventArgs e)
    {
        if (updatingUnit || UnitBox.SelectedIndex < 0) return;
        host.SetThdUnit(UnitBox.SelectedIndex);
        Plot.Unit = host.ThdUnit;
        Plot.InvalidateVisual();
        UpdateChannelValues();
    }

    private void ResetClick(object sender, RoutedEventArgs e) => Plot.ResetView();

    private void ShowAllClick(object sender, RoutedEventArgs e)
    {
        recorder.ShowAll();
        RebuildChannels();
        Plot.Refresh();
        Refresh();
    }

    private void HideAllClick(object sender, RoutedEventArgs e)
    {
        recorder.HideAll();
        RebuildChannels();
        Plot.Refresh();
        Refresh();
    }
}
