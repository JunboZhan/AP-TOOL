using System.Windows;

namespace APTool;

public partial class MainWindow
{
    private LatencyWindow? latency;
    // Keep an independently configured stream alive until the window releases it
    // or the main routing panel takes ownership of the same physical driver.
    private readonly Dictionary<string,Session> latencyOnly=new();
    private LatencyRack CreateRack()=>new(new[]{input,output}.OfType<Session>().Concat(latencyOnly.Values));

    internal void ReleaseLatencyDrivers(IEnumerable<string> keep)
    {
        var retained=keep.ToHashSet();
        foreach(var p in pending.Values.Where(p=>p.Latency && !retained.Contains(p.Name)).ToArray())
        {
            p.Latency=false;
            if(p.Unused)pending.Remove(p.Name);
            Message();
        }
        foreach(string name in latencyOnly.Keys.Where(n=>!retained.Contains(n)).ToArray())
        {
            var device=latencyOnly[name];
            latencyOnly.Remove(name);
            try { device.Dispose(); }
            catch(Exception ex) { Message(ex.Message); }
        }
    }
    private void OpenLatency(object sender,RoutedEventArgs e)
    {
        if (latency!=null)
        {
            if (latency.WindowState==WindowState.Minimized) latency.WindowState=WindowState.Normal;
            latency.Activate();
            return;
        }
        latency=new LatencyWindow(this) {Owner=this};
        latency.Closed+=(_,_)=>latency=null;
        latency.Show();
    }

    internal LatencyChoice DefaultLoop() => new(output?.Name ?? input?.Name ?? "",OutChannel.Selected.FirstOrDefault(),
        input?.Name ?? output?.Name ?? "",InChannel.Selected.FirstOrDefault());

    internal LatencyDevice Describe(string name)
    {
        if(pending.ContainsKey(name))throw new InvalidOperationException("驱动正在自动重连。");
        if (input?.Name==name) return input.Inspect();
        if (output?.Name==name) return output.Inspect();
        if (latencyOnly.TryGetValue(name,out var held)) return held.Inspect();
        using var s=new Session(name);
        return s.Inspect();
    }

    private void ReconnectRack(LatencyRack rack)
    {
        foreach(var (name,session) in latencyOnly.ToArray())
        {
            if (rack.Replacement(session) is Session next) latencyOnly[name]=next;
            else QueueRecovery(session,false);
        }
        if(input!=null && rack.Replacement(input)==null)QueueRecovery(input,false);
        if(output!=null && rack.Replacement(output)==null)QueueRecovery(output,false);
        var previousIn=input;
        var previousOut=output;
        input=(Session?)rack.Replacement(input);
        output=(Session?)rack.Replacement(output);
        if (previousIn!=input)
        {
            if (input==null) InDriver.SelectedIndex=0;
            ShowChannels(true,InChannel.Selected);
            Route(true);
        }
        if (previousOut!=output)
        {
            if (output==null) OutDriver.SelectedIndex=0;
            if (previousOut!=null && output!=null && !previousOut.Outputs.SequenceEqual(output.Outputs))
                Power.IsChecked=false;
            ShowChannels(false,OutChannel.Selected);
            Route(false);
        }
        Message();
    }

    internal LatencyDevice ApplyLatencySetting(LatencyDevice target,bool rateChange)
    {
        if(pending.ContainsKey(target.Name))throw new InvalidOperationException("驱动正在自动重连。");
        if (updating || (input?.Name==target.Name && input.Recorder.Active!=null))
            throw new InvalidOperationException("请先停止录制或等待驱动设置完成");
        var rack=CreateRack();
        updating=true;
        try
        {
            var actual=rack.Configure(target);
            if (actual.Rate!=target.Rate || (!rateChange && actual.Frames!=target.Frames))
                throw new InvalidOperationException("驱动未接受所选参数");
            if (input?.Name!=target.Name && output?.Name!=target.Name)
                latencyOnly[target.Name]=(Session)rack.Live[target.Name];
            driverError="";
            return actual;
        }
        catch(Exception ex)
        {
            driverError=rack.Restore();
            if (driverError.Length>0) throw new InvalidOperationException(ex.Message+"  "+driverError,ex);
            throw;
        }
        finally
        {
            try { ReconnectRack(rack); }
            finally { updating=false; }
        }
    }

    internal async Task<string> UseLatencyRack(Func<LatencyRack,Task> run)
    {
        if (updating || input?.Recorder.Active!=null) throw new InvalidOperationException("请先停止录制或等待驱动设置完成");
        StopThdRecording("往返延迟测试已开始，录制已停止。");
        var rack=CreateRack();
        updating=true;
        Setup.IsEnabled=RefreshDrivers.IsEnabled=false;
        if (recorder!=null) recorder.IsEnabled=false;
        Power.IsChecked=false;
        ApplyTone();
        Status.Text="正在测试 ASIO 往返延迟   ·   常规信号输出已关闭";
        string warning="";
        try { await run(rack); }
        catch(OperationCanceledException) { warning="已停止，保留已完成记录"; }
        catch(Exception ex) { warning="测试中断 · "+ex.Message; }
        finally
        {
            try
            {
                string restore=rack.Restore();
                driverError=restore;
                ReconnectRack(rack);
                if (restore.Length>0) warning=warning.Length==0 ? restore : warning+"   ·   "+restore;
            }
            finally
            {
                updating=false;
                Setup.IsEnabled=RefreshDrivers.IsEnabled=true;
                if (recorder!=null) recorder.IsEnabled=true;
            }
        }
        return warning;
    }
}
