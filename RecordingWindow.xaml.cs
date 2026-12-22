using System.ComponentModel;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;

namespace APTool;

public partial class RecordingWindow : Window
{
    private readonly DispatcherTimer timer=new() { Interval=TimeSpan.FromMilliseconds(80) };
    private RecordingInput? source;
    private Recording? take;
    private CancellationTokenSource? export;
    private CancellationTokenSource? importing;
    private bool running, stopping, saving, unsaved, custom, moving;
    private string stopReason="";
    internal event Action<bool>? RecordingChanged;

    public RecordingWindow()
    {
        InitializeComponent();
        Width=Math.Min(Width,SystemParameters.WorkArea.Width);
        Height=Math.Min(Height,SystemParameters.WorkArea.Height);
        Tracks.Changed+=(_,_)=> { custom=true; UpdateControls(); };
        Plot.ViewChanged+=ViewChanged;
        TimeUnit.ItemsSource=MonitorData.Times.Prepend(RecordingPlot.AutoTime).ToArray();
        AmplitudeUnit.ItemsSource=MonitorData.Units;
        TimeUnit.SelectedIndex=AmplitudeUnit.SelectedIndex=0;
        timer.Tick+=(_,_)=>Refresh();
        Closing+=ConfirmClose;
        Closed+=(_,_)=> { timer.Stop(); Detach(); take?.Dispose(); };
        Connect(null,[]);
    }

    internal void Connect(RecordingInput? input,int[] selected)
    {
        if (!ReferenceEquals(input,source))
        {
            if (running && !stopping) Stop("输入设备或设置已更改，录制已停止。");
            custom=false;
            source=input;
        }
        if (!custom && (!running || stopping))
            Tracks.Configure(input?.Names,selected.Length==0 ? [0] : selected);
        UpdateControls();
    }

    private void UpdateControls()
    {
        bool ready=source!=null && Tracks.Selected.Length>0;
        bool wave=!running && take?.Frames>0;
        bool loading=importing!=null;
        Tracks.IsEnabled=!running && !saving && !loading && source!=null;
        Tracks.ToolTip=source==null ? "请在主窗口选择输入驱动" :
            source.Name+Environment.NewLine+string.Join(Environment.NewLine,Tracks.Selected.Select(i=>source.Names[i]));
        ImportFile.IsEnabled=!running && !saving;
        ImportFile.Content=loading ? "取消导入" : "导入文件";
        Save.IsEnabled=wave && !loading;
        Save.Content=saving ? "取消" : "保存";
        ExportFormat.IsEnabled=!saving && !loading;
        ChannelPanel.Visibility=wave ? Visibility.Visible : Visibility.Collapsed;
        Reset.IsEnabled=ResetY.IsEnabled=wave;
        Record.IsEnabled=!saving && !loading && !stopping && (running || ready);
        RecordLabel.Text=stopping ? "正在停止" : running ? "停止录制" : "开始录制";
        RecordIcon.CornerRadius=new CornerRadius(running ? 1 : 6);
        Prompt.Visibility=wave ? Visibility.Collapsed : Visibility.Visible;
        WaveIcon.Stroke=running ? Brushes.LightCoral : Brushes.SlateGray;
        PromptTitle.Text=loading ? "正在导入" : running ? (stopping ? "正在整理波形" : "正在录制") : ready ? "准备录制" : "录制或导入文件";
        Hint.Text=loading ? "正在读取采样数据并生成波形" : running ? "停止后可查看叠加波形并保存 WAV 或 CSV" :
            ready ? "点击「开始录制」，或拖入 WAV / CSV 文件" : "可直接拖入 WAV / CSV 文件，录制前请在主窗口选择输入驱动";
        if (take!=null && (wave || running))
        {
            Summary.Text=(take.Imported ? "已导入    ·    " : wave ? "已录制    ·    " : "")+$"{take.Device}    /    {take.Rate:N0} Hz    /    {take.Count} 路    ·    CH {string.Join(", ",take.Channels.Select(c=>c+1))}";
            Summary.ToolTip=Summary.Text;
        }
        else
        {
            Summary.Text=source==null ? "未连接输入设备" : $"{source.Name}    /    {source.Rate:N0} Hz    /    已选 {Tracks.Selected.Length} 路";
            Summary.ToolTip=Summary.Text;
            Details.Text="WAV    ·    CSV";
            if (!loading) Status.Text="可独立选择最多 16 路输入通道";
        }
    }

    private bool Discard(string action) => MessageBox.Show(this,
        $"当前录音尚未保存。确定要丢弃录音并{action}吗？","多通道录制",
        MessageBoxButton.YesNo,MessageBoxImage.Warning,MessageBoxResult.No)==MessageBoxResult.Yes;

