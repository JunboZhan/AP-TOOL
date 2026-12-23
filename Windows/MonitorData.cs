using System.Numerics;

namespace APTool;

internal sealed class Spectrum
{
    public static readonly string[] Windows =
    [
        "AP-Equiripple", "Blackman-Harris 3-term", "Blackman-Harris 4-term",
        "Dolph-Chebyshev 150 dB", "Dolph-Chebyshev 200 dB", "Dolph-Chebyshev 250 dB",
        "Flat Top", "Hann", "None", "Hamming", "Blackman"
    ];
    private readonly Complex[] bins;
    private readonly double[] weights;
    internal ReadOnlySpan<double> Coefficients => weights;
    private readonly double sum;

    public Spectrum(int size,int window)
    {
        bins = new Complex[size];
        weights = new double[size];
        switch (Windows[window])
        {
            case "AP-Equiripple":
                // Approximate the APx 4.5 manual (p. 496): ~12 bins, first sidelobe
                // near -147 dB and ~0.5 dB scalloping. Two short moving averages
                // smooth the Chebyshev endpoints and reduce distant sidelobes.
                Chebyshev(144.15, 1 + (int)Math.Round(.05*size));
                break;
            case "Dolph-Chebyshev 150 dB": Chebyshev(150); break;
            case "Dolph-Chebyshev 200 dB": Chebyshev(200); break;
            case "Dolph-Chebyshev 250 dB": Chebyshev(250); break;
            case "Blackman-Harris 3-term": Cosine(.42323,-.49755,.07922); break;
            case "Blackman-Harris 4-term": Cosine(.35875,-.48829,.14128,-.01168); break;
            case "Flat Top": Cosine(.21557895,-.41663158,.277263158,-.083578947,.006947368); break;
            case "Hann": Cosine(.5,-.5); break;
            case "None": Array.Fill(weights,1); break;
            case "Hamming": Cosine(.54,-.46); break;
            case "Blackman": Cosine(.42,-.5,.08); break;
            default: throw new ArgumentOutOfRangeException(nameof(window));
        }
        sum = weights.Sum();
    }

    private void Cosine(params double[] terms)
    {
        for (int i = 0; i < weights.Length; i++)
        {
            double angle = Math.Tau*i/weights.Length;
            weights[i] = terms[0];
            for (int j = 1; j < terms.Length; j++) weights[i] += terms[j]*Math.Cos(j*angle);
        }
    }

    // Synthesize a symmetric N-point window from its sampled zero-phase
    // response. All supported FFT lengths are even powers of two.
    private void Chebyshev(double attenuation, int smoothLength = 1)
    {
        int n = bins.Length;
        int order = n - 1 - 2*(smoothLength-1);
        double ratio = Math.Pow(10,attenuation/20);
        double sh = Math.Sinh(Math.Acosh(ratio)/(2*order));
        bins[0] = Complex.One;
        bins[n/2] = Complex.Zero;
        for (int k = 1; k < n/2; k++)
        {
            double theta = Math.PI*k/n;
            double s = Math.Sin(theta/2);
            // (cosh(alpha/order)*cos(theta)-1)/2 without cancellation at long lengths.
            double d = sh*sh*Math.Cos(theta)-s*s;
            double response = (d > 0
                ? Math.Cosh(2*order*Math.Asinh(Math.Sqrt(d)))
                : Math.Cos(2*order*Math.Asin(Math.Sqrt(-d)))) / ratio;
            if (smoothLength > 1)
            {
                double box = Math.Sin(smoothLength*theta)/(smoothLength*Math.Sin(theta));
                response *= box*box;
            }
            // Centre at (n-1)/2 and conjugate for the forward transform.
            var bin = Complex.FromPolarCoordinates((k%2 == 0 ? 1 : -1)*response,-theta);
            bins[k] = bin;
            bins[n-k] = Complex.Conjugate(bin);
        }
        Analyzer.Fft(bins);
        for (int i = 0; i < n/2; i++)
            weights[i] = weights[n-1-i] = (bins[i].Real + bins[n-1-i].Real)*.5;
    }

    // Replace the first half of the samples with a one-sided, coherent-gain-corrected spectrum.
    public void Transform(double[] data,bool linear=false)
    {
        int n = bins.Length;
        for (int i = 0; i < n; i++) bins[i] = data[i]*weights[i];
        Analyzer.Fft(bins);
        for (int i = 0; i <= n/2; i++)
        {
            double scale = i == 0 || i == n/2 ? 1 : 2;
            double amplitude=scale*bins[i].Magnitude/sum;
            data[i] = linear ? amplitude : Decibels(amplitude);
        }
    }

