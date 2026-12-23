using System.IO;
using System.Text;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;

namespace APTool;

public partial class LatencyWindow : Window
{
    private readonly MainWindow host;
    private readonly LatencyLog log;
    private readonly Dictionary<string,LatencyDevice> devices=new();
    private readonly Dictionary<int,List<LatencyResult>> results=new();
    private readonly bool demo;
    private readonly Func<LatencyDevice,bool,LatencyDevice> applySetting;
    private bool binding,saveError;
    private int index;
    private CancellationTokenSource? stop;
    private Action? closing;
    internal bool Busy=>stop!=null;
    private LatencyChoice Current { get=>log.Choices[index]; set=>log.Choices[index]=value; }
    private const string Hint="开始后关闭常规信号输出。测试结束会尝试恢复原采样率和缓冲区，信号输出保持关闭。";

    internal LatencyWindow(MainWindow main,LatencyDevice? preview=null,Func<LatencyDevice,bool,LatencyDevice>? apply=null)
    {
        host=main;
        applySetting=apply ?? main.ApplyLatencySetting;
        InitializeComponent();
        Width=Math.Min(Width,SystemParameters.WorkArea.Width);
        Height=Math.Min(Height,SystemParameters.WorkArea.Height);
        demo=preview!=null;
        try { log=demo ? new() : LatencyLog.Load(LatencyLog.FileName); }
        catch { log=new(); saveError=true; }
        if (preview!=null) devices[preview.Name]=preview;
        if (log.Choices.Count==0) log.Choices.Add(preview==null ? main.DefaultLoop() : new(preview.Name,0,preview.Name,0));
        binding=true;
        GroupCount.ItemsSource=Enumerable.Range(1,10);
        GroupCount.SelectedItem=log.Count;
        Repeats.ItemsSource=new[]{1,3,5,10};
        Repeats.SelectedItem=1;
        Level.ItemsSource=Enumerable.Range(0,15).Select(i=>-48+3*i).ToArray();
        Level.SelectedItem=-6;
        Level.SelectionChanged+=(_,_)=>{ results.Clear(); Present(); };
        WaitMs.Text=log.Wait.ToString();
        binding=false;
        LoadDevices();
        ShowLog();
        Closing+=(_,e)=>
        {
            if (Busy) { e.Cancel=true; StopThenClose(Close); }
        };
        Closed+=(_,_)=>{ host.ReleaseLatencyDrivers([]); Save(); };
    }

    private void Save()
    {
        if (demo || saveError) return;
        if (int.TryParse(WaitMs.Text,out int delay) && delay>=0) log.Wait=delay;
        try { log.Save(LatencyLog.FileName); }
        catch { saveError=true; Status.Text="无法保存本地记录，请导出 CSV"; }
    }

    private void Refresh(object sender,RoutedEventArgs e)
    {
        ReleaseUnused();
        devices.Clear();
        results.Clear();
        LoadDevices();
    }

    private void LoadDevices()
    {
        Status.Text=saveError ? "读取历史失败，请检查本地记录文件" : Hint;
        binding=true;
        try
        {
            string[] names=demo ? devices.Keys.ToArray() : Session.Drivers();
            Output.ItemsSource=Input.ItemsSource=names;
            if (names.Length==0) Status.Text="未找到 ASIO 驱动，请安装或刷新驱动";
            else if (Current.Input=="" && Current.Output=="") Status.Text="请选择输出和回传输入的 ASIO 驱动";
        }
        catch(Exception ex) { Status.Text=ex.Message; }
        finally { binding=false; }
        BindChoices();
    }

    private void ReadDevice(string name)
    {
        if (devices.ContainsKey(name)) return;
        try { devices[name]=host.Describe(name); }
        catch(Exception ex) { Status.Text=$"{name} 无法打开，请检查占用或刷新驱动。{ex.Message}"; }
    }

