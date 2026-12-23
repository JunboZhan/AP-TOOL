using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Threading;

namespace APTool;

public partial class MainWindow : Window
{
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromMilliseconds(200) };
    private Session? input, output;
    private bool updating, analyzing;
    private sealed record OutputValues(double Level = -20, double Hz = 1000, double FileGain = -20);
    private readonly Dictionary<int,OutputValues> values = new() { [0] = new() };
    private int edited;
    private enum Parameter { Level, Frequency, Gain }
    private readonly record struct Field(int Channel, Parameter Parameter);
    private const double RowHeight = 30;
    private static readonly double[] FrequencyPoints =
    [
        20,25,31.5,40,50,63,80,100,125,160,200,250,315,400,500,630,800,
        1000,1250,1600,2000,2500,3150,4000,5000,6300,8000,10000,12500,16000,20000
    ];
    private double wheelRemainder;
    private TextBox? wheelTarget;
    private bool Linked => Sync.IsChecked == true && OutChannel.Selected.Length > 1;
    private double db => signal == Signal.File ? values[edited].FileGain : values[edited].Level;
    private double hz => values[edited].Hz;
    private const string Placeholder = "请选择 ASIO 驱动";
    private double MaxHz => Math.Min(20000, (output?.Rate ?? 48000)/2 - 20);
    private string driverError = "";

    public MainWindow()
    {
        InitializeComponent();
        Mode.ItemsSource = new[] { "正弦波", "方波", "噪声", "恒定值 (十六进制)", "加载音频文件" };
        Mode.SelectedIndex = 0;
        thdRecorder.StateChanged += UpdateThdButton;
        Height = Math.Min(Height,SystemParameters.WorkArea.Height);
        Width = Math.Min(Width,SystemParameters.WorkArea.Width);
        LevelPage.IsChecked = true;
        ClearMeters();
        Scan();
        timer.Tick += Tick;
        timer.Start();
        Closing += (_,e) =>
        {
            if (latency?.Busy==true)
            {
                e.Cancel=true;
                latency.StopThenClose(Close);
                return;
            }
            recorder?.Close();
            e.Cancel = recorder != null;
            if (e.Cancel) recorder?.Activate();
        };
        Closed += (_,_) =>
        {
            timer.Stop();
            if (thdRecorder.IsRecording) thdRecorder.Stop("主窗口已关闭，录制已停止。");
            thdTrend?.Close();
            latency?.Close();
            scope?.Close();
            fft?.Close();
            if (output != input) output?.Dispose();
            input?.Dispose();
            input = output = null;
        };
    }

    private void Refresh(object sender, RoutedEventArgs e)
    {
        if(updating)return;
        foreach(var p in pending.Values)p.Due=0;
        Scan();
    }

    private void Scan()
    {
        updating = true;
        try
        {
            var drivers = Session.Drivers();
            Count.Text = $"已识别 {drivers.Length} 个 ASIO 驱动";
            InDriver.ItemsSource = OutDriver.ItemsSource = new[] { Placeholder }.Concat(drivers)
                .Concat(pending.Keys).Concat(new[]{input?.Name,output?.Name}.OfType<string>()).Distinct().ToArray();
            InDriver.SelectedItem = input?.Name ?? Waiting(true)?.Name ?? Placeholder;
            OutDriver.SelectedItem = output?.Name ?? Waiting(false)?.Name ?? Placeholder;
            if (InDriver.SelectedIndex < 0) Disconnect(true);
            if (OutDriver.SelectedIndex < 0) Disconnect(false);
            ShowChannels(true);
            ShowChannels(false);
            driverError = drivers.Length == 0 ? "未找到 ASIO 驱动，请安装 64 位驱动后刷新。" : "";
            Message();
        }
        catch (Exception ex) { Message(ex.Message); }
        finally { updating = false; }
    }

    private void Disconnect(bool read)
    {
        CancelRoute(read);
        if (read)
        {
            StopThdRecording("输入设备已断开，录制已停止。");
            recorder?.Connect(null,[]);
            if (input != null) input.Input = null;
            if (input != output) input?.Dispose();
            input = null;
            InDriver.SelectedIndex = 0;
            ClearMeters();
        }
        else
        {
            if (output != null) output.Output = null;
            if (output != input) output?.Dispose();
            output = null;
            Power.IsChecked = false;
            OutDriver.SelectedIndex = 0;
        }
    }

    private void DriverChanged(object sender, SelectionChangedEventArgs e)
    {
        if (updating) return;
        updating = true;
        bool read = sender == InDriver;
        string name = (string)((ComboBox)sender).SelectedItem;
        bool wasOn = Power.IsChecked == true && Waiting(false)==null;
        driverError = "";
        try
        {
            Disconnect(read);
            if (name != Placeholder && name != null)
            {
                if(pending.TryGetValue(name,out var request))
                {
                    JoinRecovery(request,read);
                }
                else
                {
                    Session? other = read ? output : input;
                    Session device = other?.Name == name ? other :
                        latencyOnly.Remove(name,out var held) ? held : new(name);
                    if (read) input = device;
                    else output = device;
                    if ((read ? device.Inputs : device.Outputs).Length == 0)
                        throw new InvalidOperationException(read ? "没有输入通道" : "没有输出通道");
                    ((ComboBox)sender).SelectedItem = name;
                    if (!read) Power.IsChecked = wasOn;
                }
            }
        }
        catch (Exception ex)
        {
            bool retry=(read ? input : output)==null && name!=Placeholder && !string.IsNullOrEmpty(name);
            Disconnect(read);
            if(retry)
            {
                var request=pending[name]=new(name,0);
                request.Failed(ex,Environment.TickCount64);
                JoinRecovery(request,read);
            }
            else driverError = $"无法打开 {name}。 {ex.Message}";
        }
        finally
        {
            ShowChannels(read);
            updating = false;
        }
        Route(read);
        latency?.SyncDriver(read ? input : output);
    }

    private void ShowChannels(bool read, int[]? restore = null)
    {
        var device = read ? input : output;
        var box = read ? InChannel : OutChannel;
        if(Waiting(read)!=null)box.IsEnabled=false;
        else box.Configure(read ? device?.Inputs : device?.Outputs,restore);
        var rate = read ? InRate : OutRate;
        var buffer = read ? InBuffer : OutBuffer;
        var panel = read ? InPanel : OutPanel;
        panel.IsEnabled = device != null;
        panel.Opacity = panel.IsEnabled ? 1 : .45;
        rate.ItemsSource = device?.Rates.Select(n => $"{n} Hz").ToArray() ?? ["—"];
        buffer.ItemsSource = device?.Sizes.Select(n => $"{n} 帧").ToArray() ?? ["—"];
        rate.SelectedIndex = device == null ? 0 : Array.IndexOf(device.Rates,(int)Math.Round(device.Rate));
        buffer.SelectedIndex = device == null ? 0 : Array.IndexOf(device.Sizes,device.Frames);
        rate.IsEnabled = rate.Items.Count > 1;
        buffer.IsEnabled = buffer.Items.Count > 1;
    }

    private void PanelClick(object sender,RoutedEventArgs e) =>
        Reopen(sender == InPanel ? input : output,null,null,true);

    private void SettingChanged(object sender,SelectionChangedEventArgs e)
    {
        if (updating || sender is not ComboBox box || box.SelectedIndex < 0) return;
        var device = sender == InRate || sender == InBuffer ? input : output;
        if (device == null) return;
        bool changeRate = sender == InRate || sender == OutRate;
        int rate = changeRate ? device.Rates[box.SelectedIndex] : (int)Math.Round(device.Rate);
        int frames = changeRate ? device.Frames : device.Sizes[box.SelectedIndex];
        if (rate != device.Rate || frames != device.Frames) Reopen(device,rate,frames,false);
    }

    // Stop and rebuild only the affected driver. A duplex session owns both sets of controls.
    private void Reopen(Session? device, int? rate, int? frames, bool panel)
    {
        if (updating || device == null) return;
        bool read = device == input, write = device == output;
        int[] selectedIn = InChannel.Selected, selectedOut = OutChannel.Selected;
        if (read) StopThdRecording("输入通道或设置已变更，录制已停止。");
        updating = true;
        driverError = "";
        Session? next = null;
        try
        {
            if (read) recorder?.Connect(null,[]);
            device.Dispose();
            try { next = new Session(device.Name,rate,frames,panel); }
            catch (Exception change)
            {
                driverError = $"设置失败，已恢复原配置。 {change.Message}";
                next = new Session(device.Name,(int)Math.Round(device.Rate),device.Frames);
            }
        }
        catch (Exception ex)
        {
            QueueRecovery(device,false);
            pending[device.Name].Error=ex.Message;
            Message();
        }
        finally
        {
            if (read && next!=null)
            {
                input = next;
                ShowChannels(true,selectedIn);
                Route(true);
            }
            if (write && next!=null)
            {
                output = next;
                ShowChannels(false,selectedOut);
                Route(false);
            }
            updating = false;
        }
        latency?.SyncDriver(next);
    }

    private void ChannelChanged(object sender, EventArgs e)
    {
        if (!updating) Route(sender == InChannel);
    }

    private void Route(bool read)
    {
        if (read)
        {
            StopThdRecording("输入通道或设置已变更，录制已停止。");
            ClearMeters();
            recorder?.Connect(input?.Recorder,InChannel.Selected);
            if (input != null)
            {
                var device = input;
                var previous = device.Input ?? [];
                var selected = InChannel.Selected;
                device.Input = selected.Select(c => previous.FirstOrDefault(p=>p.Channel == c)
                    ?? new Capture(c,device.Rate,device.InputFormats[c])).ToArray();
                Chart.Configure(selected,device.Input.Any(c=>Pcm.Floating(c.Format)));
                scope?.Connect(device.Input);
                fft?.Connect(device.Input);
                var formats=device.Input.Select(c=>Pcm.Label(c.Format)).Distinct().ToArray();
                SourceName.Text = $"{device.Name}   /   {selected.Length} 路"+
                    (formats.Length==0 ? "" : "   /   "+string.Join(" · ",formats));
                SourceName.ToolTip=string.Join(Environment.NewLine,device.Input.Select(c=>
                    $"{device.Inputs[c.Channel]}   ·   ASIO {c.Format}"));
            }
        }
        else
        {
            if (output == null || OutChannel.Selected.Length == 0) Power.IsChecked = false;
            ConfigureEditor();
            ApplyTone();
        }
        Message();
    }

    private void ConfigureEditor()
    {
        var selected = OutChannel.Selected;
        bool constant = signal == Signal.Constant;
        bool file = signal == Signal.File;
        bool frequency = signal is Signal.Sine or Signal.Square;
        if (selected.Length < 2) Sync.IsChecked = false;
        Sync.Visibility = selected.Length > 1 && !constant ? Visibility.Visible : Visibility.Collapsed;
        CodeBox.Visibility = constant ? Visibility.Visible : Visibility.Collapsed;
        EditorBar.Visibility = constant ? Visibility.Collapsed : Visibility.Visible;
        FileBox.Visibility = file ? Visibility.Visible : Visibility.Collapsed;
        LevelLabel.Text = file ? "增益 (dB)" : "电平 (dBFS)";
        FrequencyLabel.Visibility = frequency ? Visibility.Visible : Visibility.Collapsed;
        int[] visible = selected.Length == 0 ? [edited] : Linked ? [selected[0]] : selected;
        EditorRow.MinHeight = file ? 93 : 65;
        var initial = values[edited];
        foreach (int c in selected)
        {
            values.TryAdd(c,values.GetValueOrDefault(selected[0],initial));
            if (values[c].Hz > MaxHz)
            {
                values[c] = values[c] with { Hz = MaxHz };
                Power.IsChecked = false;
                driverError = $"已按采样率限制为 {MaxHz} Hz，请重新开启输出。";
            }
        }
        if (Linked || !visible.Contains(edited)) edited = visible[0];
        Sync.Content = $"同步 CH{visible[0]+1}";
        CopyLinked();
        wheelRemainder = 0;
        wheelTarget = null;
        OutputRows.Children.Clear();
        if (constant) return;
        foreach (int channel in visible)
        {
            var row = new Grid { Height = RowHeight, Background = Brushes.Transparent };
            row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(57) });
            row.ColumnDefinitions.Add(new ColumnDefinition());
            if (frequency) row.ColumnDefinitions.Add(new ColumnDefinition());
            row.Children.Add(new TextBlock
            {
                Text = selected.Length == 0 ? "默认" : $"CH {channel+1}",
                ToolTip = "滚轮浏览其他通道",
                VerticalAlignment = VerticalAlignment.Center,
                Foreground = (Brush)FindResource(Linked ? "Aqua" : "Dim"), FontSize = 13
            });
            AddField(row,1,new Field(channel,file ? Parameter.Gain : Parameter.Level));
            if (frequency) AddField(row,2,new Field(channel,Parameter.Frequency));
            OutputRows.Children.Add(row);
        }
        OutputScroll.ScrollToTop();
    }

    private double ValueOf(Field field)
    {
        var settings = values[field.Channel];
        return field.Parameter switch
        {
            Parameter.Frequency => settings.Hz,
            Parameter.Gain => settings.FileGain,
            _ => settings.Level
        };
    }

    private void AddField(Grid row,int column,Field field)
    {
        bool frequency = field.Parameter == Parameter.Frequency;
        var box = new TextBox
        {
            Tag = field, Text = Format(ValueOf(field)), FontSize = 15, Padding = new Thickness(5,0,0,0),
            ToolTip = (frequency ? "滚轮按频点切换，上下键微调 1 Hz" : "滚轮每格 1 dB")
                + "。Shift + 滚轮细调，Alt + 滚轮浏览通道。"
        };
        var cell = new DockPanel();
        foreach (int direction in new[] { 1,-1 })
        {
            int step = direction*(frequency ? 10 : 1);
            var button = new Button { Style = (Style)FindResource("Step"),
                Content = direction > 0 ? "+" : "−", Focusable = false,
                ToolTip = $"{step:+0;-0} {(frequency ? "Hz" : "dB")}" };
            button.Click += (_,_) => Adjust(box,step);
            DockPanel.SetDock(button,Dock.Right);
            cell.Children.Add(button);
        }
        cell.Children.Add(box);
        var border = new Border
        {
            Child = cell, CornerRadius = new CornerRadius(4), Background = new SolidColorBrush(Color.FromRgb(17,25,36)),
            BorderBrush = new SolidColorBrush(Color.FromRgb(56,70,91)), BorderThickness = new Thickness(1),
            Margin = new Thickness(column == 2 ? 5 : 0,1,0,2)
        };
        box.GotKeyboardFocus += (_,_) => border.BorderBrush = (Brush)FindResource("Aqua");
        box.LostKeyboardFocus += (_,_) => border.BorderBrush = new SolidColorBrush(Color.FromRgb(56,70,91));
        Grid.SetColumn(border,column);
        row.Children.Add(border);
    }

    private void CopyLinked()
    {
        if (!Linked) return;
        int[] selected = OutChannel.Selected;
        foreach (int c in selected) values[c] = values[selected[0]];
    }

    private void SyncClick(object sender,RoutedEventArgs e)
    {
        ConfigureEditor();
        ApplyTone();
        Message();
    }

    private Signal signal;
    private Clip? clip;
    private int code;
    private MonitorWindow? scope, fft;
    private RecordingWindow? recorder;

    private void OpenRecorder(object sender,RoutedEventArgs e)
    {
        if (recorder!=null)
        {
            if (recorder.WindowState==WindowState.Minimized) recorder.WindowState=WindowState.Normal;
            recorder.Activate();
            return;
        }
        recorder=new RecordingWindow { Owner=this };
        recorder.Connect(input?.Recorder,InChannel.Selected);
        recorder.RecordingChanged+=active=>RecorderLabel.Text=active ? "录制中" : "录制";
        recorder.Closed+=(_,_)=>recorder=null;
        recorder.Show();
    }

    private void MonitorClick(object sender, RoutedEventArgs e)
    {
        bool spectrum = sender == FftSwitch;
        var toggle = spectrum ? FftSwitch : ScopeSwitch;
        var current = spectrum ? fft : scope;
        if (current != null) { current.Close(); return; }
        var monitor = new MonitorWindow(spectrum) { Owner = this };
        if (spectrum) fft = monitor; else scope = monitor;
        monitor.Closed += (_,_) =>
        {
            toggle.IsChecked = false;
            if (spectrum) fft = null; else scope = null;
        };
        monitor.Connect(input?.Input ?? []);
        monitor.Show();
    }

    private string OutputDescription() => (OutChannel.Selected.Length > 1 && signal != Signal.Constant
        ? Linked ? "同步输出  " : $"CH {edited+1}   " : "") + (signal switch
    {
        Signal.Constant => $"恒定值   0x{code:X8}",
        Signal.Noise => $"白噪声   {db} dBFS",
        Signal.File => $"循环播放   {clip?.Name}   {db} dB",
        _ => $"{Mode.SelectedItem}   {hz} Hz   {db} dBFS"
    });

    private void ModeChanged(object sender,SelectionChangedEventArgs e)
    {
        signal = (Signal)Mode.SelectedIndex;
        ConfigureEditor();
        if (signal == Signal.File && clip == null) Power.IsChecked = false;
        ApplyTone();
        Message();
    }

    private async void BrowseClick(object sender,RoutedEventArgs e)
    {
        var dialog = new Microsoft.Win32.OpenFileDialog
        {
            Title = "加载音频文件",
            Filter = "音频文件|*.wav;*.aif;*.aiff;*.flac;*.mp3;*.m4a;*.aac;*.wma|所有文件|*.*"
        };
        if (dialog.ShowDialog(this) != true) return;
        Browse.IsEnabled = false;
        ClipTitle.Text = "正在解码…";
        try
        {
            string file = dialog.FileName;
            clip = await Task.Run(() => APTool.Clip.Load(file));
            ClipTitle.ToolTip = $"{clip.Name}   ·   {clip.Rate} Hz   ·   {clip.Channels} 声道   ·   循环播放";
            ApplyTone();
            Message();
        }
        catch (Exception error) { Message($"加载失败，未替换原文件。 {error.Message}"); }
        finally
        {
            ClipTitle.Text = clip?.Name ?? "未加载音频";
            Browse.IsEnabled = true;
        }
    }

    private void ApplyTone()
    {
        if (output != null) output.Output = CreateTone(Power.IsChecked == true);
    }

    internal Tone? CreateTone(bool enabled)
    {
        int[] channels = OutChannel.Selected;
        if (channels.Length == 0) return null;
        var independent = Linked || channels.Length == 1 ? null : channels.Select(c =>
        {
            var v = values[c];
            return new ChannelTone(v.Hz,signal == Signal.File ? v.FileGain : v.Level);
        }).ToArray();
        return new(channels,hz,db,enabled,signal,code,clip,independent);
    }

    private void PowerClick(object sender, RoutedEventArgs e)
    {
        if(Waiting(false)!=null)
        {
            Power.IsChecked=false;
            Message();
            return;
        }
        if (output == null || OutChannel.Selected.Length == 0)
        {
            Power.IsChecked = false;
            Message("请先选择输出驱动和通道。");
            return;
        }
        if (signal == Signal.File && clip == null)
        {
            Power.IsChecked = false;
            Message("请先加载音频文件。");
            return;
        }
        if (Power.IsChecked == true) driverError = "";
        ApplyTone();
        Message();
    }

    private static string Format(double value) => value.ToString("0.###", CultureInfo.InvariantCulture);

    private void NumberKey(object sender, KeyEventArgs e)
    {
        var box = (TextBox)sender;
        if (box == Hex)
        {
            if (e.Key == Key.Escape) Hex.Text = code.ToString("X8");
            if (e.Key == Key.Return) { Commit(Hex); Hex.SelectAll(); e.Handled = true; }
            return;
        }
        if (e.Key == Key.Escape) box.Text = Format(ValueOf((Field)box.Tag));
        else if (e.Key is Key.Return or Key.Up or Key.Down)
        {
            if (e.Key == Key.Return) Commit(box);
            else Adjust(box, e.Key == Key.Up ? 1 : -1);
            box.SelectAll();
        }
        else return;
        e.Handled = true;
    }

    private void CommitNumber(object sender, KeyboardFocusChangedEventArgs e) => Commit((TextBox)sender);

    private bool Commit(TextBox box)
    {
        if (box == Hex)
        {
            var text = Hex.Text.Trim();
            if (text.StartsWith("0x",StringComparison.OrdinalIgnoreCase)) text = text[2..];
            if (text.Length is < 1 or > 8 || !int.TryParse(text,NumberStyles.AllowHexSpecifier,CultureInfo.InvariantCulture,out int next))
            {
                Hex.Text = code.ToString("X8");
                Message("请输入 1 至 8 位十六进制数，已恢复原值。");
                return false;
            }
            code = next;
            Hex.Text = code.ToString("X8");
            ApplyTone();
            Message();
            return true;
        }
        if (!box.IsDescendantOf(OutputRows)) return false;
        var field = (Field)box.Tag;
        if (!TryValue(box,field,out double value)) return false;
        StoreValue(box,field,value);
        return true;
    }

    private bool TryValue(TextBox box,Field field,out double value)
    {
        bool frequency = field.Parameter == Parameter.Frequency;
        if (double.TryParse(box.Text.Trim().Replace(',', '.'),NumberStyles.Float,CultureInfo.InvariantCulture,out value)
            && double.IsFinite(value) && (frequency ? value >= 20 && value <= MaxHz : value is >= -120 and <= 0))
            return true;
        box.Text = Format(ValueOf(field));
        Message(frequency ? $"频率范围为 20 至 {MaxHz} Hz，已恢复原值。" : "有效范围为 −120 至 0 dB，已恢复原值。");
        return false;
    }

    private void StoreValue(TextBox box, Field field, double v)
    {
        double value = Math.Round(v,3)+0.0;
        edited = field.Channel;
        var current = values[edited];
        values[edited] = field.Parameter switch
        {
            Parameter.Frequency => current with { Hz = value },
            Parameter.Gain => current with { FileGain = value },
            _ => current with { Level = value }
        };
        CopyLinked();
        box.Text = Format(value);
        ApplyTone();
        Message();
    }

    private void ScrollChannels(object sender,MouseWheelEventArgs e)
    {
        var target = e.OriginalSource as DependencyObject;
        while (target is Visual && target is not TextBox && target != OutputScroll)
            target = VisualTreeHelper.GetParent(target);
        if (target is TextBox box && !Keyboard.Modifiers.HasFlag(ModifierKeys.Alt))
            WheelAdjust(box,e.Delta,Keyboard.Modifiers.HasFlag(ModifierKeys.Shift));
        else
        {
            double distance = OutputScroll.ViewportHeight >= 3*RowHeight ? 2*RowHeight : RowHeight;
            OutputScroll.ScrollToVerticalOffset(OutputScroll.VerticalOffset-e.Delta/120.0*distance);
        }
        e.Handled = true;
    }

    internal static double ScrollFrequency(double current,int steps,double maximum)
    {
        if (steps == 0) return current;
        int index = Array.BinarySearch(FrequencyPoints,current);
        // An off-grid value belongs between two points. Count the first point
        // in the requested direction as the first wheel detent.
        int next = index >= 0 ? index + steps : (~index) + steps - (steps > 0 ? 1 : 0);
        int last = Array.FindLastIndex(FrequencyPoints,f=>f<=maximum);
        if (steps > 0 && current >= FrequencyPoints[last]) return current;
        return FrequencyPoints[Math.Clamp(next,0,last)];
    }

    internal void WheelAdjust(TextBox box,int delta,bool fine)
    {
        if (wheelTarget != box) { wheelTarget = box; wheelRemainder = 0; }
        wheelRemainder += delta/120.0;
        int steps = (int)wheelRemainder;
        if (steps == 0) return;
        wheelRemainder -= steps;
        Adjust(box,steps*(fine ? .1 : 1),!fine);
    }

    private void Adjust(TextBox box, double step, bool useCurve = false)
    {
        var field = (Field)box.Tag;
        if (!TryValue(box,field,out double current)) return;
        double value = field.Parameter != Parameter.Frequency ? Math.Clamp(current+step,-120,0)
            : useCurve ? ScrollFrequency(current,(int)step,MaxHz) : Math.Clamp(current+step,20,MaxHz);
        StoreValue(box,field,value);
    }

    private void Message(string error = "")
    {
        if (error.Length==0 && pending.Count>0)error=RecoveryStatus();
        if (error.Length == 0) error = driverError;
        bool active = input?.Input is { Length: > 0 } || Power.IsChecked == true;
        Light.Fill = error.Length > 0 ? Brushes.Orange : (Brush)FindResource(active ? "Aqua" : "Dim");
        var text = (input?.Input is not { Length: > 0 } ? "选择输入驱动和通道即可开始测量" : "正在测量   ·   全带宽，去直流") +
            (Power.IsChecked == true ? $"     |     {OutputDescription()}" : "     |     信号输出已关闭");
        if (thdRecorder.IsRecording) text += "     |     THD+N 录制中";
        Status.Text = error.Length > 0 ? error : text;
        Status.Foreground = error.Length > 0 ? Brushes.Orange : (Brush)FindResource("Dim");
        UpdateThdButton();
    }

    private void ClearMeters()
    {
        lastResults = null;
        scope?.Connect([]);
        fft?.Connect([]);
        Chart.Configure([]);
        SourceName.Text = "等待输入";
        SourceName.ToolTip = null;
    }

    private int thdUnit;
    private void PageChanged(object sender,RoutedEventArgs e)
    {
        bool thd = sender == ThdPage, level = sender == LevelPage;
        MetricName.Text = thd ? "失真加噪声   ·   THD+N" : level ? "输入电平   ·   RMS" : "基波频率   ·   Hz";
        Unit.ItemsSource = thd ? new[] {"%","ppm","dB"} : new[] { level ? "dBFS" : "Hz" };
        Unit.SelectedIndex = thd ? thdUnit : 0;
        Unit.IsEnabled = thd;
        if (ThdRecord != null && ThdTrendButton != null)
            ThdRecord.Visibility = ThdTrendButton.Visibility = thd ? Visibility.Visible : Visibility.Collapsed;
        UpdateThdButton();
    }

    private void UnitChanged(object sender,SelectionChangedEventArgs e)
    {
        if (Unit.SelectedItem is not string unit) return;
        if (Unit.Items.Count == 3) thdUnit = Unit.SelectedIndex;
        Chart.Display(unit);
    }

    private async void Tick(object? sender, EventArgs e)
    {
        if (thdRecorder.IsRecording &&
            (input?.Input is not { Length: > 0 } || !thdRecorder.ChannelIDs.SequenceEqual(InChannel.Selected)))
            StopThdRecording("输入通道或设置已变更，录制已停止。");
        UpdateThdButton();
        if (updating || analyzing) return;
        CheckDrivers();
        var captures = input?.Input;
        if (captures == null || captures.Length == 0) return;
        bool levelOnly = LevelPage.IsChecked == true && !thdRecorder.IsRecording;
        analyzing = true;
        try
        {
            var results = new Reading?[captures.Length];
            await Task.Run(() => Parallel.For(0,captures.Length,
                new ParallelOptions { MaxDegreeOfParallelism = Math.Clamp(Environment.ProcessorCount-1,1,6) },
                i => results[i] = captures[i].Read(levelOnly)));
            if (input?.Input == captures && (!levelOnly || LevelPage.IsChecked == true))
            {
                lastResults = results;
                Chart.Set(results);
                if (thdRecorder.IsRecording) FeedThdRecorder(results);
            }
        }
        catch (Exception ex) { Message(ex.Message); }
        finally { analyzing = false; }
    }
}
