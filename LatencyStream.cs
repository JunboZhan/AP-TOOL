using System.Diagnostics;
using NAudio.Wave.Asio;

namespace APTool;

internal record LatencyDevice(string Name,int Rate,int Frames,string[] Inputs,string[] Outputs,
    int[] Rates,int[] Sizes,int? InputReport=null,int? OutputReport=null);

internal record LatencyPort(LatencyDevice Device,int Channel,bool Input)
{
    public string Label => (Input ? Device.Inputs : Device.Outputs)[Channel];
    public override string ToString() => Device.Name+" / "+Label;

    public LatencyPort Resolve(LatencyDevice current)
    {
        if (Device.Name!=current.Name || Device.Rate!=current.Rate || Device.Frames!=current.Frames)
            throw new InvalidOperationException($"{Device.Name} 未接受 {Device.Rate} Hz、{Device.Frames} 帧");
        string[] channels=Input ? current.Inputs : current.Outputs;
        if (channels.ElementAtOrDefault(Channel)==Label) return new(current,Channel,Input);
        string NameOf(string label) => label[(label.IndexOf(' ')+1)..].Trim();
        var name=NameOf(Label);
        var matches=Enumerable.Range(0,channels.Length).Where(i=>NameOf(channels[i])==name).ToArray();
        if (name.Length>0 && matches.Length==1) return new(current,matches[0],Input);
        throw new InvalidOperationException($"无法确认原通道 {this}");
    }
}

internal record LatencyRoute(int Group,LatencyPort Out,LatencyPort In)
{
    public bool Same => In.Device.Name==Out.Device.Name;
    public IEnumerable<int> Common => Out.Device.Rates.Intersect(In.Device.Rates).Where(r=>r is >=8000 and <=384000);
    public LatencyRoute At(int hz) => new(Group,Out with { Device=Out.Device with {Rate=hz} },
        In with { Device=In.Device with {Rate=hz} });
    public static LatencyRoute[][] Plan(LatencyRoute[] routes,bool auto)
    {
        if (!auto) return [routes];
        foreach(var r in routes)
            if (!r.Common.Any()) throw new InvalidOperationException($"第 {r.Group} 组没有共同采样率");
        return routes.SelectMany(r=>r.Common.Select(r.At)).GroupBy(r=>r.In.Device.Rate)
            .OrderBy(g=>g.Key).Select(g=>g.ToArray()).ToArray();
    }
}

// Single ASIO writer per device. No UI, allocation, analysis or file I/O in Process.
internal sealed class LatencyStream
{
    private readonly int rate,length;
    internal readonly Dictionary<int,double[]> Received=new(), Sent=new();
    private int position;
    private long previous;
    private double earliest=double.PositiveInfinity;
    public volatile bool Ready, Done, Broken;
    public volatile float Peak;
    public int Start {get; private set;}
    public double Origin => earliest;
    public LatencyStream(LatencyDevice device,LatencyRoute[] routes,int level,double guard)
    {
        rate=device.Rate;
        Start=(int)Math.Round(rate*(.25+guard));
        length=Start+(int)Math.Ceiling(rate*(1.13+guard));
        foreach(var i in routes.Where(r=>r.In.Device.Name==device.Name).Select(r=>r.In.Channel).Distinct())
            Received[i]=new double[length];
        foreach(var r in routes.Where(r=>r.Out.Device.Name==device.Name).DistinctBy(r=>r.Out.Channel))
            Sent[r.Out.Channel]=LatencyRound.Probe(routes,r,rate,level);
    }