    internal static double Decibels(double amplitude) => 20*Math.Log10(Math.Max(1e-16,amplitude));
}

internal record PlotRange(double Rate, bool Fft, double MinX, double MaxX, bool Log, string XUnit, string YUnit, int DbDepth = 180)
{
    public double Map(double x) => Log ? Math.Log(x/MinX)/Math.Log(MaxX/MinX) : (x-MinX)/(MaxX-MinX);
    public double Unmap(double p) => Log ? MinX*Math.Pow(MaxX/MinX,p) : MinX+p*(MaxX-MinX);
}

// Samples remain linear in both monitors, including while the display is paused.
internal record Trace(int Index, double[] Samples, double Origin, double Peak);
internal record Frame(PlotRange Range, Trace[] Lines, double MaxAmplitude);

internal sealed class MonitorData(bool fft, double rate, int a, int b, int c)
{
    internal static readonly double[] Durations = [.1,.15,.2,.5,1,2,3,5,10,20,50,100,200];
    internal static readonly string[] Units = ["FS","%FS","Hex","Int32","Float"];
    internal static readonly string[] Times = ["ms","s","采样点"];
    public int Size { get; } = fft ? 256 << a : (int)Math.Ceiling(rate*Durations[c]/1000);
    private Spectrum? spectrum;
    private double[]? buffer;
    private long lastEnd = -1;

    // Keep full resolution until the viewport is known, including when paused.
    private readonly Dictionary<int,double[][]> buffers = new();
    public Frame? Read((Capture Source,int Index)[] channels, Frame? displayed = null)
    {
        if (channels.Length == 0) return null;
        long end = channels.Min(x=>x.Source.End);
        if (end == lastEnd) return null;
        int count = fft ? Size/2+1 : 2*Size+1+2*ScopeInterpolation.Padding;
        int lookback = fft ? 0 : (int)Math.Ceiling(rate*.050);
        int pre = fft ? 0 : ScopeInterpolation.Padding+Size/2;
        double[] samples = buffer ??= new double[fft ? Size : count+lookback];
        double upper = c == 0 ? Math.Min(20000,rate/2) : rate/2;
        var axes = fft ? new PlotRange(rate,true,c == 2 ? 0 : 20,upper,c != 2,"Hz","dBFS",
            Spectrum.Windows[b] switch { "Dolph-Chebyshev 200 dB" => 220, "Dolph-Chebyshev 250 dB" => 280, _ => 180 })
            : new PlotRange(rate,false,0,rate*Durations[c]/1000,false,Times[a],Units[b]);
        var lines = new Trace[channels.Length];
        double max = 0;
        int start = pre+lookback;
        double origin = pre;
        for (int row = 0; row < channels.Length; row++)
        {
            var (source,index) = channels[row];
            if (!source.Copy(end,samples)) return null;
            if (fft)
            {
                spectrum ??= new Spectrum(Size,b);
                spectrum.Transform(samples,linear:true);
            }
            else if (row == 0)
            {
                // Trigger the whole set from the same rising crossing, preserving relative phase.
                for (int i = start; i >= pre; i--)
                    if (samples[i-1] < 0 && samples[i] >= 0)
                    {
                        start = i;
                        origin += ScopeInterpolation.RisingEdge(samples,i)-i;
                        break;
                    }
            }
            if (!buffers.TryGetValue(index,out var pair))
                buffers[index] = pair = [new double[count], new double[count]];
            var dst = displayed != null && row < displayed.Lines.Length && displayed.Lines[row].Samples == pair[0]
                ? pair[1] : pair[0];
            samples.AsSpan(start-pre,count).CopyTo(dst);
            double peak=0;
            if (fft)
            {
                int first=(int)Math.Ceiling(axes.MinX*Size/rate);
                int last=Math.Min(count-1,(int)Math.Floor(axes.MaxX*Size/rate));
                for(int i=first;i<=last;i++) peak=Math.Max(peak,samples[i]);
            }
            else
            {
                // The readout is the actual sample peak, independent of interpolation.
                for (int i=(int)Math.Ceiling(origin);i<=origin+axes.MaxX;i++)
                    peak=Math.Max(peak,Math.Abs(dst[i]));
                // Include inter-sample peaks when estimating the initial vertical scale.
                for (int i=0; i<Math.Min(Size,64); i++)
                    for (int j=1; j<4; j++)
                        max = Math.Max(max,Math.Abs(ScopeInterpolation.At(samples,start+i+j*.25)));
            }
            max=Math.Max(max,peak);
            lines[row] = new Trace(index,dst,origin,peak);
        }
        lastEnd = end;
        return new Frame(axes,lines,max);
    }
}
