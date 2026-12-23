using System.Numerics;

namespace APTool;

internal record LatencyMatch(int? Samples, double Peak, double Noise, double Quality, string Note,
    double[] Curve, double SpanMs);

internal static class LatencyDsp
{
    public static double Db(double value) => 20*Math.Log10(Math.Max(value,1e-7));

    // Same time-domain reference on both clocks, including unlike sample rates.
    public static double[] Probe(int rate, int commonRate, int? code, double level = 0)
    {
        double duration = code.HasValue ? .112 : .04;
        double gain = Math.Pow(10,level/20);
        double slope = (Math.Min(10000,.4*commonRate)-350)/duration;
        double chips = Math.Min(18000,.65*commonRate);
        var symbols = new double[code.HasValue ? (int)(chips*duration)+3 : 0];
        ulong state = unchecked((ulong)(code.GetValueOrDefault()+1)*0x9E3779B97F4A7C15ul);
        for (int j=0;j<symbols.Length;j++)
        {
            state ^= state >> 12;
            state ^= state << 25;
            state ^= state >> 27;
            symbols[j] = unchecked(state*2685821657736338717ul) >> 63 == 0 ? -1 : 1;
        }
        var result = new double[(int)Math.Round(rate*duration)];
        for (int i=0;i<result.Length;i++)
        {
            double t = (double)i/rate;
            double edge = Math.Min(1,Math.Min(t,duration-t)/.003);
            if (code.HasValue)
            {
                double x=t*chips;
                int k=(int)x;
                double f=.5-.5*Math.Cos(Math.PI*(x-k));
                result[i]=gain*edge*(symbols[k]+(symbols[k+1]-symbols[k])*f);
            }
            else result[i]=gain*(.5-.5*Math.Cos(Math.PI*edge))*Math.Sin(Math.Tau*t*(350+slope*t/2));
        }
        return result;
    }

    public static LatencyMatch Analyze(double[] audio, int start, int rate, double[] reference)
    {
        int before=rate/8, n=rate+reference.Length;
        if (start<before || start+n>audio.Length) throw new InvalidOperationException("设备时钟未对齐，请重试");
        double noise=0, mean=0, raw=0;
        foreach (var x in audio.AsSpan(start-before,before)) noise+=x*x;
        noise=Db(Math.Sqrt(noise/before));
        var data=audio.AsSpan(start,n);
        foreach (var x in data) { mean+=x; raw=Math.Max(raw,Math.Abs(x)); }
        mean/=n;
        if (!double.IsFinite(mean+noise)) throw new InvalidOperationException("输入信号无效");
        if (raw<1e-7) return new(null,Db(raw),noise,0,"输入过低，请检查回环接线和增益",[],1000);

        // Valid lags 0..rate need no wrap-around samples. Conjugate the product
        // so a third forward transform yields the real inverse after scaling.
        int size=(int)BitOperations.RoundUpToPowerOf2((uint)n);
        var a=new Complex[size];
        var b=new Complex[size];
        for (int i=0;i<n;i++) a[i]=data[i]-mean;
        double energy=0;
        for (int i=0;i<reference.Length;i++) { b[i]=reference[i]; energy+=reference[i]*reference[i]; }
        Analyzer.Fft(a);
        Analyzer.Fft(b);
        for(int i=0;i<size;i++) a[i]=Complex.Conjugate(a[i])*b[i];
        Analyzer.Fft(a);
        double magnitude=0, power=0;
        int best=0;
        for(int i=0;i<=rate;i++)
        {
            double value=Math.Abs(a[i].Real)/size;
            if (value>magnitude) { magnitude=value; best=i; }
            power+=value*value;
        }
        double peak=0, signal=0;
        foreach(var x in data.Slice(best,reference.Length))
        {
            peak=Math.Max(peak,Math.Abs(x-mean));
            signal+=(x-mean)*(x-mean);
        }
        double quality=Math.Min(1,magnitude/Math.Sqrt(Math.Max(1e-24,energy*signal)));
        double minimum=reference.Length>rate*.05 ? .22 : .16;
        string note="";
        bool valid=false;
        if (Db(raw)<-85) note="输入过低，请检查回环接线、通道和增益";
        else if (quality<minimum || magnitude<7*Math.Sqrt(power/(rate+1)) || Db(magnitude/energy)<-90)
            note="未检测到可靠回传，请检查路由或降低底噪";
        else
        {
            valid=true;
            if (raw>=.999) note="疑似削波，请降低增益复测";
            else if (Db(peak)<-60) note="回传较弱";
            else if (Db(peak)-noise<12) note="底噪偏高";
            for (int i=0;i<=rate;i++)
                if (Math.Abs(i-best)>rate/1000 && Math.Abs(a[i].Real)>.82*magnitude*size)
                { note="存在多个相近峰值，请检查监听路由"; break; }
            if (a[best].Real<0) note=note.Length==0 ? "反相回传" : note+" · 反相";
        }
        int end=valid ? Math.Min(rate,Math.Max(rate/40,best*3/2)) : rate;
        var curve=new double[Math.Min(720,end+1)];
        for(int i=0;i<=end;i++)
        {
            int index=i*curve.Length/(end+1);
            curve[index]=Math.Max(curve[index],Math.Abs(a[i].Real)/size/Math.Max(magnitude,1e-12));
        }
        return new(valid ? best : null,Db(valid ? peak : raw),noise,quality,note,curve,end*1000.0/rate);
    }
}