    private LatencyChoice CheckLabels(LatencyChoice c)
    {
        static int Find(string[]? labels,int number,string label)
        {
            if (labels==null || labels.ElementAtOrDefault(number)==label || label=="") return number;
            return Array.IndexOf(labels,label);
        }
        var outputs=devices.GetValueOrDefault(c.Output)?.Outputs;
        var inputs=devices.GetValueOrDefault(c.Input)?.Inputs;
        int o=Find(outputs,c.OutIndex,c.OutLabel),i=Find(inputs,c.InIndex,c.InLabel);
        return c with { OutIndex=o,InIndex=i,OutLabel=outputs?.ElementAtOrDefault(o)??c.OutLabel,
            InLabel=inputs?.ElementAtOrDefault(i)??c.InLabel };
    }

    private void EnsureChoice(int i)
    {
        if (i<log.Choices.Count) return;
        var last=log.Choices[^1];
        int Next(int n,int? size) => (n+1)%Math.Max(1,size??1);
        log.Choices.Add(new(last.Output,Next(last.OutIndex,devices.GetValueOrDefault(last.Output)?.Outputs.Length),
            last.Input,Next(last.InIndex,devices.GetValueOrDefault(last.Input)?.Inputs.Length)));
    }

    private void ChangeCount(object sender,SelectionChangedEventArgs e)
    {
        if (binding || GroupCount.SelectedItem is not int count) return;
        log.Count=count;
        results.Clear();
        BindChoices();
    }

    private void BindChoices()
    {
        for(int i=0;i<log.Count;i++)
        {
            EnsureChoice(i);
            var c=log.Choices[i];
            foreach(var name in new[]{c.Input,c.Output}.Distinct())
                if (name!="" && Input.Items.Contains(name)) ReadDevice(name);
            log.Choices[i]=CheckLabels(c);
        }
        ReleaseUnused();
        SelectGroup(Math.Min(index,log.Count-1));
    }

    private void ReleaseUnused()
    {
        var keep=log.Choices.Take(log.Count).SelectMany(c=>new[]{c.Input,c.Output}).ToHashSet();
        host.ReleaseLatencyDrivers(keep);
        foreach(var key in devices.Keys.Except(keep).ToArray()) devices.Remove(key);
    }

    private void SelectGroup(int i)
    {
        index=i;
        binding=true;
        Output.SelectedItem=Current.Output;
        Input.SelectedItem=Current.Input;
        void Bind(string name,int channel,bool read,ComboBox port,ComboBox rate,ComboBox size)
        {
            var d=devices.GetValueOrDefault(name);
            port.ItemsSource=read ? d?.Inputs : d?.Outputs;
            port.SelectedIndex=channel>=0 && channel<port.Items.Count ? channel : -1;
            port.ToolTip=port.SelectedItem ?? "请确认通道";
            rate.ItemsSource=d?.Rates;
            rate.SelectedItem=d?.Rate;
            size.ItemsSource=d?.Sizes;
            size.SelectedItem=d?.Frames;
            rate.IsEnabled=rate.Items.Count>1;
            size.IsEnabled=size.Items.Count>1;
        }
        Bind(Current.Output,Current.OutIndex,false,OutChannel,OutRate,OutSize);
        Bind(Current.Input,Current.InIndex,true,InChannel,InRate,InSize);
        binding=false;
        RememberPorts();
        Present();
    }

    private void DeviceChanged(object sender,SelectionChangedEventArgs e)
    {
        if (binding || ((ComboBox)sender).SelectedItem is not string name) return;
        ReadDevice(name);
        Current=sender==Output ? Current with {Output=name,OutIndex=0,OutLabel=""} :
            Current with {Input=name,InIndex=0,InLabel=""};
        if (devices.TryGetValue(name,out var d))
        {
            if (Current.Input=="" && d.Inputs.Length>0) Current=Current with {Input=name,InIndex=0};
            if (Current.Output=="" && d.Outputs.Length>0) Current=Current with {Output=name,OutIndex=0};
            Status.Text=Hint;
        }
        ReleaseUnused();
        results.Clear();
        SelectGroup(index);
    }

