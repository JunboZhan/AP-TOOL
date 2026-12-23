using APTool;
using NAudio.Wave.Asio;
using System.IO;
using System.Numerics;

partial class Verify
{
    static unsafe void Sources()
    {
        const int n = 1024;
        var format = AsioSampleType.Int32LSB;
        var path = new SignalPath(48000,n,[],[format,format]);
        int[] samples = new int[n*2];
        fixed (int* p = samples)
        {
            nint[] outs = [(nint)p,(nint)(p+n)];
            int code = unchecked((int)0xA1B2C3D4);
            path.Process([],outs,null,new Tone([0,1],1000,-20,true,Signal.Constant,code));
            Check(samples.All(i=>i==code),"hex bit exact");
            Check(TracePlot.Amplitude(code/2147483648.0,"Hex")=="A1B2C3D4","hex label");
            path.Process([],outs,null,new Tone([0,1],1000,-20,false,Signal.Constant,code));
            Check(samples.All(i=>i==0),"hex muted");
            path.Process([],outs,null,new Tone([0],1000,-20,true,Signal.Square));
            Check(samples.Skip(300).Take(n-300).Distinct().Count()==2 && samples.Skip(n).All(i=>i==0),"square");
            path.Process([],outs,null,new Tone([0],1000,-20,true,Signal.Noise));
            Check(samples.Take(n).Distinct().Count()>1000 && samples.All(i=>Math.Abs(i)<215000000),"noise");

            string file = Path.Combine(Path.GetTempPath(),$"test-{Guid.NewGuid()}.wav");
            try
            {
                using (var w = new BinaryWriter(File.Create(file)))
                {
                    w.Write("RIFF"u8); w.Write(52); w.Write("WAVEfmt "u8); w.Write(16);
                    w.Write((short)1); w.Write((short)2); w.Write(24000); w.Write(96000);
                    w.Write((short)4); w.Write((short)16); w.Write("data"u8); w.Write(16);
                    foreach (short v in new short[]{0,16384,0,-16384}) { w.Write(v); w.Write((short)-v); }
                }
                var fileTone = new Tone([0,1],1000,0,true,Signal.File,File:Clip.Load(file));
                path.Process([],outs,null,fileTone);
                Check(samples[512]==0 && samples[513]==536870912 && samples[514]==1073741824,"resample and loop WAV");
                Check(samples[514+n]==-samples[514],"file stereo mapping");
                var separate = new Tone([0,1],1000,0,true,Signal.File,File:fileTone.File,
                    Independent:[new(1000,-6.02059991328),new(1000,0)]);
                path.Process([],outs,null,separate);
                Check(Math.Abs(2L*samples[514]+samples[514+n])<=2,"separate file gains, aligned playback");
            }
            finally { File.Delete(file); }
        }
        for (int i=0; i<Spectrum.Windows.Length; i++)
        {
            var signal = Enumerable.Range(0,4096).Select(j=>.1*Math.Sin(Math.Tau*j*85/4096)).ToArray();
            new Spectrum(4096,i).Transform(signal);
            Check(Math.Abs(signal[85]+20)<.0001, $"FFT window {i}");
        }
        CheckWindows();
        Console.WriteLine("Sources and FFT windows PASS");
    }

    static void CheckWindows()
    {
        string[] expected = ["AP-Equiripple", "Blackman-Harris 3-term", "Blackman-Harris 4-term",
            "Dolph-Chebyshev 150 dB", "Dolph-Chebyshev 200 dB", "Dolph-Chebyshev 250 dB",
            "Flat Top", "Hann", "None"];
        Check(Spectrum.Windows.Take(9).SequenceEqual(expected),"AP window choices");
        foreach (int n in new[]{256,4096,32768,131072})
        foreach (int index in new[]{0,3,4,5})
        {
            var window = new Spectrum(n,index);
            var weights = window.Coefficients;
            int factor = n <= 4096 ? 128 : 4;
            var response = new Complex[n*factor];
            for (int i=0; i<n; i++) response[i] = weights[i];
            Analyzer.Fft(response);
            double Db(double v) => 20*Math.Log10(v/response[0].Magnitude);
            int nullBin = 1;
            while (nullBin < response.Length/2 && response[nullBin].Magnitude > response[nullBin+1].Magnitude) nullBin++;
            double peak = 0;
            for (int i=nullBin; i<response.Length/2; i++) peak = Math.Max(peak,response[i].Magnitude);
            double depth = Db(peak), scallop = Db(response[factor/2].Magnitude);
            Console.WriteLine($"{n} {Spectrum.Windows[index]}: first null ~{(double)nullBin/factor:F3}, sidelobes {depth:F3} dB, half bin {scallop:F3} dB");
            if (index == 0)
            {
                Check(Math.Abs(scallop+.5)<.05 && Math.Abs((double)nullBin/factor-6)<.5,"AP main lobe");
                Check(Math.Abs(depth+147)<(factor>4?1:4),"AP sidelobe");
            }
            else Check(Math.Abs(depth+50*index)<1,"Dolph-Chebyshev sidelobe");
        }
    }

    static Capture[] TestChannels()
    {
        var random = new Random(77);
        var captures = new[]{ new Capture(0,48000), new Capture(1,48000) };
        for (int j=0;j<2;j++)
        {
            var data = Enumerable.Range(0,131072).Select(i=>
                (.7-j*.3)*Math.Sin(Math.Tau*i*1000/48000+.5*j)
                +.00025*Math.Cos(Math.Tau*i*(j+2)*1000/48000)
                +.000001*(random.NextDouble()-.5)).ToArray();
            captures[j].Push(data,0);
        }
        return captures;
    }
}
