namespace APTool;

internal interface ILatencySession : IDisposable
{
    string Name { get; }
    double Rate { get; }
    int Frames { get; }
    bool Interrupted { get; }
    LatencyDevice Inspect();
    LatencyStream? Test { set; }
}

// Keep ASIO lifecycle operations on the owning STA. Reuse a running full-duplex
// session whenever possible. Only reopen devices whose rate or block size changes.
internal sealed class LatencyRack
{
    private readonly Dictionary<string,ILatencySession> borrowed;
    private readonly Func<string,int?,int?,ILatencySession> open;
    private readonly Dictionary<string,LatencyDevice> originals=new();
    private readonly HashSet<string> changed=[];
    internal readonly Dictionary<string,ILatencySession> Live=new();

    internal LatencyRack(IEnumerable<ILatencySession> sessions,Func<string,int?,int?,ILatencySession>? factory=null)
    {
        open=factory ?? ((name,hz,frames)=>new Session(name,hz,frames));
        borrowed=sessions.Distinct().ToDictionary(s=>s.Name);
        foreach(var pair in borrowed) Live.Add(pair.Key,pair.Value);
    }

    internal LatencyDevice Configure(LatencyDevice target)
    {
        string name=target.Name;
        if (!originals.ContainsKey(name))
        {
            if (!Live.ContainsKey(name)) Live[name]=open(name,null,null);
            originals[name]=Live[name].Inspect();
        }
        if (!Live.TryGetValue(name,out var device) || device.Interrupted || device.Rate!=target.Rate || device.Frames!=target.Frames)
        {
            changed.Add(name);
            Live.Remove(name);
            device?.Dispose();
            device=Live[name]=open(name,target.Rate,target.Frames);
        }
        return device.Inspect();
    }

    internal string Restore()
    {
        var errors=new List<string>();
        foreach(var name in changed)
        {
            try
            {
                var restored=Configure(originals[name]);
                var original=originals[name];
                if (restored.Frames!=original.Frames || restored.Rate!=original.Rate ||
                    !restored.Inputs.SequenceEqual(original.Inputs) || !restored.Outputs.SequenceEqual(original.Outputs))
                    throw new InvalidOperationException("采样率、缓冲区或通道与原设置不一致");
            }
            catch(Exception ex)
            {
                errors.Add(name+" 恢复失败，"+ex.Message);
                if (Live.Remove(name,out var failed))
                    try { failed.Dispose(); } catch(Exception release) { errors.Add(release.Message); }
            }
        }
        foreach(var (name,device) in Live)
            if (!borrowed.ContainsKey(name))
                try { device.Dispose(); } catch(Exception ex) { errors.Add(ex.Message); }
        return string.Join("  ·  ",errors);
    }

    internal ILatencySession? Replacement(ILatencySession? original) =>
        original!=null && changed.Contains(original.Name) ? Live.GetValueOrDefault(original.Name) : original;
}

internal record LatencyResult(LatencyRow Row,LatencyMatch? Match)
{
    internal static LatencyResult Median(List<LatencyResult> values)
    {
        var valid=values.Where(x=>x.Row.Samples.HasValue).OrderBy(x=>x.Row.Samples).ToArray();
        return valid.Length==0 ? values[^1] : valid[valid.Length/2];
    }
}

internal static class LatencyRunner
{
    internal static async Task Measure(LatencyRoute[][] steps,bool automatic,int count,int level,int wait,
        Func<LatencyDevice,LatencyDevice> configure, Func<string,LatencyDevice> inspect,
        Func<LatencyRound,CancellationToken,Task> capture,Action<string> status,
        Action<LatencyResult[]> commit,CancellationToken token)
    {
        var batch=Guid.NewGuid();
        for(int j=0;j<steps.Length;j++)
        {
            var step=steps[j];
            string title=automatic ? $"自动测试  {j+1} / {steps.Length}   ·   {step[0].In.Device.Rate} Hz" : "手动测量";
            status(title+"   ·   正在确认设备");
            await Task.Delay(10,token);
            var devices=step.SelectMany(r=>new[]{r.Out.Device,r.In.Device}).DistinctBy(d=>d.Name).ToArray();
            var errors=new Dictionary<string,string>();
            var current=new Dictionary<string,LatencyDevice>();
            foreach(var d in devices)
            {
                token.ThrowIfCancellationRequested();
                try { current[d.Name]=configure(d); }
                catch(Exception ex) { errors[d.Name]=ex.Message; }
            }
            if (automatic && wait>0)
            {
                status(title+$"   ·   等待 {wait} ms");
                await Task.Delay(wait,token);
            }
            foreach(var d in devices.Where(d=>!errors.ContainsKey(d.Name)))
                try { current[d.Name]=inspect(d.Name); }
                catch(Exception ex) { errors[d.Name]=ex.Message; }
            token.ThrowIfCancellationRequested();
            var active=new List<LatencyRoute>();
            var missed=new List<LatencyResult>();
            foreach(var r in step)
            {
                LatencyPort Resolve(LatencyPort p)
                {
                    if (errors.TryGetValue(p.Device.Name,out var error)) throw new InvalidOperationException(error);
                    return p.Resolve(current[p.Device.Name]);
                }
                try { active.Add(new(r.Group,Resolve(r.Out),Resolve(r.In))); }
                catch(Exception ex) { missed.Add(new(LatencyRow.From(r,batch,1,automatic,level,null,"未测 · "+ex.Message),null)); }
            }
            if (missed.Count>0) commit(missed.ToArray());
            if (active.Count==0) continue;
            int repeats=automatic ? 1 : count;
            for(int i=1;i<=repeats;i++)
            {
                token.ThrowIfCancellationRequested();
                status(title+$"   ·   第 {i} / {repeats} 轮   ·   正在收发");
                var round=new LatencyRound(active.ToArray(),level);
                try
                {
                    await capture(round,token);
                    foreach(string name in round.Streams.Keys)
                    {
                        var now=inspect(name);
                        var was=current[name];
                        if (now.Rate!=was.Rate || now.Frames!=was.Frames || !now.Inputs.SequenceEqual(was.Inputs) ||
                            !now.Outputs.SequenceEqual(was.Outputs)) throw new InvalidOperationException("设备参数已变化");
                    }
                }
                catch(Exception ex) when (ex is not OperationCanceledException)
                {
                    commit(active.Select(r=>new LatencyResult(LatencyRow.From(r,batch,i,automatic,level,null,"中断 · "+ex.Message),null)).ToArray());
                    throw;
                }
                status(title+"   ·   正在分析回传");
                var results=new LatencyResult[active.Count];
                await Task.Run(()=>Parallel.For(0,active.Count,new ParallelOptions { CancellationToken=token,MaxDegreeOfParallelism=3 },k=>
                {
                    var r=active[k];
                    try
                    {
                        var match=round.Analyze(r);
                        results[k]=new(LatencyRow.From(r,batch,i,automatic,level,match),match);
                    }
                    catch(InvalidOperationException ex) { results[k]=new(LatencyRow.From(r,batch,i,automatic,level,null,ex.Message),null); }
                }),token);
                token.ThrowIfCancellationRequested();
                commit(results);
            }
        }
    }
}