    private void RememberPorts()
    {
        if (OutChannel.SelectedItem is string a)
            Current=Current with {OutIndex=OutChannel.SelectedIndex,OutLabel=a};
        if (InChannel.SelectedItem is string b)
            Current=Current with {InIndex=InChannel.SelectedIndex,InLabel=b};
    }

    private void PortChanged(object sender,SelectionChangedEventArgs e)
    {
        if (binding) return;
        RememberPorts();
        ((ComboBox)sender).ToolTip=((ComboBox)sender).SelectedItem;
        results.Clear();
        Present();
    }

    private void SettingChanged(object sender,SelectionChangedEventArgs e)
    {
        if (binding || Busy || ((ComboBox)sender).SelectedItem is not int v) return;
        string name=sender==OutRate || sender==OutSize ? Current.Output : Current.Input;
        var d=devices[name];
        bool rateChange=sender==OutRate || sender==InRate;
        if (v==(rateChange ? d.Rate : d.Frames)) return;
        try
        {
            var actual=applySetting(rateChange ? d with {Rate=v} : d with {Frames=v},rateChange);
            UpdateDevice(actual);
        }
        catch(Exception ex)
        {
            if (!demo)
            {
                try { devices[name]=host.Describe(name); }
                catch { devices.Remove(name); }
            }
            SelectGroup(index);
            Status.Text="设置未生效 · "+ex.Message;
        }
    }

    internal void DriverPending(string name)
    {
        if(Busy || !devices.Remove(name))return;
        results.Clear();
        SelectGroup(index);
        Status.Text=$"{name} 正在自动重连，恢复后将同步采样率和缓冲区。";
    }

    internal void SyncDriver(Session? session)
    {
        if (Busy || session==null || !log.Choices.Take(log.Count)
            .Any(c=>c.Input==session.Name || c.Output==session.Name)) return;
        try { UpdateDevice(session.Inspect()); }
        catch(Exception ex) { Status.Text="请刷新驱动 · "+ex.Message; }
    }

    private void UpdateDevice(LatencyDevice actual)
    {
        devices[actual.Name]=actual;
        bool missing=false;
        for(int i=0;i<log.Count;i++)
        {
            var c=log.Choices[i]=CheckLabels(log.Choices[i]);
            missing|=c.OutIndex<0 || c.InIndex<0;
        }
        Status.Text=$"已应用   ·   {actual.Name}   ·   {actual.Rate} Hz   ·   {actual.Frames} 帧"+
            (missing ? "   ·   通道已变化，请重新选择" : "");
        results.Clear();
        SelectGroup(index);
    }

    private LatencyRoute[] Routes()
    {
        return log.Choices.Take(log.Count).Select((c,i)=>
        {
            if (!devices.TryGetValue(c.Output,out var o) || !devices.TryGetValue(c.Input,out var d)
                || o.Outputs.ElementAtOrDefault(c.OutIndex)==null || d.Inputs.ElementAtOrDefault(c.InIndex)==null)
                throw new InvalidOperationException($"请确认第 {i+1} 组的驱动和通道");
            return new LatencyRoute(i+1,new(o,c.OutIndex,false),new(d,c.InIndex,true));
        }).ToArray();
    }

    private void Cancel(object sender,RoutedEventArgs e)
    {
        Status.Text="正在停止并恢复设备…";
        stop?.Cancel();
    }
    internal void StopThenClose(Action action) { closing=action; stop?.Cancel(); }

