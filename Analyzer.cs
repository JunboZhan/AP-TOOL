using System.Numerics;
using NAudio.Wave.Asio;

namespace APTool;

public readonly record struct Reading(double Level, double Frequency, double Ratio, bool Clipped)
{
    public double Peak { get; init; }
    public double? SineEstimate { get; init; }
}

public sealed class Analyzer
{
    private readonly double rate;
    private readonly Complex[] bins;
    private readonly double[] weights;
    private readonly double weightSum;
    private readonly double rail;
    private readonly bool floating;
    private double[]? scaled;
    public int Size => bins.Length;

    public Analyzer(double sampleRate,AsioSampleType format=AsioSampleType.Float64LSB)
    {
        rate = sampleRate;
        floating=Pcm.Floating(format);
        // Include 24-bit audio aligned in an Int32 container and the positive
        // rail of asymmetric two's-complement PCM.
        rail=format==AsioSampleType.Int16LSB ? 32767.0/32768 : 1-1.0/8388608;
        int n = (int)BitOperations.RoundUpToPowerOf2((uint)(rate * .30));
        bins = new Complex[n];
        weights = new double[n];
        for (int i = 0; i < n; i++)
        {
            double a = Math.Tau * i / n;
            weights[i] = .35875 - .48829 * Math.Cos(a) + .14128 * Math.Cos(2 * a) - .01168 * Math.Cos(3 * a);
            weightSum += weights[i];
        }
    }

    // Blackman-Harris weighting suppresses leakage. Fit a continuous-frequency
    // sine in the time domain so non-bin-centred fundamentals are removed too.
    public Reading Measure(double[] x, bool levelOnly = false)
    {
        int n = Size;
        if (x.Length != n) throw new ArgumentException(nameof(x));
        double dc = 0, power = 0, peak=0;
        int adjacent=0;
        bool previous=false;
        for (int i = 0; i < n; i++)
        {
            double magnitude=Math.Abs(x[i]);
            peak=Math.Max(peak,magnitude);
            bool atRail=magnitude>=rail && magnitude<=1;
            if (atRail && previous) adjacent++;
            previous=atRail;
        }
        // A float over 1 FS is a valid sample. Keep the absolute gain even
        // when squaring extreme Float64 samples would overflow or underflow.
        bool clip=peak<=1 && adjacent>=Math.Max(3,n/100);
        double offsetDb=0;
        if (floating && (peak>1e100 || peak is >0 and <1e-100))
        {
            scaled??=new double[n];
            for(int i=0;i<n;i++) scaled[i]=x[i]/peak;
            x=scaled;
            offsetDb=20*Math.Log10(peak);
        }
        for(int i=0;i<n;i++) dc+=weights[i]*x[i];
        dc /= weightSum;
        for (int i = 0; i < n; i++)
        {
            double y = x[i] - dc;
            bins[i] = weights[i] * y;
            power += y * bins[i].Real;
        }
        double level = 10 * Math.Log10(2 * power / weightSum)+offsetDb;
        Reading noTone = new(level, double.NaN, double.NaN, clip) { Peak=peak };
        if ((levelOnly && !clip) || level < -145 || !double.IsFinite(level)) return noTone;

        Fft(bins);
        int k = 1;
        for (int i = 2; i < n / 2; i++)
            if (Magnitude2(bins[i]) > Magnitude2(bins[k])) k = i;
        if (k < 5 || k >= n / 2 - 4 || Magnitude2(bins[k]) < .04 * weightSum * power)
            return noTone;
        double left = Math.Log(bins[k - 1].Magnitude), right = Math.Log(bins[k + 1].Magnitude);
        double f = k + .5 * (left - right) / (left + right - 2 * Math.Log(bins[k].Magnitude));

        // Frequency is in cycles per window. Centre time to decouple phase and slope.
        double residual = 0;
        for (int iteration = 0; iteration < 4; iteration++)
        {
            double ss = 0, cc = 0, sc = 0, ys = 0, yc = 0;
            double step = Math.Tau * f / n;
            var (ds, dcStep) = Math.SinCos(step);
            var (sin, cos) = Math.SinCos(-Math.PI * f);
            for (int i = 0; i < n; i++)
            {
                double ws = weights[i] * sin, wc = weights[i] * cos;
                ss += sin * ws;
                cc += cos * wc;
                sc += sin * wc;
                ys += (x[i] - dc) * ws;
                yc += (x[i] - dc) * wc;
                (sin, cos) = (sin * dcStep + cos * ds, cos * dcStep - sin * ds);
            }
            double det = ss * cc - sc * sc;
            double a = (cc * ys - sc * yc) / det, b = (ss * yc - sc * ys) / det;
            double slope = 0, norm = 0, offset = 0;
            residual = 0;
            (sin, cos) = Math.SinCos(-Math.PI * f);
            for (int i = 0; i < n; i++)
            {
                double error = x[i] - dc - a * sin - b * cos;
                offset += weights[i] * error;
                double derivative = (a * cos - b * sin) * (Math.Tau / n * i - Math.PI);
                residual += weights[i] * error * error;
                slope += weights[i] * error * derivative;
                norm += weights[i] * derivative * derivative;
                (sin, cos) = (sin * dcStep + cos * ds, cos * dcStep - sin * ds);
            }
            double correction = slope / norm;
            if (iteration == 3 || (iteration > 0 && Math.Abs(correction) < 1e-10)) break;
            dc += offset / weightSum;
            f += correction;
        }
        if (!double.IsFinite(f) || residual > .90 * power) return noTone;
        return new(level, f * rate / n, Math.Sqrt(residual / power), clip)
        {
            Peak=peak,
            SineEstimate=clip ? EstimateClippedSine(x,f) : null
        };
    }

