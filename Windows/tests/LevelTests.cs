using APTool;
using NAudio.Wave.Asio;
using System.Windows.Controls;

partial class Verify
{
    // Exercise the same independent per-channel ASIO buffers as the running app.
    static unsafe Reading[] InputLevels(double amplitude,int rate=44100,double hz=1000,double phase=0)
    {
        AsioSampleType[] types=[AsioSampleType.Int32LSB,AsioSampleType.Float32LSB,
            AsioSampleType.Float64LSB,AsioSampleType.Int16LSB,AsioSampleType.Int24LSB];
        const int frames=2048;
        var path=new SignalPath(rate,frames,types,[]);
        var inputs=types.Select((t,i)=>new Capture(i,rate,t)).ToArray();
        var data=new byte[types.Length*frames*8];
        var sine=new double[frames];
        var clipped=new double[frames];
        fixed(byte* p=data)
        {
            var pointers=new nint[types.Length];
            for(int i=0;i<pointers.Length;i++) pointers[i]=(nint)(p+i*frames*8);
            for(int pos=0;pos<inputs[0].Analyzer.Size;pos+=frames)
            {
                for(int i=0;i<frames;i++)
                {
                    sine[i]=amplitude*Math.Sin(Math.Tau*hz*(pos+i)/rate+phase);
                    clipped[i]=Math.Clamp(sine[i],-1,1);
                }
                for(int i=0;i<types.Length;i++)
                    Pcm.Encode(i==1 || i==2 ? sine : clipped,pointers[i],types[i]);
                path.Process(pointers,[],inputs,null);
            }
        }
        return inputs.Select(c=>c.Read(true)!.Value).ToArray();
    }

    static void VerifyInputLevels()
    {
        var input=InputLevels(2);
        Console.WriteLine($"44.1k 1kHz 2FS: Int32 {input[0]}, Float32 {input[1]}");
        Check(Math.Abs(input[0].Level-1.942366)<.0001,"clipped sine RMS");
        foreach(var (amplitude,rate,hz,phase) in new[]{
            (2.0,44100,1000.0,0.0),(2.0,48000,1000.0,.1),(4.0,44100,997.37,1.3),
            (1.5,96000,1000.0,.7),(8.0,192000,1000.0,.2)})
        {
            double expected=20*Math.Log10(amplitude);
            var channels=InputLevels(amplitude,rate,hz,phase);
            foreach(int i in new[]{1,2})
            {
                var r=channels[i];
                Check(!r.Clipped && r.SineEstimate==null && Math.Abs(r.Level-expected)<.0001 && r.Peak>1,
                    $"float over-range {rate} {r}");
            }
            foreach(int i in new[]{0,3,4})
            {
                var r=channels[i];
                Check(r.Clipped && r.Peak<=1 && r.SineEstimate is double db && Math.Abs(db-expected)<.003,
                    $"clipped sine {amplitude} {rate} {i} {r}");
            }
        }
        foreach(var r in InputLevels(1,48000))
            Check(!r.Clipped && r.SineEstimate==null && Math.Abs(r.Level)<.002,"full scale sine");
        var analyzer=new Analyzer(44100);
        var x=new double[analyzer.Size];
        var random=new Random(22);
        foreach(int k in new[]{0,1,2,3})
        {
            for(int i=0;i<x.Length;i++)
            {
                double a=Math.Tau*1000*i/44100;
                x[i]=k switch {
                    0=>Math.Sin(a)>0 ? 1 : -1,
                    1=>Math.Clamp(4*random.NextDouble()-2,-1,1),
                    2=>Math.Clamp(2*Math.Sin(a)+.15*Math.Sin(2.1*a),-1,1),
                    _=>1
                };
            }
            var r=analyzer.Measure(x,true);
            Check(r.Clipped && r.SineEstimate==null,$"no false estimate {k}: {r}");
        }
        for(int i=0;i<x.Length;i++) x[i]=1e200*Math.Sin(Math.Tau*1000*i/44100);
        var extreme=analyzer.Measure(x);
        Check(Math.Abs(extreme.Level-4000)<.001 && Math.Abs(extreme.Frequency-1000)<.01,"Float64 overflow");
        Console.WriteLine("Mixed ASIO input, over-range float, clipping and fitted sine PASS");
    }

    static void RenderLevels(MainWindow window,Action<string,int,int> render)
    {
        var chart=(Meter)window.FindName("Chart");
        var label=(TextBlock)window.FindName("SourceName");
        label.Text="ASIO Test   /   2 路   /   Int32 · Float32";
        var input=InputLevels(2);
        chart.Configure([4,5],true);
        chart.Set([input[0],input[1]]);
        Check(chart.LevelUpper==20,"positive level range");
        render("tests/levels.png",1154,727);
        chart.Configure(Enumerable.Range(0,16).ToArray(),true);
        chart.Set(Enumerable.Range(0,16).Select(i=>(Reading?)input[i%2]).ToArray());
        render("tests/levels-small.png",944,626);
        chart.Set([..Enumerable.Repeat<Reading?>(new Reading(46,1000,0,false),16)]);
        Check(chart.LevelUpper==60,"expand to signal");
        chart.Configure([]);
        label.Text="等待输入";
    }
}