    private void RecordClick(object sender,RoutedEventArgs e)
    {
        if (running) { Stop(""); return; }
        if (unsaved && !Discard("开始新录制")) return;
        if (source==null || Tracks.Selected.Length==0 || saving) return;
        Recording next;
        try { next=new Recording(source,Tracks.Selected); }
        catch (Exception ex) { Status.Text="无法开始录制。"+ex.Message; return; }
        Plot.ShowTake(null);
        take?.Dispose();
        take=next;
        source.Active=next;
        running=true;
        unsaved=false;
        stopReason="";
        Status.Text="录制中    ·    关闭信号输出不会中断录制";
        UpdateControls();
        Refresh();
        timer.Start();
        RecordingChanged?.Invoke(true);
    }

    private void Detach()
    {
        if (source!=null && source.Active==take) source.Active=null;
        take?.Stop();
    }

    private void Stop(string reason)
    {
        stopping=true;
        stopReason=reason;
        Detach();
        UpdateControls();
    }

    private void UpdateDuration(Recording audio)
    {
        var time=TimeSpan.FromSeconds(audio.Seconds);
        Duration.Text=$"{(int)time.TotalHours:00}:{time.Minutes:00}:{time.Seconds:00}.{time.Milliseconds:000}";
        Details.Text=$"{audio.Bytes/1048576.0:N2} MiB    ·    {audio.SampleFormat}";
    }

    internal void Refresh()
    {
        if (take==null || !running) return;
        UpdateDuration(take);
        if (!take.Finished.IsCompleted) return;
        timer.Stop();
        if (!stopping && take.Warning==null) stopReason="输入流已停止。";
        Detach();
        running=stopping=false;
        unsaved=take.Frames>0;
        UpdateControls();
        if (unsaved)
        {
            Plot.ShowTake(take);
            PopulateChannels(take);
        }
        Status.Text=take.Warning ?? (stopReason.Length>0 ? stopReason :
            unsaved ? "未保存    ·    双击自动适配周期，滚轮缩放 X/Y，Ctrl 仅 Y，Shift 仅 X，左键拖动平移" : "未收到输入数据，请检查连接。");
        RecordingChanged?.Invoke(false);
    }

    private void PopulateChannels(Recording audio)
    {
        Channels.Children.Clear();
        for (int c=0;c<audio.Count;c++)
        {
            double peak=audio.Maximum[c];
            var row=new Grid { Width=116 };
            row.Children.Add(new TextBlock { Text=$"CH {audio.Channels[c]+1}", Foreground=Meter.Palette[c] });
            row.Children.Add(new TextBlock { Text=peak>0 ? $"{20*Math.Log10(peak):0.0} dBFS" : "−∞ dBFS",
                FontSize=11, Foreground=(Brush)FindResource("Dim"), HorizontalAlignment=HorizontalAlignment.Right,
                VerticalAlignment=VerticalAlignment.Center });
            var check=new CheckBox { IsChecked=true, Content=row, Margin=new Thickness(1,5,0,5),
                VerticalContentAlignment=VerticalAlignment.Center, Padding=new Thickness(6,0,0,0),
                ToolTip=$"CH {audio.Channels[c]+1} 采样峰值，取消勾选仅隐藏波形" };
            check.Click+=(_,_)=>ApplyVisibility();
            Channels.Children.Add(check);
        }
        ChannelScroll.ScrollToTop();
        ApplyVisibility();
    }

    private void AllClick(object sender,RoutedEventArgs e)
    {
        foreach (CheckBox box in Channels.Children) box.IsChecked=sender==ShowAll;
        ApplyVisibility();
    }

    private void ApplyVisibility()
    {
        var visible=Channels.Children.Cast<CheckBox>().Select(b=>b.IsChecked==true).ToArray();
        VisibleCount.Text=$"{visible.Count(x=>x)} / {visible.Length}";
        Plot.SetVisible(visible);
    }

    private async void ImportClick(object sender,RoutedEventArgs e)
    {
        if (importing!=null) { importing.Cancel(); return; }
        var picker=new OpenFileDialog
        {
            Title="导入录音文件",
            Filter="录音文件 (*.wav;*.csv)|*.wav;*.csv|WAV 音频 (*.wav)|*.wav|AP Tool 表格 (*.csv)|*.csv"
        };
        if (picker.ShowDialog(this)==true) await ImportFromAsync(picker.FileName);
    }

    private string? DroppedFile(DragEventArgs e)
    {
        if (running || saving || importing!=null || e.Data.GetData(DataFormats.FileDrop) is not string[] {Length:1} paths)
            return null;
        return System.IO.Path.GetExtension(paths[0]).ToLowerInvariant() is ".wav" or ".csv" ? paths[0] : null;
    }

    private void FileDragOver(object sender,DragEventArgs e)
    {
        e.Effects=DroppedFile(e)==null ? DragDropEffects.None : DragDropEffects.Copy;
        e.Handled=true;
    }

    private async void FileDrop(object sender,DragEventArgs e)
    {
        e.Handled=true;
        if (DroppedFile(e) is string path) await ImportFromAsync(path);
    }

