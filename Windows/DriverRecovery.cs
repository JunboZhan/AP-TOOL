namespace APTool;

public partial class MainWindow
{
    // One request per physical driver, including shared input/output streams.
    private sealed record SavedRoute(string[] Names,int[] Selected)
    {
        internal int[] Match(string[] current) => Names.Length==0
            ? (current.Length>0 ? [0] : [])
            : Selected.Where(i=>i<current.Length && current[i]==Names[i]).ToArray();
    }

    private sealed class PendingDriver(string name,long due)
    {
        internal readonly string Name=name;
        internal long Due=due;
        internal int Failures;
        internal string Error="";
        internal SavedRoute? Input,Output;
        internal bool Latency;
        internal bool Unused=>Input==null && Output==null && !Latency;

        internal void Failed(Exception e,long now)
        {
            Error=e.Message;
            Due=now+Math.Min(5000,500L<<Math.Min(++Failures,4));
        }
    }

    private readonly Dictionary<string,PendingDriver> pending=new();
    private PendingDriver? Waiting(bool read)=>pending.Values.FirstOrDefault(p=>
        (read ? p.Input : p.Output)!=null);

    private void CancelRoute(bool read)
    {
        if(Waiting(read) is not {} p)return;
        if(read)p.Input=null;
        else {p.Output=null;Power.Tag=null;}
        if(p.Unused)pending.Remove(p.Name);
    }

    private void JoinRecovery(PendingDriver p,bool read)
    {
        var box=read ? InDriver : OutDriver;
        (read ? InChannel : OutChannel).Configure(null);
        if(read)p.Input=new([], [0]);
        else {p.Output=new([], [0]);Power.Tag="waiting";}
        box.SelectedItem=p.Name;
        Message();
    }

    private string RecoveryStatus()
    {
        var p=pending.Values.MinBy(p=>p.Due)!;
        string state=p.Failures==0 ? "等待驱动更新" : $"第 {p.Failures} 次连接失败";
        string detail=p.Error.Length>0 ? "  ·  "+p.Error : "";
        return $"自动重连  ·  {p.Name}  ·  {state}  ·  刷新可立即重试{detail}";
    }

    // Preserve the selected ports on screen while no stream owns the controls.
    // A previously enabled generator can still be switched off during the wait.
    private void QueueRecovery(Session device,bool release=true)
    {
        var p=new PendingDriver(device.Name,Environment.TickCount64+400);
        if(input==device)
        {
            p.Input=new(device.Inputs,InChannel.Selected);
            input=null;
            recorder?.Connect(null,[]);
            ClearMeters();
        }
        if(output==device)
        {
            p.Output=new(device.Outputs,OutChannel.Selected);
            output=null;
            Power.Tag="waiting";
        }
        p.Latency=latencyOnly.Remove(device.Name);
        if(p.Unused)return;
        pending.Add(p.Name,p);
        if(release)
        {
            try {device.Dispose();}
            catch(Exception ex){p.Error=ex.Message;}
        }
        if(p.Input!=null)ShowChannels(true);
        if(p.Output!=null)ShowChannels(false);
        latency?.DriverPending(p.Name);
        driverError="";
        Message();
    }

    private void TryRecover(PendingDriver p)
    {
        // Never push the old rate or buffer back into a driver just changed
        // by another program. Re-read current settings and channel labels.
        Session next;
        try
        {
            next=new Session(p.Name);
        }
        catch(Exception ex)
        {
            p.Failed(ex,Environment.TickCount64);
            Message();
            return;
        }
        pending.Remove(p.Name);
        driverError="";
        if(p.Latency && p.Input==null && p.Output==null) latencyOnly[p.Name]=next;
        if(p.Input is {} read)
        {
            input=next;
            var ports=read.Match(next.Inputs);
            if(ports.Length!=read.Selected.Length)driverError="输入通道已变化，请确认选择。";
            ShowChannels(true,ports);
            Route(true);
        }
        if(p.Output is {} write)
        {
            output=next;
            Power.Tag=null;
            var ports=write.Match(next.Outputs);
            if(ports.Length!=write.Selected.Length)
            {
                Power.IsChecked=false;
                driverError="输出通道已变化，已关闭信号输出，请确认选择。";
            }
            ShowChannels(false,ports);
            Route(false);
        }
        latency?.SyncDriver(next);
        Message();
    }

    // Called by the UI timer. Do not sleep or loop waiting for exclusive access.
    // ASIO initialization, disposal and probing stay on the original STA.
    private void CheckDrivers()
    {
        long now=Environment.TickCount64;
        updating=true;
        try
        {
            if(input?.NeedsReconnect(now)==true)QueueRecovery(input);
            if(output?.NeedsReconnect(now)==true)QueueRecovery(output);
            foreach(var held in latencyOnly.Values.ToArray())
                if(held.NeedsReconnect(now))QueueRecovery(held);
            if(pending.Values.MinBy(p=>p.Due) is {} due && now>=due.Due)
                TryRecover(due);
        }
        catch(Exception ex){Message(ex.Message);}
        finally{updating=false;}
    }
}
