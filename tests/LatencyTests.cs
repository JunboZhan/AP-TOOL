using APTool;
using NAudio.Wave.Asio;
using System.IO;
using System.Windows;
using System.Windows.Controls;

partial class Verify
{
    static LatencyDevice Card(int rate=48000,string name="ASIO Test",int frames=128)
    {
        string[] labels=Enumerable.Range(1,12).Select(i=>$"{i:00}    Line {i}").ToArray();
        return new(name,rate,frames,labels,labels,[44100,48000,96000],[64,128,256],144,128);
    }
    static LatencyRoute Pair(LatencyDevice d,int i=0) => new(i+1,new(d,i,false),new(d,i,true));

    static unsafe void Simulate(LatencyRound round,LatencyDevice d)
    {
        int frames=d.Frames;
        var stream=round.Streams[d.Name];
        int n=d.Inputs.Length;
        var types=Enumerable.Repeat(AsioSampleType.Float32LSB,n).ToArray();
        var path=new SignalPath(d.Rate,frames,types,types);
        float[] send=new float[n*frames],capture=new float[n*frames];
        fixed (float* s=send,c=capture)
        {
            var ins=new nint[n];
            var outs=new nint[n];
            for(int i=0;i<n;i++) { ins[i]=(nint)(c+i*frames); outs[i]=(nint)(s+i*frames); }
            var tone=new Tone([n-1],1000,0,true);
            path.Process(ins,outs,null,tone,null,stream);
            Check(stream.Armed && send.All(v=>v==0),"armed and muted");
            stream.Ready=true;
            int blocks=0;
            while(!stream.Done && !stream.Broken && ++blocks<6000)
            {
                path.Process(ins,outs,null,tone,null,stream);
                Check(send.AsSpan((n-1)*frames,frames).IndexOfAnyExcept(0f)==-1,"non-test output muted");
                send.CopyTo(capture,0);
            }
            Check(stream.Done && !stream.Broken,"completed callback");
        }
    }

    sealed class FakeDevice(LatencyDevice device) : ILatencySession
    {
        public string Name=>device.Name;
        public double Rate=>device.Rate;
        public int Frames=>device.Frames;
        public bool Interrupted {get;set;}
        public LatencyStream Test {get;set;}
        public LatencyDevice Inspect()=>device;
        public bool Closed;
        public void Dispose()=>Closed=true;
    }

    static unsafe void CrossClock()
    {
        var a=Card(44100,"Source",256);
        var b=Card(48000,"Return",128);
        var route=new LatencyRoute(1,new(a,0,false),new(b,0,true));
        var round=new LatencyRound([route],-24);
        var outStream=round.Streams[a.Name];
        var inStream=round.Streams[b.Name];
        var reference=LatencyDsp.Probe(b.Rate,a.Rate,null,-24);
        // The input clock starts 5 ms earlier. Add a separate 10 ms signal delay.
        int start=(int)Math.Round((double)outStream.Start*b.Rate/a.Rate)+240+480;
        var audio=new double[2*b.Rate];
        reference.CopyTo(audio,start);
        void Feed(LatencyStream stream,LatencyDevice device,double origin)
        {
            stream.Ready=true;
            double[] block=new double[device.Frames];
            AsioSampleType[] type=[AsioSampleType.Float64LSB];
            fixed(double* data=audio, sink=new double[device.Frames])
            {
                for(int p=0;!stream.Done;p+=device.Frames)
                {
                    long ticks=(long)((origin+(double)p/device.Rate)*System.Diagnostics.Stopwatch.Frequency);
                    stream.Process([(nint)(data+p)],[(nint)sink],type,type,block,ticks);
                    Check(!stream.Broken && p<audio.Length-device.Frames,"clock overrun");
                }
            }
        }
        Feed(outStream,a,1.005);
        Feed(inStream,b,1);
        Check(round.Analyze(route).Samples==480,"two callback clocks and different rates");
    }

