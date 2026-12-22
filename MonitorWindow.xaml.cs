using System.Windows;
using System.Windows.Controls;
using System.Windows.Threading;

namespace APTool;

public partial class MonitorWindow : Window
{
    private readonly bool fft;
    private readonly DispatcherTimer timer = new();
    private readonly HashSet<int> hidden = [];
    private readonly List<TextBlock> peaks = [];
    private Capture[] inputs = [];
    private MonitorData? worker;
    private bool busy, closed, populating;

    public MonitorWindow(bool spectrum)
    {
        fft = spectrum;
        InitializeComponent();
        Interpolation.Visibility = fft ? Visibility.Collapsed : Visibility.Visible;
        FftUnits.Visibility = fft ? Visibility.Visible : Visibility.Collapsed;
        FftUnit.ItemsSource = new[] { "dBFS","Float" };
        FftUnit.SelectedIndex=0;
        Title = fft ? "FFT Spectrum Monitor" : "Scope Monitor";
        IconLabel.Text = fft ? "FFT" : "Scope";
        var screen = SystemParameters.WorkArea;
        Width = Math.Min(Width,screen.Width);
        Height = Math.Min(Height,screen.Height);
        Left = screen.Left+(screen.Width-Width)*(fft ? .78 : .22);
        Top = screen.Top+(screen.Height-Height)*(fft ? .75 : .25);
        LabelA.Text = fft ? "FFT Length" : "时间单位";
        LabelB.Text = fft ? "Window" : "幅度单位";
        LabelC.Text = fft ? "频率轴" : "时间跨度";
        A.ItemsSource = fft ? ["256","512","1K","2K","4K","8K","16K","32K","64K","128K"] : MonitorData.Times;
        B.ItemsSource = fft ? Spectrum.Windows : MonitorData.Units;
        if (fft)
        {
            B.Width = 222;
            B.MaxDropDownHeight = 420;
        }
        C.ItemsSource = fft ? new[] { "20–20k", "对数全频", "线性全频" } :
            MonitorData.Durations.Select(t=>$"{t} ms").ToArray();
        A.SelectedIndex = fft ? 7 : 0;
        B.SelectedIndex = 0;
        C.SelectedIndex = fft ? 0 : Array.IndexOf(MonitorData.Durations,3.0);
        timer.Interval = TimeSpan.FromMilliseconds(fft ? 180 : 90);
        timer.Tick += RefreshFrame;
        Loaded += (_,_) => timer.Start();
        Closed += (_,_) => { closed = true; timer.Stop(); worker = null; inputs = []; };
    }

    internal void Connect(Capture[] selected)
    {
        inputs = selected;
        populating = true;
        Channels.Children.Clear();
        peaks.Clear();
        for (int i = 0; i < inputs.Length; i++)
        {
            int ch = inputs[i].Channel;
            var label=new StackPanel();
            label.Children.Add(new TextBlock { Text=$"CH {ch+1}" });
            var peak=new TextBlock { FontFamily=new System.Windows.Media.FontFamily("Consolas"),FontSize=12,
                Visibility=Visibility.Collapsed, Margin=new Thickness(0,2,0,0) };
            peaks.Add(peak);
            label.Children.Add(peak);
            var check = new CheckBox { Content = label, Tag = ch, IsChecked = !hidden.Contains(ch),
                ToolTip=$"CH {ch+1}   ·   ASIO {inputs[i].Format}",
                Foreground = Meter.Palette[i], VerticalContentAlignment = VerticalAlignment.Center,
                Padding = new Thickness(8,0,0,0), Margin = new Thickness(2,4,0,4) };
            check.Click += (_,_) =>
            {
                if (check.IsChecked == true) hidden.Remove(ch);
                else hidden.Add(ch);
                ResetPlot();
            };
            Channels.Children.Add(check);
        }
        populating = false;
        ResetPlot();
    }

    private void AllClick(object sender,RoutedEventArgs e)
    {
        foreach (CheckBox box in Channels.Children)
        {
            box.IsChecked = sender == ShowAll;
            if (box.IsChecked == true) hidden.Remove((int)box.Tag);
            else hidden.Add((int)box.Tag);
        }
        ResetPlot();
    }

    private void ResetView(object sender,RoutedEventArgs e) => Plot.ResetView();

    private void InterpolationClick(object sender,RoutedEventArgs e)
    {
        Plot.Interpolate = Interpolation.IsChecked == true;
        Plot.InvalidateVisual();
    }

    private void PauseClick(object sender,RoutedEventArgs e)
    {
        Pause.Content = Pause.IsChecked == true ? "继续" : "暂停";
    }