    public void Process(nint[] ins,nint[] outs,AsioSampleType[] inputs,AsioSampleType[] outputs,double[] block,long stamp)
    {
        if (Done || Broken) return;
        if (!Ready) { Armed=true; return; }
        int frames=block.Length;
        double seconds=(double)stamp/Stopwatch.Frequency;
        if (position>0 && (stamp-previous)/(double)Stopwatch.Frequency>Math.Max(.075,4.0*frames/rate))
        { Broken=true; return; }
        previous=stamp;
        if (position==0 || position>=rate*.08)
            earliest=Math.Min(earliest,seconds-(double)position/rate);
        int count=Math.Min(length-position,frames);
        double peak=0;
        foreach(var (channel,audio) in Received)
        {
            var slice=audio.AsSpan(position,count);
            Pcm.Decode(ins[channel],inputs[channel],slice);
            foreach(double x in slice) peak=Math.Max(peak,Math.Abs(x));
        }
        Peak=(float)Math.Max(Peak,peak);
        foreach(var (channel,signal) in Sent)
        {
            int offset=position-Start;
            int from=Math.Max(0,-offset), to=Math.Min(frames,signal.Length-offset);
            if (from>=to) continue;
            block.AsSpan().Clear();
            signal.AsSpan(offset+from,to-from).CopyTo(block.AsSpan(from));
            Pcm.Encode(block,outs[channel],outputs[channel]);
        }
        position+=count;
        if (position==length) Done=true;
    }
    public volatile bool Armed;
}

internal sealed class LatencyRound
{
    internal readonly Dictionary<string,LatencyStream> Streams;
    private readonly LatencyRoute[] routes;
    internal static double[] Probe(LatencyRoute[] routes,LatencyRoute r,int rate,int level)
    {
        var same=routes.Where(other=>other.Out.Device.Name==r.Out.Device.Name && other.Out.Channel==r.Out.Channel).ToArray();
        int common=Math.Min(r.Out.Device.Rate,same.Min(p=>p.In.Device.Rate));
        return LatencyDsp.Probe(rate,common,same.Length==routes.Length ? null : same[0].Group-1,level);
    }
    public LatencyRound(LatencyRoute[] routes,int level)
    {
        this.routes=routes;
        var devices=routes.SelectMany(r=>new[]{r.In.Device,r.Out.Device}).DistinctBy(d=>d.Name).ToArray();
        double guard=devices.Length==1 ? 0 : devices.Max(d=>(double)d.Frames/d.Rate)+.04;
        Streams=devices.ToDictionary(d=>d.Name,d=>new LatencyStream(d,routes,level,guard));
    }

    public LatencyMatch Analyze(LatencyRoute r)
    {
        var output=Streams[r.Out.Device.Name];
        var input=Streams[r.In.Device.Name];
        int rate=r.In.Device.Rate;
        if (!output.Done || !input.Done) throw new InvalidOperationException("收发未完成");
        int start=r.Same ? output.Start : (int)Math.Round(rate*(output.Origin-input.Origin+(double)output.Start/r.Out.Device.Rate));
        var reference=Probe(routes,r,rate,0);
        return LatencyDsp.Analyze(input.Received[r.In.Channel],start,rate,reference);
    }

    public async Task Capture(Dictionary<string,ILatencySession> devices,Action<double> meter,CancellationToken token)
    {
        var timer=Stopwatch.StartNew();
        bool running=false;
        try
        {
            foreach(var (name,stream) in Streams) devices[name].Test=stream;
            while(true)
            {
                await Task.Delay(20,token);
                if (Streams.Any(p=>p.Value.Broken || devices[p.Key].Interrupted) || timer.Elapsed.TotalSeconds>14)
                    throw new InvalidOperationException("ASIO 断流或超时，请检查驱动和缓冲区");
                if (!running && Streams.Values.All(s=>s.Armed))
                {
                    foreach(var s in Streams.Values) s.Ready=true;
                    running=true;
                }
                meter(LatencyDsp.Db(Streams.Values.Max(s=>s.Peak)));
                if (Streams.Values.All(s=>s.Done)) break;
            }
        }
        finally
        {
            foreach(var name in Streams.Keys) devices[name].Test=null;
        }
    }
}