    static void Recovery()
    {
        var d=Card();
        var source=new FakeDevice(d);
        var created=new List<FakeDevice>();
        var rack=new LatencyRack([source],(name,hz,size)=>
        {
            if (hz==96000) throw new InvalidOperationException("rate rejected");
            var fake=new FakeDevice(Card(hz??48000,name,size??128));
            created.Add(fake);
            return fake;
        });
        rack.Configure(d);
        Check(!source.Closed && created.Count==0,"reuse live stream");
        rack.Configure(d with {Rate=44100,Frames=256});
        rack.Configure(d with {Name="other",Rate=44100});
        try { rack.Configure(d with {Rate=96000}); Check(false,"reject"); }
        catch(InvalidOperationException) { }
        Check(source.Closed && rack.Restore()=="" && created.Count(f=>!f.Closed)==1,"restoration after rejected rate");
        var replacement=rack.Replacement(source);
        Check(replacement.Rate==48000 && replacement.Frames==128,"restore original settings");
        var streams=new LatencyRound([Pair(d)],-24);
        ((FakeDevice)replacement).Interrupted=true;
        try { streams.Capture(rack.Live,_=>{},CancellationToken.None).GetAwaiter().GetResult(); Check(false,"fault expected"); }
        catch(InvalidOperationException) { }
        Check(((FakeDevice)replacement).Test==null,"detached on interruption");
        Console.WriteLine("Latency independent clocks, disconnect and restoration PASS");
    }

