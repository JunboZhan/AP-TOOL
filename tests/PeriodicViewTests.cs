using System.IO;
using APTool;
using NAudio.Wave;

partial class Verify
{
    static void VerifyPeriodicView(RecordingPlot plot)
    {
        string file=Path.Combine(Path.GetTempPath(),Guid.NewGuid()+".wav");
        Recording SignalFile(int rate,double seconds,Func<double,double> first,Func<double,double> second)
        {
            float[] data=new float[2*(int)(rate*seconds)];
            for (int i=0;i<data.Length/2;i++)
            {
                data[2*i]=(float)first((double)i/rate);
                data[2*i+1]=(float)second((double)i/rate);
            }
            using (var writer=new WaveFileWriter(file,WaveFormat.CreateIeeeFloatWaveFormat(rate,2)))
                writer.WriteSamples(data,0,data.Length);
            return Recording.Import(file);
        }
        try
        {
            foreach (var (rate,hz) in new[]{(48000,20.0),(44100,20000.0),(48000,19000.0),(384000,20.0),(96000,997.31)})
            {
                using var tone=SignalFile(rate,.45,t=>.1+.001*Math.Sin(Math.Tau*hz*t),t=>-.05+.5*Math.Cos(Math.Tau*hz*t));
                plot.ShowTake(tone);
                Check(Math.Abs(plot.SpanFrames*hz/rate-6.5)<.08,$"period {hz} at {rate}: {plot.SpanFrames}");
                Check(plot.AmplitudeAxis.Start<-.55 && plot.AmplitudeAxis.End>.45,"all visible channels fit");
                plot.SetVisible([true,false]);
                plot.AutoFit(rate*.2);
                Check(plot.AmplitudeAxis.Span is >.002 and <.003 && Math.Abs(plot.AmplitudeAxis.At(.5)-.1)<.00005,"quiet offset channel only");
            }
            using (var square=SignalFile(48000,1,t=>0,t=>.05*Math.Sign(Math.Sin(Math.Tau*997*t))))
            {
                plot.ShowTake(square);
                Check(Math.Abs(plot.SpanFrames*997/48000-6.5)<.08,"square wave with silent first input");
            }
            using (var mixed=SignalFile(48000,1,t=>Math.Sin(Math.Tau*(t<.5 ? 200 : 1600)*t),t=>0))
            {
                plot.ShowTake(mixed);
                plot.AutoFit(12000);
                Check(Math.Abs(plot.SpanFrames-1560)<1,"early signal");
                plot.AutoFit(36000);
                Check(Math.Abs(plot.SpanFrames-195)<1,"late signal");
            }
            var rng=new Random(1234);
            using (var burst=SignalFile(48000,2,t=>t>.11 && t<.34 ? .3*Math.Sin(Math.Tau*1000*t) : 0,t=>0))
            {
                plot.ShowTake(burst);
                Check(Math.Abs(plot.SpanFrames-312)<.1 && plot.First>48000*.11 && plot.TimeAxis.End<48000*.34,"find active region");
                plot.AutoFit(48000*.4);
                Check(plot.SpanFrames==burst.Frames,"silent double-click");
            }
            using (var noise=SignalFile(48000,.8,t=>rng.NextDouble()*.3,t=>.123))
            {
                plot.ShowTake(noise);
                Check(plot.SpanFrames==noise.Frames && plot.Gain==1,"noise and DC remain full");
            }
            using (var silence=SignalFile(48000,.5,t=>0,t=>0))
            {
                plot.ShowTake(silence);
                Check(plot.SpanFrames==silence.Frames && plot.Gain==1,"silence remains full");
            }
            Console.WriteLine("Periodic view 20 Hz to 20 kHz, multichannel, DC, noise and local fit PASS");
        }
        finally { plot.ShowTake(null); File.Delete(file); }
    }
}
