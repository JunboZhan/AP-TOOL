using System.Buffers;

namespace APTool;

internal readonly record struct PeriodicView(ViewAxis Time, ViewAxis Amplitude)
{
    private const double Cycles=6.5;

    public static PeriodicView? Find(Recording audio,bool[] visible,double center,bool opening)
    {
        if (audio.Frames<16 || !visible.Any(x=>x)) return null;
        // A short probe follows local changes. Extend it only for slow cycles.
        double? period=Probe(audio,visible,center,.04);
        if (period==null && audio.Frames>audio.Rate*.04)
            period=Probe(audio,visible,center,.36);
        if (period==null && opening)
        {
            // A recording can contain silence at its midpoint. Use the existing
            // peak index to find an active region without scanning the whole file.
            var (level,step)=audio.Resolution(Math.Max(Recording.Group,audio.Frames/512.0));
            double best=0;
            int active=-1,group=0,groups=(int)((audio.Frames+step-1)/step);
            double Activity(int i,int c)
            {
                var p=audio.AtGroup(i,c,level);
                return (double)p.High-p.Low;
            }
            for (int i=0;i<groups;i++)
            {
                for (int c=0;c<audio.Count;c++)
                {
                    if (!visible[c]) continue;
                    double x=(i+.5)*step;
                    double score=Activity(i,c)/(1+Math.Abs(x-center)/audio.Frames);
                    if (score>best) { best=score; group=i; active=c; }
                }
            }
            if (active>=0)
            {
                int left=group,right=group;
                while (left>0 && Activity(left-1,active)>best*.08) left--;
                while (right+1<groups && Activity(right+1,active)>best*.08) right++;
                double position=(left+right+1)*.5*step;
                if (Math.Abs(position-center)>1)
                {
                    center=position;
                    period=Probe(audio,visible,center,.04) ?? Probe(audio,visible,center,.36);
                }
            }
        }
        if (period==null) return null;

        double span=Math.Min(audio.Frames,Cycles*period.Value);
        double margin=Math.Min(ScopeInterpolation.Padding,(audio.Frames-span)*.5);
        var time=new ViewAxis(center-span*.5,span).Limit(margin,audio.Frames-margin);
        return new PeriodicView(time,FitAmplitude(audio,visible,time));
    }

    private static double? Probe(Recording audio,bool[] visible,double center,double seconds)
    {
        int n=(int)Math.Min(audio.Frames,Math.Ceiling(audio.Rate*seconds));
        if (n<16) return null;
        long start=Math.Clamp((long)center-n/2,0,audio.Frames-n);
        var samples=ArrayPool<float>.Shared.Rent(n*audio.Count);
        var crossings=ArrayPool<double>.Shared.Rent(n/2+1);
        try
        {
            audio.Read(start,samples.AsSpan(0,n*audio.Count));
            for (int c=0;c<audio.Count;c++)
            {
                if (!visible[c]) continue;
                double? period=Estimate(samples,n,audio.Count,c,crossings);
                if (period.HasValue)
                {
                    // A long probe can include a nearby tone even when the
                    // requested point lies in a silent gap. Check the point too.
                    int radius=(int)Math.Ceiling(period.Value);
                    int local=(int)(center-start);
                    float min=float.PositiveInfinity,max=float.NegativeInfinity;
                    for (int i=Math.Max(0,local-radius);i<Math.Min(n,local+radius);i++)
                    {
                        float v=samples[i*audio.Count+c];
                        min=Math.Min(min,v);
                        max=Math.Max(max,v);
                    }
                    if (max-min>1e-8) return period;
                }
            }
            return null;
        }
        finally
        {
            ArrayPool<float>.Shared.Return(samples);
            ArrayPool<double>.Shared.Return(crossings);
        }
    }

    private static double? Estimate(float[] data,int n,int stride,int ch,double[] crossings)
    {
        double mean=0;
        for (int i=0;i<n;i++) mean+=data[i*stride+ch];
        mean/=n;
        double energy=0;
        for (int i=0;i<n;i++)
        {
            double v=data[i*stride+ch]-mean;
            energy+=v*v;
        }
        double rms=Math.Sqrt(energy/n);
        if (rms<1e-8) return null;
        int count=0;
        double previous=data[ch]-mean;
        bool armed=false;
        for (int i=1;i<n;i++)
        {
            double v=data[i*stride+ch]-mean;
            if (previous<-.01*rms) armed=true;
            if (armed && previous<0 && v>=0)
            {
                crossings[count++]=i-v/(v-previous);
                armed=false;
            }
            previous=v;
        }

        // A complex periodic signal may cross its mean more than once per cycle.
        // Reject irregular intervals and verify that the waveform itself repeats.
        for (int skip=1;skip<=8 && count>=4*skip;skip++)
        {
            int points=(count-1)/skip+1;
            double middle=(points-1)*.5, sum=0, slope=0;
            for (int j=0;j<points;j++)
            {
                double x=crossings[j*skip];
                sum+=x;
                slope+=(j-middle)*x;
            }
            double period=12*slope/(points*((double)points*points-1));
            if (period<2 || period>n/3.8) continue;
            double error=0;
            for (int j=0;j<points;j++)
            {
                double d=crossings[j*skip]-sum/points-(j-middle)*period;
                error+=d*d;
            }
            if (Math.Sqrt(error/points)>Math.Max(.4,.045*period)) continue;

            // At high frequencies use a nearby whole-sample multiple of the
            // period, so fractional-sample timing does not reject a clean tone.
            double lag=period;
            if (period<8)
                for (int m=2;m<=8 && m*period<=n*.5;m++)
                    if (Math.Abs(m*period-Math.Round(m*period))<Math.Abs(lag-Math.Round(lag)))
                        lag=m*period;
            int shift=(int)Math.Round(lag);
            double total=0,difference=0;
            for (int i=shift;i<n;i++)
            {
                double a=data[i*stride+ch]-mean, b=data[(i-shift)*stride+ch]-mean;
                total+=a*a+b*b;
                difference+=(a-b)*(a-b);
            }
            if (total>0 && difference<.24*total) return period;
        }
        return null;
    }

    private static ViewAxis FitAmplitude(Recording audio,bool[] visible,ViewAxis time)
    {
        const int pad=ScopeInterpolation.Padding;
        int first=Math.Max(0,(int)time.Start-pad);
        int count=Math.Min((int)audio.Frames,(int)Math.Ceiling(time.End)+pad+1)-first;
        var raw=ArrayPool<float>.Shared.Rent(count*audio.Count);
        var channel=ArrayPool<double>.Shared.Rent(count);
        try
        {
            audio.Read(first,raw.AsSpan(0,count*audio.Count));
            double low=double.PositiveInfinity,high=double.NegativeInfinity;
            void Include(double v) { low=Math.Min(low,v); high=Math.Max(high,v); }
            for (int c=0;c<audio.Count;c++)
            {
                if (!visible[c]) continue;
                for (int i=0;i<count;i++) channel[i]=raw[i*audio.Count+c];
                for (int i=(int)time.Start-first;i<count && first+i<=Math.Ceiling(time.End);i++)
                    Include(channel[i]);
                // Include peaks between samples, especially close to Nyquist.
                int segments=(int)Math.Clamp(Math.Ceiling(8*time.Span),256,4096);
                for (int i=0;i<=segments;i++)
                {
                    double t=time.At((double)i/segments)-first;
                    if (t>=pad && (int)t+pad<count) Include(ScopeInterpolation.At(channel,t));
                }
            }
            double span=Math.Max(2e-7,(high-low)*1.2);
            return new ViewAxis((low+high-span)/2,span);
        }
        finally
        {
            ArrayPool<float>.Shared.Return(raw);
            ArrayPool<double>.Shared.Return(channel);
        }
    }
}