    static void LatencyTests()
    {
        CrossClock();
        Recovery();
        foreach(int rate in new[]{8000,44100,48000,96000,192000,384000})
        {
            var reference=LatencyDsp.Probe(rate,rate,null);
            int start=rate/4;
            var buffer=new double[start+rate+reference.Length];
            var rng=new Random(777);
            for(int i=0;i<buffer.Length;i++) buffer[i]=.01*(rng.NextDouble()-.5);
            foreach(int delay in new[]{-1,0,1,913,rate})
            {
                var data=(double[])buffer.Clone();
                if (delay>=0)
                    for(int i=0;i<reference.Length;i++) data[i+start+delay]-=.06*reference[i];
                var a=LatencyDsp.Analyze(data,start,rate,reference);
                Check(a.Samples==(delay<0 ? null : delay),$"latency {rate} {delay} got {a.Samples}");
                if(delay>=0) Check(a.Note.Contains("反相"),"polarity");
            }
            Array.Clear(buffer);
            Check(LatencyDsp.Analyze(buffer,start,rate,reference).Samples==null,"silent");
        }
        var wave=LatencyDsp.Probe(48000,48000,null);
        var input=new double[72000];
        for(int i=0;i<wave.Length;i++) input[13000+i]=Math.Clamp(wave[i]*2,-1,1);
        var clip=LatencyDsp.Analyze(input,12000,48000,wave);
        Check(clip.Samples==1000 && clip.Note.Contains("削波"),"clip");
        Array.Copy(input,13000,input,17000,wave.Length);
        Check(LatencyDsp.Analyze(input,12000,48000,wave).Note.Contains("多个"),"echo");
        foreach(int rate in new[]{8000,48000})
        {
            var mix=new double[rate*2];
            int start=rate/4;
            for(int j=0;j<10;j++)
            {
                var code=LatencyDsp.Probe(rate,rate,j);
                for(int i=0;i<code.Length;i++) mix[i+start+7+rate/1000*j]+=.05*code[i];
            }
            for(int j=0;j<10;j++)
            {
                var code=LatencyDsp.Probe(rate,rate,j);
                var result=LatencyDsp.Analyze(mix,start,rate,code);
                Check(result.Samples==7+rate/1000*j,$"mix {rate} group {j}");
                var missing=(double[])mix.Clone();
                for(int i=0;i<code.Length;i++) missing[i+start+7+rate/1000*j]-=.05*code[i];
                Check(LatencyDsp.Analyze(missing,start,rate,code).Samples==null,"missing route");
            }
        }
        Console.WriteLine("Latency 8–384 kHz, noise, polarity, clipping, echo, ten mixed outputs and missing routes PASS");
        var d=Card();
        var routes=Enumerable.Range(0,10).Select(i=>Pair(d,i)).ToArray();
        var round=new LatencyRound(routes,-24);
        Simulate(round,d);
        foreach(var r in routes) Check(round.Analyze(r).Samples==128,"callback routing");
        var shared=new LatencyRound([routes[1],routes[2] with {Out=routes[1].Out}],-24);
        Check(shared.Streams[d.Name].Sent.Count==1,"shared probe");
        var cross=routes[0] with {Out=new(Card(44100,"=A,\"B\"",256) with {OutputReport=441},0,false)};
        var row=LatencyRow.From(cross,Guid.NewGuid(),1,false,-24,clip);
        Check(row.Report==624 && row.Delta==376,"convert reported positions");
        var log=new LatencyLog();
        log.Add(Enumerable.Repeat(row,501));
        string file=Path.Combine(Path.GetTempPath(),Guid.NewGuid()+".json");
        try
        {
            log.Save(file);
            var copy=LatencyLog.Load(file);
            Check(copy.Rows.Count==500 && copy.Rows[0]==row && copy.Csv().Contains("\"'=A,\"\"B\"\""),"log and csv");
            copy.Choices.Add(new("ASIO",3,"ASIO",4));
            copy.Wait=36;
            try { copy.ClearHistory(file+Path.DirectorySeparatorChar+"test.json"); Check(false,"write failure expected"); }
            catch(IOException) { Check(copy.Rows.Count==500,"failed clear retained rows"); }
            copy.ClearHistory(file);
            var empty=LatencyLog.Load(file);
            Check(empty.Rows.Count==0 && empty.Wait==36 && empty.Choices.Single()==copy.Choices.Single(),"persistent clear keeps settings");
        }
        finally { if(File.Exists(file)) File.Delete(file); }
        var move=new LatencyPort(d,1,true).Resolve(d with { Inputs=["01    Line 2"] });
        Check(move.Channel==0,"port moved");
        var plan=LatencyRoute.Plan([routes[0],cross with {Group=2,Out=cross.Out with {Device=cross.Out.Device with {Rates=[48000]}}}],true);
        Check(plan.Length==3 && plan[1].Length==2 && plan[0][0].Out.Device.Rate==44100,"sweep plan");
        var committed=new List<LatencyResult>();
        LatencyDevice current=d;
        LatencyRunner.Measure(LatencyRoute.Plan([routes[0]],true),true,10,-24,0,
            target=>current=target.Rate==96000 ? target with {Inputs=[]} : target,
            name=>current,(r,t)=>{Simulate(r,current);return Task.CompletedTask;},_=>{},committed.AddRange,CancellationToken.None).GetAwaiter().GetResult();
        Check(committed.Count==3 && committed[0].Row.Samples==128 && committed[1].Row.Samples==128 &&
            committed[2].Row.Peak==null && committed.Select(v=>v.Row.Batch).Distinct().Count()==1,"sweep missed port and batch");
        using var cancel=new CancellationTokenSource();
        committed.Clear();
        try
        {
            LatencyRunner.Measure([[routes[0]]],false,3,-24,0,v=>v,_=>d,(r,t)=>{Simulate(r,d);return Task.CompletedTask;},
                _=>{},rows=>{committed.AddRange(rows);cancel.Cancel();},cancel.Token).GetAwaiter().GetResult();
            Check(false,"did not cancel");
        }
        catch(OperationCanceledException) { Check(committed.Count==1,"retain completed rounds"); }
        Console.WriteLine("Latency callback, routing, sweep, cancellation, reports and storage PASS");
    }