    internal async Task ImportFromAsync(string path)
    {
        if (running || saving || importing!=null) return;
        using var cancel=importing=new CancellationTokenSource();
        var progress=new Progress<int>(p=>
        {
            if (importing==cancel) Status.Text=$"正在导入    ·    {p}%";
        });
        UpdateControls();
        Status.Text="正在导入文件…";
        string message;
        try
        {
            var audio=await Task.Run(()=>Recording.Import(path,cancel.Token,progress));
            if (cancel.IsCancellationRequested || (unsaved && !Discard("导入文件")))
            {
                audio.Dispose();
                throw new OperationCanceledException();
            }
            var previous=take;
            take=audio;
            unsaved=false;
            ExportFormat.SelectedIndex=(int)audio.OriginalFormat;
            UpdateDuration(audio);
            Plot.ShowTake(audio);
            PopulateChannels(audio);
            previous?.Dispose();
            message=audio.Warning ?? $"已导入 {audio.Frames:N0} 帧    ·    {path}";
        }
        catch (OperationCanceledException) { message="已取消导入。"; }
        catch (Exception ex) { message="导入失败。"+ex.Message; }
        finally { importing=null; UpdateControls(); }
        Status.Text=message;
    }

    private async void SaveClick(object sender,RoutedEventArgs e)
    {
        if (saving) { export?.Cancel(); return; }
        if (take==null || running) return;
        var format=(RecordingFormat)ExportFormat.SelectedIndex;
        bool wav=format==RecordingFormat.Wav;
        string suffix=format switch { RecordingFormat.DecimalCsv=>"_dec.csv", RecordingFormat.HexCsv=>"_hex.csv", _=>".wav" };
        var picker=new SaveFileDialog
        {
            Title=wav ? "保存多通道录音" : "保存所有通道的原始采样数据",
            Filter=wav ? "WAV 音频 (*.wav)|*.wav" : "CSV 表格 (*.csv)|*.csv", DefaultExt=wav ? ".wav" : ".csv",
            FileName=$"APTool_{take.Started:yyyyMMdd_HHmmss}_{take.Count}ch{suffix}"
        };
        if (picker.ShowDialog(this)!=true) return;
        await SaveToAsync(picker.FileName,format);
    }

    internal async Task SaveToAsync(string path,RecordingFormat format=RecordingFormat.Wav)
    {
        if (take==null || running || saving) return;
        saving=true;
        using var cancel=export=new CancellationTokenSource();
        string kind=format==RecordingFormat.Wav ? "WAV" : "CSV";
        var progress=new Progress<int>(p=>
        {
            if (export==cancel) Status.Text=$"正在保存 {kind}    ·    全部 {take.Count} 路    ·    {p}%";
        });
        Status.Text=$"正在保存 {kind}…";
        UpdateControls();
        try
        {
            await Task.Run(()=>take.Save(path,format,cancel.Token,progress));
            unsaved=false;
            Status.Text="已保存    "+path;
        }
        catch (OperationCanceledException) { Status.Text="已取消保存，录音仍可重新导出。"; }
        catch (Exception ex) { Status.Text="保存失败，可重新选择位置。"+ex.Message; }
        finally { export=null; saving=false; UpdateControls(); }
    }

    private void ConfirmClose(object? sender,CancelEventArgs e)
    {
        if (importing!=null) { importing.Cancel(); e.Cancel=true; return; }
        if (saving) { e.Cancel=true; return; }
        if (running)
        {
            if (!stopping) Stop("");
            e.Cancel=true;
            Status.Text="已请求停止，录制结束后可保存或关闭窗口。";
            return;
        }
        if (unsaved && !Discard("关闭窗口")) e.Cancel=true;
    }

    private void UnitChanged(object sender,SelectionChangedEventArgs e)
    {
        if (TimeUnit.SelectedItem is string time && AmplitudeUnit.SelectedItem is string amplitude)
            Plot.SetUnits(time,amplitude);
    }

    private void ViewChanged()
    {
        moving=true;
        Timeline.Maximum=Math.Max(0,(take?.Frames ?? 0)-Plot.SpanFrames);
        Timeline.ViewportSize=Plot.SpanFrames;
        Timeline.SmallChange=Plot.SpanFrames*.1;
        Timeline.LargeChange=Plot.SpanFrames*.9;
        Timeline.Value=Plot.First;
        Timeline.Visibility=Timeline.Maximum>0 ? Visibility.Visible : Visibility.Collapsed;
        RangeLabel.Text=Plot.SpanFrames>0 ? $"{Plot.TimeRange}    ·    Y ×{Plot.Gain:G4}" : "";
        moving=false;
    }

    private void TimelineChanged(object sender,RoutedPropertyChangedEventArgs<double> e)
    {
        if (!moving) Plot.Move(e.NewValue);
    }

    private void ResetClick(object sender,RoutedEventArgs e) => Plot.Reset();
    private void ResetYClick(object sender,RoutedEventArgs e) => Plot.ResetAmplitude();
}
