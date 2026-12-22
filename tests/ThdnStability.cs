using APTool;
using NAudio.Wave.Asio;

partial class Verify
{
    // Digital test vectors only. No device opened, no audio routed to outputs.
    static void ThdnStability()
    {
        Console.WriteLine("24-bit PCM, -6 dBFS fundamental, H3 -100 dBc, 32 phases");
        Console.WriteLine("rate   tone     min/max (dB)            +50 ppm tone   one skipped sample (dB)");
        foreach(int rate in new[]{44100,48000,88200,96000,176400,192000})
        foreach(double hz in new[]{1000.0,997.37})
        {
            var analyzer=new Analyzer(rate,AsioSampleType.Int24LSB);
            var x=new double[analyzer.Size];
            double gain=Math.Pow(10,-6.0/20), step=Math.Tau*hz/rate;
            double Measure(double phase,bool skip,double scale=1)
            {
                for(int i=0;i<x.Length;i++)
                {
                    double t=phase+step*scale*(i+(skip && i>=x.Length/2 ? 1 : 0));
                    double v=gain*(Math.Sin(t)+1e-5*Math.Sin(3*t));
                    x[i]=Math.Round(v*8388608)/8388608;
                }
                var result=analyzer.Measure(x);
                return 20*Math.Log10(result.Ratio);
            }
            var baseline=Enumerable.Range(0,32).Select(i=>Measure(i*Math.Tau/32,false)).ToArray();
            double drop=Measure(0,true),offset=Measure(0,false,1.00005);
            Console.WriteLine($"{rate,6} {hz,7:F2} {baseline.Min(),11:F4} {baseline.Max(),11:F4} {offset,12:F4} {drop,14:F2}");
            Check(baseline.All(y=>Math.Abs(y+100)<.1),"fixed harmonic level");
            Check(Math.Abs(offset+100)<.1,"constant frequency offset");
            Check(drop>-65,"single-sample discontinuity must remain visible");
        }
    }
}
