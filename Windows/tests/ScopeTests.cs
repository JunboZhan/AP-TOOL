using APTool;
using System.Windows;
using System.Windows.Controls;

partial class Verify
{
    static Capture ToneCapture(int channel,int rate,double hz,double phase)
    {
        var capture = new Capture(channel,rate);
        double[] samples = new double[rate/2];
        for (int i=0; i<samples.Length; i++) samples[i]=Math.Sin(Math.Tau*hz*i/rate+phase);
        capture.Push(samples,0);
        return capture;
    }

    static void CheckScope()
    {
        double worst = 0;
        foreach (var (rate,hz) in new[]{(48000,19000.0),(44100,20000.0),(48000,19997.81),(96000,20000.0)})
        {
            var a = ToneCapture(26,rate,hz,.37);
            var b = ToneCapture(27,rate,hz,1.23);
            foreach (double ms in new[]{.1,.15,3,10,200})
            {
                var worker = new MonitorData(false,rate,0,0,Array.IndexOf(MonitorData.Durations,ms));
                var frame = worker.Read([(a,0),(b,1)]);
                Check(frame.Range.MaxX==ms*rate/1000,"precise time span");
                foreach (var line in frame.Lines)
                {
                    for (int i=0; i<=2000; i++)
                    {
                        // Include both edges of the maximum pan/zoom range.
                        double t = (i/1000.0-.5)*frame.Range.MaxX;
                        double actual = ScopeInterpolation.At(line.Samples,line.Origin+t);
                        double expected = Math.Sin(Math.Tau*hz*t/rate+line.Index*.86);
                        worst = Math.Max(worst,Math.Abs(actual-expected));
                    }
                }
            }
        }
        Check(worst < .00003,$"scope interpolation or phase drift {worst}");
        double[] dc = Enumerable.Repeat(.375,2*ScopeInterpolation.Padding+10).ToArray();
        Check(Math.Abs(ScopeInterpolation.At(dc,ScopeInterpolation.Padding+.71)-.375)<1e-12,"scope DC");
        Console.WriteLine($"Scope high-frequency reconstruction and common trigger PASS, max error {worst:G4} FS");
    }

    static unsafe void RenderFloatMonitors(Action<FrameworkElement> set,Action<string,int,int> render)
    {
        const int rate=48000,frames=512;
        var driver=TestDriver();
        var format=driver.Formats[0];
        var first=new Capture(0,rate,format);
        var second=new Capture(1,rate,format);
        using var take=new Recording(driver,[0,1]);
        var path=new SignalPath(rate,frames,[format,format],[]);
        var left=new float[frames];
        var right=new float[frames];
        for(int i=0;i<frames;i++)
        {
            left[i]=(float)(4*Math.Sin(Math.Tau*i/64));
            right[i]=(float)(1.5*Math.Cos(Math.Tau*i/32));
        }
        fixed(float* a=left,b=right)
        {
            nint[] buffers=[(nint)a,(nint)b];
            for(int j=0;j<72;j++) path.Process(buffers,[],[first,second],null,take);
        }
        take.Stop();
        Check(take.Finished.Wait(3000) && take.Warning==null,"float recording");
        var recording=new RecordingPlot();
        recording.SetUnits("ms","Float");
        recording.ShowTake(take);
        recording.ResetAmplitude();
        Check(recording.AmplitudeAxis.Start< -4 && recording.AmplitudeAxis.End>4,"float recording amplitude");
        Check(TracePlot.Amplitude(-2.5,"Float")=="-2.500000","signed float formatting");
        foreach(bool fft in new[]{false,true})
        {
            var monitor=new MonitorWindow(fft);
            set((FrameworkElement)monitor.Content);
            monitor.Connect([first,second]);
            var plot=(TracePlot)monitor.FindName("Plot");
            var unit=(ComboBox)monitor.FindName(fft ? "FftUnit" : "B");
            var pause=(System.Windows.Controls.Primitives.ToggleButton)monitor.FindName("Pause");
            var b=(ComboBox)monitor.FindName("B");
            if (fft) b.SelectedItem="Hann";
            var worker=new MonitorData(fft,rate,fft ? 7 : 0,b.SelectedIndex,fft ? 0 : Array.IndexOf(MonitorData.Durations,3.0));
            var frame=worker.Read([(first,0),(second,1)]);
            monitor.Present(frame);
            Check(Math.Abs(frame.Lines[0].Peak-4)<.000001 && Math.Abs(frame.Lines[1].Peak-1.5)<.000001,"float readout");
            if (fft) Check(plot.Y.End>Spectrum.Decibels(4),"FFT dBFS headroom");
            pause.IsChecked=true;
            pause.RaiseEvent(new RoutedEventArgs(System.Windows.Controls.Primitives.ButtonBase.ClickEvent));
            plot.Zoom(.4,.6,120,false);
            var x=plot.X;
            var y=plot.Y;
            unit.SelectedItem="Float";
            Check(pause.IsChecked==true && plot.Current.Lines==frame.Lines && plot.Current.Range.YUnit=="Float"
                && plot.X==x && (fft || plot.Y==y),"preserve paused float view");
            plot.ResetView();
            Check(plot.Y.End>4 && (fft ? plot.Y.Start==0 : plot.Y.Start< -4),"float axis range");
            render(fft ? "tests/fft-float.png" : "tests/scope-float.png",1084,596);
            double span=plot.Y.Span;
            plot.Zoom(.5,.5,-120,true);
            Check(plot.Y.Span>span,"outward zoom above 4 FS");
            plot.Zoom(.5,.5,1560,true);
            plot.Pan(0,(3.5-plot.Y.At(.5))/plot.Y.Span);
            Check(Math.Abs(plot.Y.At(.5)-3.5)<.000001,"pan to >1 FS");
            plot.ResetView();
            unit.SelectedItem=fft ? "dBFS" : "FS";
            Check(plot.Current.Lines==frame.Lines && plot.Y.End>4,"switch back retains data");
            monitor.Close();
        }
        Console.WriteLine("Float Scope, FFT and recording 4 FS / 1.5 FS, pause, zoom and pan PASS");
    }

    static void RenderHighFrequency(MonitorWindow monitor,TracePlot plot,Action<string,int,int> render)
    {
        var source = ToneCapture(26,48000,19000,.37);
        var second = ToneCapture(27,48000,19000,.37);
        monitor.Connect([source,second]);
        var toggle = (CheckBox)monitor.FindName("Interpolation");
        Check(toggle.IsChecked==true && plot.Interpolate,"interpolation default");
        ((ComboBox)monitor.FindName("B")).SelectedIndex = 0;
        foreach (double ms in new[]{3.0,.15})
        {
            int c = Array.IndexOf(MonitorData.Durations,ms);
            ((ComboBox)monitor.FindName("C")).SelectedIndex = c;
            var frame = new MonitorData(false,48000,0,0,c).Read([(source,0),(second,1)]);
            plot.Update(frame);
            render(ms==3 ? "tests/highfrequency.png" : "tests/shortscope.png",ms==3 ? 1904 : 1084,596);
            toggle.IsChecked = false;
            toggle.RaiseEvent(new RoutedEventArgs(CheckBox.ClickEvent));
            Check(!plot.Interpolate && plot.Current == frame,"original samples on same frame");
            if (ms==3) render("tests/rawscope.png",1904,596);
            toggle.IsChecked = true;
            toggle.RaiseEvent(new RoutedEventArgs(CheckBox.ClickEvent));
            Check(plot.Interpolate && plot.Current == frame,"reconstruct same frame");
        }
    }
}