    private async void Start(object sender,RoutedEventArgs e)
    {
        if (Busy || demo) return;
        bool auto=sender==Sweep;
        int wait=0;
        LatencyRoute[][] plan;
        try
        {
            if (auto && (!int.TryParse(WaitMs.Text,out wait) || wait<0))
                throw new InvalidOperationException("切换后等待需为非负整数毫秒");
            plan=LatencyRoute.Plan(Routes(),auto);
        }
        catch(Exception ex) { Status.Text=ex.Message; return; }
        stop=new();
        var token=stop.Token;
        int repeats=(int)Repeats.SelectedItem,level=(int)Level.SelectedItem;
        Options.IsEnabled=GroupCount.IsEnabled=Rescan.IsEnabled=SaveCsv.IsEnabled=ClearHistory.IsEnabled=false;
        Manual.Visibility=Sweep.Visibility=Visibility.Collapsed;
        Stop.Visibility=Visibility.Visible;
        int total=0,valid=0;
        try
        {
            string warning=await host.UseLatencyRack(async rack=>
            {
                results.Clear();
                Present();
                await LatencyRunner.Measure(plan,auto,repeats,level,wait,rack.Configure,n=>rack.Live[n].Inspect(),
                    (round,t)=>round.Capture(rack.Live,p=>Meter.Text=$"输入峰值   {p:F1} dBFS",t),
                    text=>Status.Text=text,rows=>
                    {
                        total+=rows.Length;
                        valid+=rows.Count(v=>v.Row.Samples.HasValue);
                        Commit(rows);
                    },token);
                Status.Text="正在恢复设备…";
            });
            Status.Text=warning.Length>0 ? warning : $"测试完成   ·   有效 {valid} / {total}   ·   已恢复设备设置，常规输出保持关闭";
            if (saveError) Status.Text+="   ·   本地记录未保存，请导出 CSV";
        }
        catch(Exception ex) { Status.Text=ex.Message; }
        finally
        {
            stop.Dispose();
            stop=null;
            Meter.Text="";
            Options.IsEnabled=GroupCount.IsEnabled=Rescan.IsEnabled=true;
            Manual.Visibility=Sweep.Visibility=Visibility.Visible;
            Stop.Visibility=Visibility.Collapsed;
            ShowLog();
            closing?.Invoke();
        }
    }

    internal void Commit(LatencyResult[] rows)
    {
        foreach(var item in rows)
        {
            int group=item.Row.Group;
            if (!results.TryGetValue(group,out var list) || item.Row.Auto || item.Row.Round==1)
                results[group]=list=[];
            list.Add(item);
        }
        log.Add(rows.Select(v=>v.Row));
        Save();
        ShowLog();
        Present();
    }

    private void ShowLog()
    {
        History.ItemsSource=log.Rows.ToArray();
        LogTitle.Text=$"测量记录   ·   {log.Rows.Count} / 500";
        ClearHistory.IsEnabled=SaveCsv.IsEnabled=!Busy && log.Rows.Count>0;
        ClearHistory.Opacity=SaveCsv.Opacity=ClearHistory.IsEnabled ? 1 : .45;
    }

    private void ClearClick(object sender,RoutedEventArgs e)
    {
        if (Busy || log.Rows.Count==0) return;
        if (MessageBox.Show(this,$"确定清除全部 {log.Rows.Count} 条延迟测量记录吗？\n测试设置和已导出的 CSV 文件将保留。",
            "清除测量记录",MessageBoxButton.YesNo,MessageBoxImage.Question,MessageBoxResult.No)==MessageBoxResult.Yes)
            ClearRecords();
    }

    internal void ClearRecords()
    {
        if (Busy) return;
        try
        {
            log.ClearHistory(demo ? null : LatencyLog.FileName);
            saveError=false;
            results.Clear();
            ShowLog();
            Present();
            Status.Text="已清除全部延迟测量记录";
        }
        catch(Exception ex) { Status.Text="清除失败，已保留原记录。"+ex.Message; }
    }

    private void Export(object sender,RoutedEventArgs e)
    {
        var box=new SaveFileDialog {Filter="CSV 表格|*.csv",FileName=$"AudioLatency-{DateTime.Now:yyyyMMdd-HHmmss}.csv"};
        if (box.ShowDialog(this)!=true) return;
        try { File.WriteAllText(box.FileName,log.Csv(),new UTF8Encoding(true)); Status.Text="已导出 "+box.FileName; }
        catch(Exception ex) { Status.Text=ex.Message; }
    }
}