    // Only a diagnostic for hard-limited, steady sine waves. Never substitute
    // the fitted amplitude for the measured RMS, spectrum or THD+N.
    private static double? EstimateClippedSine(double[] x,double cycles)
    {
        var (ds,dc)=Math.SinCos(Math.Tau*cycles/x.Length);
        double sin=0,cos=1,ss=0,cc=0,sc=0,sy=0,cy=0,yy=0;
        int count=0;
        foreach(double sample in x)
        {
            if (Math.Abs(sample)<.999)
            {
                ss+=sin*sin;
                cc+=cos*cos;
                sc+=sin*cos;
                sy+=sin*sample;
                cy+=cos*sample;
                yy+=sample*sample;
                count++;
            }
            (sin,cos)=(sin*dc+cos*ds,cos*dc-sin*ds);
        }
        double det=ss*cc-sc*sc;
        if (count<Math.Max(48,x.Length/100) || det<1e-5*count*count || yy<.01*count) return null;
        double a=(cc*sy-sc*cy)/det,b=(ss*cy-sc*sy)/det;
        double gain=Math.Sqrt(a*a+b*b);
        if (!(gain>1.001) || yy-a*sy-b*cy>yy*.0001) return null;

        // Require a match on both plateaus as well as on the sloping edges.
        sin=0;
        cos=1;
        double error=0;
        foreach(double sample in x)
        {
            double delta=sample-Math.Clamp(a*sin+b*cos,-1,1);
            error+=delta*delta;
            (sin,cos)=(sin*dc+cos*ds,cos*dc-sin*ds);
        }
        return error<=x.Length*.000025 ? 20*Math.Log10(gain) : null;
    }

    private static double Magnitude2(Complex x) => x.Real * x.Real + x.Imaginary * x.Imaginary;

    // Recursively multiplying the rotation factor can bury -250 dB sidelobes
    // under accumulated roundoff. Reuse direct evaluations across channels.
    private static readonly System.Collections.Concurrent.ConcurrentDictionary<int,Complex[]> Roots = new();

    internal static void Fft(Complex[] x)
    {
        int n = x.Length;
        var roots = Roots.GetOrAdd(n,static length =>
        {
            var table = new Complex[length/2];
            for (int i = 0; i < table.Length; i++)
                table[i] = Complex.FromPolarCoordinates(1,-Math.Tau*i/length);
            return table;
        });
        for (int i = 1, j = 0; i < n; i++)
        {
            int bit = n >> 1;
            for (; (j & bit) != 0; bit >>= 1) j ^= bit;
            j |= bit;
            if (i < j) (x[j], x[i]) = (x[i], x[j]);
        }
        for (int size = 2; size <= n; size <<= 1)
        {
            int stride = n / size;
            for (int i = 0; i < n; i += size)
            {
                int k = 0;
                for (int j = i; j < i + size / 2; j++)
                {
                    var b = x[j + size / 2] * roots[k];
                    x[j + size / 2] = x[j] - b;
                    x[j] += b;
                    k += stride;
                }
            }
        }
    }
}