    static void LatencyUi(MainWindow main,Action<FrameworkElement> set,Action<string,int,int> render)
    {
        var d=Card();
        int calls=0;
        var window=new LatencyWindow(main,d,(wanted,rateChange)=>
        {
            calls++;
            if (wanted.Rate==44100) throw new InvalidOperationException("模拟拒绝");
            return wanted with {InputReport=200,OutputReport=160};
        });
        set((FrameworkElement)window.Content);
        ComboBox Box(string name)=>(ComboBox)window.FindName(name);
        int Value(string name)=>(int)Box(name).SelectedItem;
        var clear=(Button)window.FindName("ClearHistory");
        Check(Value("Level")==-6 && Value("Repeats")==1 && !clear.IsEnabled,"latency defaults");
        Box("OutRate").SelectedItem=96000;
        Check(calls==1 && Value("InRate")==96000 && Value("OutRate")==96000,"immediate duplex rate");
        Box("InRate").SelectedItem=44100;
        Check(calls==2 && Value("InRate")==96000 && Value("OutRate")==96000,"rejected rate rollback");
        Box("InRate").SelectedItem=48000;
        Check(calls==3 && Value("InRate")==48000 && Value("OutRate")==48000,"input applies duplex rate");
        var groups=(ComboBox)window.FindName("GroupCount");
        groups.SelectedItem=3;
        var routes=Enumerable.Range(0,3).Select(i=>Pair(d,i)).ToArray();
        var round=new LatencyRound(routes,-6);
        Simulate(round,d);
        var batch=Guid.NewGuid();
        for(int j=1;j<=Value("Repeats");j++)
            window.Commit(routes.Select(r=>
            {
                var a=round.Analyze(r);
                return new LatencyResult(LatencyRow.From(r,batch,j,false,-6,a),a);
            }).ToArray());
        render("tests/latency.png",1160,780);
        Check(clear.IsEnabled,"clear after measurement");
        window.ClearRecords();
        Check(!clear.IsEnabled && !((Button)window.FindName("SaveCsv")).IsEnabled &&
            ((DataGrid)window.FindName("History")).Items.Count==0 && ((TextBlock)window.FindName("TimeValue")).Text=="—","clear UI");
        Console.WriteLine("Latency UI defaults, immediate rate change, rollback and clear PASS");
        groups.SelectedItem=10;
        render("tests/latency-small.png",924,641);
        window.Close();
    }

    // Opt-in silent ASIO check. Never send a probe or read/write the user's log.
    static void LatencyRateHardware(string name)
    {
        var app=new App();
        var main=new MainWindow();
        var original=main.Describe(name);
        Console.WriteLine($"Initial {name} {original.Rate} Hz, {original.Frames} frames");
        var window=new LatencyWindow(main,original);
        ComboBox Box(Window w,string key)=>(ComboBox)w.FindName(key);
        void SetRate(string side,int rate,bool shared)
        {
            Box(window,side).SelectedItem=rate;
            Thread.Sleep(400);
            var live=main.Describe(name);
            string message=((TextBlock)window.FindName("Status")).Text;
            Console.WriteLine($"{side} {rate} -> hardware {live.Rate} Hz, {live.Frames} frames. {message}");
            Check(live.Rate==rate && (int)Box(window,"InRate").SelectedItem==rate && (int)Box(window,"OutRate").SelectedItem==rate,"hardware rate");
            if(shared) Check((string)Box(main,"InRate").SelectedItem==$"{rate} Hz" &&
                (string)Box(main,"OutRate").SelectedItem==$"{rate} Hz","main window rate");
        }
        try
        {
            int other=original.Rates.First(n=>n!=original.Rate && (n==44100 || n==48000));
            SetRate("OutRate",other,false);
            Box(main,"InDriver").SelectedItem=name;
            Box(main,"OutDriver").SelectedItem=name;
            SetRate("InRate",original.Rate,true);
            SetRate("OutRate",other,true);
        }
        finally
        {
            try
            {
                main.ApplyLatencySetting(original,false);
                var final=main.Describe(name);
                Check(final.Rate==original.Rate && final.Frames==original.Frames,"hardware restore");
                Console.WriteLine($"Restored {final.Rate} Hz, {final.Frames} frames");
            }
            finally { window.Close(); main.Close(); }
        }
        Console.WriteLine("Latency hardware rate PASS");
    }
}