    private bool FloatMode => (fft ? FftUnit : B).SelectedItem is "Float";

    private void SettingsChanged(object sender,SelectionChangedEventArgs e)
    {
        if (sender==FftUnit || (!fft && (sender==A || sender==B)))
        {
            if (!fft && sender==B)
                B.ToolTip=FloatMode ? "线性浮点幅度，1.0 为满量程参考。右侧显示原始采样绝对峰值。" : B.SelectedItem;
            // Relabel the retained data, even when paused or a new frame is in flight.
            UpdateChannelLabels();
            if (Plot.Current is Frame frame) Present(frame);
            return;
        }
        ResetPlot();
    }

    private void UpdateChannelLabels()
    {
        bool show=FloatMode;
        ChannelTitle.Text=show ? (fft ? "通道 · 频谱峰值" : "通道 · 采样峰值") : "输入通道";
        ChannelTitle.ToolTip=show ? (fft ? "所选频率范围内最高谱线的线性幅度" : "当前时间跨度内原始采样值的绝对峰值，不含插值") : null;
        var selected=inputs.Where(c=>!hidden.Contains(c.Channel)).ToArray();
        string format=show && selected.Length>0
            ? "ASIO  "+string.Join(" / ",selected.Select(c=>Pcm.Label(c.Format)).Distinct())+"    ·    " : "";
        Info.Text=format+$"显示 {selected.Length} / {inputs.Length} 路";
        foreach(var label in peaks) label.Visibility=Visibility.Collapsed;
    }

    private void UpdatePeaks(Frame frame)
    {
        if (!FloatMode) return;
        int row=0;
        for(int i=0;i<peaks.Count;i++)
        {
            var label=peaks[i];
            var trace=row<frame.Lines.Length && frame.Lines[row].Index==i ? frame.Lines[row++] : null;
            label.Visibility=trace==null ? Visibility.Collapsed : Visibility.Visible;
            if (trace!=null)
            {
                label.Text=TracePlot.Amplitude(trace.Peak,"Float");
                label.ToolTip=trace.Peak.ToString("G17");
            }
        }
    }

    internal void Present(Frame frame)
    {
        var range=fft ? frame.Range with { YUnit=(string)FftUnit.SelectedItem }
            : frame.Range with { XUnit=(string)A.SelectedItem, YUnit=(string)B.SelectedItem };
        Plot.Update(frame with { Range=range });
        UpdatePeaks(frame);
    }

    private void ResetPlot()
    {
        if (populating || A.SelectedIndex < 0 || B.SelectedIndex < 0 || C.SelectedIndex < 0) return;
        worker = null;
        UpdateChannelLabels();
        int visible = inputs.Count(i=>!hidden.Contains(i.Channel));
        bool approximate = fft && B.SelectedIndex == 0;
        if (fft) B.ToolTip = approximate ? "依据 APx500 4.5 手册第 496 页的频响指标近似实现" : B.SelectedItem;
        StateText.Text = approximate ? "AP-Equiripple（近似）" : "";
        if (visible == 0)
        {
            Plot.Update(null,inputs.Length == 0 ? "请在主窗口选择输入驱动和通道" : "已隐藏全部通道");
            return;
        }
        double rate = inputs[0].Rate;
        worker = new MonitorData(fft,rate,A.SelectedIndex,B.SelectedIndex,C.SelectedIndex);
        StateText.Text = (approximate ? "AP-Equiripple（近似）    ·    " : "") + $"{rate/1000:g} kHz     ·     " + (fft
            ? $"{worker.Size} 点     ·     分辨率 {rate/worker.Size:0.###} Hz"
            : $"{worker.Size} 采样点     ·     首个可见通道上升沿触发");
        Plot.Update(null,$"等待 {worker.Size} 个采样点…");
        Pause.IsChecked = false;
        Pause.Content = "暂停";
    }

    internal async void RefreshFrame(object? sender,EventArgs e)
    {
        var task = worker;
        if (busy || task == null || closed || Pause.IsChecked == true || WindowState == WindowState.Minimized) return;
        var channels = inputs.Select((c,i)=>(Source:c,Index:i)).Where(p=>!hidden.Contains(p.Source.Channel)).ToArray();
        var displayed = Plot.Current;
        busy = true;
        try
        {
            var frame = await Task.Run(()=>task.Read(channels,displayed));
            if (task == worker && frame != null && Pause.IsChecked != true) Present(frame);
        }
        catch (Exception ex)
        {
            if (task == worker) { worker = null; Plot.Update(null,ex.Message); }
        }
        finally { busy = false; }
    }
}
