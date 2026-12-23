using APTool;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.IO;
using NAudio.Wave.Asio;

partial class Verify
{
    static unsafe void Loopback(AsioSampleType type)
    {
        const int frames = 512;
        int size = Pcm.Bytes(type) * frames;
        SignalPath path = new(48000,frames,[type,type],[type,type]);
        SignalPath receive = new(48000,frames,[type,type],[]);
        byte[] first = new byte[size], second = new byte[size];
        fixed (byte* a = first, b = second)
        {
            nint[] buffers = [(nint)a,(nint)b];
            foreach (var tone in new[] {new Tone([1],1000,-20,true), new Tone([0],1297.65,-6,true)})
            {
                Capture input = new(tone.Channels[0],48000);
                for (int i = 0; i < 40; i++)
                {
                    path.Process([],buffers,null,tone);
                    receive.Process(buffers,[],[input],null);
                }
                var r = input.Read().Value;
                Check(Math.Abs(r.Level-tone.Db)<.002 && Math.Abs(r.Frequency-tone.Hertz)<.001, $"loopback {type} {r}");
                Check((tone.Channels[0] == 0 ? second : first).All(x=>x==0), "other channel must be muted");
            }
            for (int i = 0; i < 2; i++) path.Process([],buffers,null,new Tone([0],1297.65,-6,false));
            Check(first.Concat(second).All(x=>x==0), "disable output");
        }
        Console.WriteLine($"Loopback {type} PASS");
    }

    static unsafe void Multi()
    {
        const int frames = 512;
        var formats = Enumerable.Repeat(AsioSampleType.Float32LSB,32).ToArray();
        var send = new SignalPath(48000,frames,[],formats);
        var receive = new SignalPath(48000,frames,formats,[]);
        var channels = Enumerable.Range(0,16).Select(i=>2*i+1).ToArray();
        var captures = channels.Select(i=>new Capture(i,48000)).ToArray();
        var tone = new Tone(channels,997.37,0,true);
        var samples = new float[frames*32];
        fixed (float* data = samples)
        {
            var buffers = new nint[32];
            for (int i=0;i<32;i++) buffers[i] = (nint)(data+frames*i);
            for (int i=0;i<40;i++)
            {
                send.Process([],buffers,null,tone);
                for (int j=0; j<frames*32; j+=2*frames)
                    Check(samples.AsSpan(j,frames).IndexOfAnyExcept(0f)<0,"unselected output");
                receive.Process(buffers,[],captures,null);
            }
            foreach (var capture in captures)
            {
                var r = capture.Read().Value;
                Check(Meter.Format(r.Level,"dBFS")=="0.000" && Math.Abs(r.Frequency-tone.Hertz)<.001,"16-channel loop");
            }
            var parts = Enumerable.Range(0,16).Select(i=>new ChannelTone(300+i*217,-3-i*2)).ToArray();
            var independent = new Tone(channels,300,-3,true,Independent:parts);
            for (int i=0;i<40;i++)
            {
                send.Process([],buffers,null,independent);
                receive.Process(buffers,[],captures,null);
            }
            for (int i=0;i<captures.Length;i++)
            {
                var r = captures[i].Read().Value;
                Check(Math.Abs(r.Level-parts[i].Db)<.001 && Math.Abs(r.Frequency-parts[i].Hertz)<.001, $"independent CH{i}");
            }
            send.Process([],buffers,null,tone);
            send.Process([],buffers,null,tone);
            foreach (int c in channels)
                Check(samples.AsSpan(c*frames,frames).SequenceEqual(samples.AsSpan(frames,frames)), "relink oscillators");
        }
        Console.WriteLine("16 of 32 loopback PASS");
    }

    static void Check(bool pass, string message)
    {
        if (!pass) throw new Exception(message);
    }

    [STAThread]
    static void Main(string[] args)
    {
        if (args.FirstOrDefault()=="perf") { BenchmarkRecording(); return; }
        if (args.FirstOrDefault()=="thdn-stability") { ThdnStability(); return; }
        if (args.FirstOrDefault()=="volt") { VoltStreams(); return; }
        if (args.FirstOrDefault()=="volt-select") { VoltSelect(); return; }
        if (args.FirstOrDefault()=="volt-portable") { VoltPortable(); return; }
        if (args.FirstOrDefault()=="reconnect") { Reconnect(args[1]); return; }
        if (args.FirstOrDefault()=="latency") { LatencyTests(); return; }
        if (args.FirstOrDefault()=="latency-rate") { LatencyRateHardware(args[1]); return; }
        if (args.FirstOrDefault()=="format")
        {
            var driver=Session.OpenDriver(args[1]);
            try
            {
                if (!driver.Init(IntPtr.Zero)) throw new InvalidOperationException(driver.GetErrorMessage());
                driver.GetChannels(out int ins,out int outs);
                Console.WriteLine($"{driver.GetDriverName()} at {driver.GetSampleRate()} Hz");
                foreach(bool read in new[]{true,false})
                    for(int i=0;i<(read ? ins : outs);i++)
                    {
                        var info=driver.GetChannelInfo(i,read);
                        Console.WriteLine($"{(read ? "IN" : "OUT")} {i+1} {info.name} {info.type}");
                    }
            }
            finally { driver.ReleaseComAsioDriver(); }
            return;
        }
        foreach (int rate in new[] {44100,48000,96000,192000,384000})
        {
            Analyzer a = new(rate);
            double[] x = new double[a.Size];
            Check(double.IsNegativeInfinity(a.Measure(x).Level), "silence");
            Random random = new(31);
            for (int i = 0; i < x.Length; i++) x[i] = random.NextDouble() - .5;
            Check(double.IsNaN(a.Measure(x).Frequency), "noise");
            foreach (double hz in new[] {20.0, 997.37, 1000, 18000})
            {
                var gen = new Generator(rate);
                var tone = new Tone([0], hz, -20, true);
                gen.Fill(x, tone);
                gen.Fill(x, tone);
                var pure = a.Measure(x);
                Console.WriteLine($"{rate} Hz | {pure}");
                Check(Math.Abs(pure.Level + 20) < .001 && Math.Abs(pure.Frequency - hz) < .001 && pure.Ratio < .00002, "pure");
                for (int i = 0; i < x.Length; i++) x[i] += .01 + .0001 * Math.Sin(2 * Math.Tau * hz * i / rate);
                var harmonic = a.Measure(x);
                Check(Math.Abs(harmonic.Ratio - .001) < .000005, $"harmonic {harmonic}");
                gen.Fill(x, new([0], hz, -20, false));
                Check(x[^1] == 0, "mute");
            }
        }
        Check(Meter.Format(-.00043,"dBFS") == "0.000" && Meter.Format(-.0006,"dBFS") == "-0.001","negative zero");
        var test = new Reading(0,1000,.001,false);
        Check(Meter.Value(test,"ppm")==1000 && Meter.Value(test,"%")==.1 && Meter.Value(test,"dB")==-60,"units");
        Check(Session.BufferChoices(64,512,128,-1).SequenceEqual([64,128,256,512]),"pow2");
        Check(Session.BufferChoices(64,256,128,64).SequenceEqual([64,128,192,256]),"step");
        Check(Session.BufferChoices(256,256,256,0).SequenceEqual([256]),"fixed");
        Console.WriteLine("DSP PASS");
        VerifyInputLevels();
        LatencyTests();
        CheckScope();
        CheckRecorder();
        Sources();
        Multi();
        foreach (var t in new[] {AsioSampleType.Int16LSB,AsioSampleType.Int24LSB,AsioSampleType.Int32LSB,
            AsioSampleType.Float32LSB, AsioSampleType.Float64LSB}) Loopback(t);
        Console.WriteLine(string.Join(", ", Session.Drivers()));
        if (args.Length == 0) return;
        if (args[0] == "ui")
        {
            var app = new App();
            var window = new MainWindow();
            var panel = (FrameworkElement)window.Content;
            ComboBox Box(string id) => (ComboBox)window.FindName(id);
            void Render(string file, int w, int h)
            {
                panel.Measure(new Size(w,h));
                panel.Arrange(new Rect(0,0,w,h));
                panel.UpdateLayout();
                var bmp = new RenderTargetBitmap(w,h,96,96,PixelFormats.Pbgra32);
                bmp.Render(panel);
                var png = new PngBitmapEncoder();
                png.Frames.Add(BitmapFrame.Create(bmp));
                using var stream = File.Create(file);
                png.Save(stream);
            }
            Render("tests/idle.png",984,645);
            RenderLevels(window,Render);
            RenderFloatMonitors(p=>panel=p,Render);
            panel=(FrameworkElement)window.Content;
            LatencyUi(window,p=>panel=p,Render);
            panel=(FrameworkElement)window.Content;
            EditOutputs(window,Render);
            foreach (var kind in Enum.GetValues<Signal>()) Box("Mode").SelectedIndex = (int)kind;
            Box("Mode").SelectedIndex = 3;
            Render("tests/constant.png",944,626);
            Box("Mode").SelectedIndex = 0;
            var captures = TestChannels();
            var scope = new MonitorWindow(false);
            var fft = new MonitorWindow(true);
            foreach (var monitor in new[] {scope,fft})
            {
                monitor.Connect(captures);
                bool spectral = monitor == fft;
                var windowList = (ComboBox)monitor.FindName("B");
                if (spectral)
                {
                    Check((string)windowList.SelectedItem == "AP-Equiripple","default window");
                    foreach (string name in Spectrum.Windows)
                    {
                        windowList.SelectedItem = name;
                        Check((string)windowList.SelectedItem == name, "window selection");
                    }
                    windowList.SelectedIndex = 0;
                }
                var worker = spectral ? new MonitorData(true,48000,7,windowList.SelectedIndex,0) : new MonitorData(false,48000,0,2,Array.IndexOf(MonitorData.Durations,3.0));
                if (!spectral) ((ComboBox)monitor.FindName("B")).SelectedIndex = 2;
                var frame = worker.Read([(captures[0],0),(captures[1],1)]);
                Check(frame.Lines.Length == 2 && frame.Lines.All(l=>l.Samples.Length>50),"both traces");
                var plot = (TracePlot)monitor.FindName("Plot");
                plot.Update(frame);
                ViewControls(plot,frame);
                panel = (FrameworkElement)monitor.Content;
                Render(spectral ? "tests/fft.png" : "tests/scope.png",1084,596);
                plot.Zoom(spectral ? frame.Range.Map(1000) : .5,.55,720,false);
                plot.Zoom(.5,.6,-480,true);
                plot.Pan(.08,-.03);
                Render(spectral ? "tests/zoomfft.png" : "tests/zoomscope.png",1084,596);
                plot.ResetView();
                if (!spectral) RenderHighFrequency(monitor,plot,Render);
                if (spectral)
                {
                    windowList.SelectedIndex = 5;
                    var deep = new MonitorData(true,48000,7,5,0).Read([(captures[0],0),(captures[1],1)]);
                    ((TracePlot)monitor.FindName("Plot")).Update(deep);
                    Render("tests/fft250.png",839,401);
                }
            }
            var cb = (CheckBox)((StackPanel)scope.FindName("Channels")).Children[0];
            cb.IsChecked = false;
            cb.RaiseEvent(new RoutedEventArgs(CheckBox.ClickEvent));
            Check(((CheckBox)((StackPanel)fft.FindName("Channels")).Children[0]).IsChecked == true, "independent visibility");
            scope.Close();
            fft.Close();
            var recorder = new RecordingWindow();
            panel = (FrameworkElement)recorder.Content;
            RecorderControls(recorder,Render);
            recorder.Close();
            panel = (FrameworkElement)window.Content;
            Console.WriteLine("Scope + FFT PASS");
            if (args.Length > 1)
            {
                Box("InDriver").SelectedItem = args[1];
                Box("OutDriver").SelectedItem = args[1];
                var ins = (ChannelPicker)window.FindName("InChannel");
                var outs = (ChannelPicker)window.FindName("OutChannel");
                Check(ins.IsEnabled && outs.IsEnabled, "duplex");
                ins.Select(Enumerable.Range(0,32));
                outs.Select(Enumerable.Range(0,32));
                Check(ins.Selected.Length == 16 && outs.Selected.Length == 16, "limit");
                var chart = (Meter)window.FindName("Chart");
                var rows = Enumerable.Range(0,16).Select(i=>(Reading?)new Reading(i == 0 ? -.00003 : -i*7,1000+i,Math.Pow(10,-i*.33),false)).ToArray();
                chart.Set(rows);
                Render("tests/meters.png",1154,727);
                ((RadioButton)window.FindName("ThdPage")).IsChecked = true;
                Box("Unit").SelectedIndex = 1;
                Render("tests/thd.png",944,626);
                ((RadioButton)window.FindName("FreqPage")).IsChecked = true;
                ((RadioButton)window.FindName("ThdPage")).IsChecked = true;
                Check((string)Box("Unit").SelectedItem == "ppm","unit persistence");
                ins.Select([0,7,27]);
                outs.Select([1,30]);
                var buffer = Box("InBuffer");
                if (buffer.Items.Count > 1)
                {
                    int old = buffer.SelectedIndex;
                    int change = old > 0 ? old-1 : 1;
                    buffer.SelectedIndex = change;
                    Check(buffer.SelectedIndex == change && Box("OutBuffer").SelectedIndex == change, "shared buffer");
                    Check(ins.Selected.SequenceEqual([0,7,27]) && outs.Selected.SequenceEqual([1,30]),"routing restored");
                    Console.WriteLine("Buffer change " + buffer.SelectedItem + " PASS");
                    buffer.SelectedIndex = old;
                }
                if (args.Contains("rate"))
                {
                    var rates = Box("InRate");
                    var original = rates.SelectedItem;
                    var target = (string)original == "48000 Hz" ? "44100 Hz" : "48000 Hz";
                    try
                    {
                        rates.SelectedItem = target;
                        Check((string)Box("OutRate").SelectedItem == target,"sample rate change");
                        Check(ins.Selected.SequenceEqual([0,7,27]) && outs.Selected.SequenceEqual([1,30]),"sample rate routing");
                        Console.WriteLine("Sample rate change " + target + " PASS");
                    }
                    finally
                    {
                        rates.SelectedItem = original;
                        Check(Equals(Box("OutRate").SelectedItem,original),"sample rate restore");
                        Console.WriteLine("Restored " + original);
                    }
                }
                Box("InDriver").SelectedIndex = 0;
                Check(outs.IsEnabled && !ins.IsEnabled,"independent");
                Box("OutDriver").SelectedIndex = 0;
            }
            window.Close();
            Console.WriteLine("UI PASS");
            return;
        }
        if (args[0] == "live")
        {
            var app = new App();
            using var session = new Session(args[1]);
            var channels = session.Input = Enumerable.Range(0,Math.Min(16,session.Inputs.Length))
                .Select(c=>new Capture(c,session.Rate)).ToArray();
            var monitors = new[] {new MonitorWindow(false),new MonitorWindow(true)};
            foreach (var m in monitors)
            {
                m.ShowActivated = false;
                m.ShowInTaskbar = false;
                m.Left = -12000;
                m.Connect(channels);
                m.Show();
            }
            async void Inspect()
            {
                try
                {
                    await Task.Delay(1800);
                    var before = monitors.Select(m=>((TracePlot)m.FindName("Plot")).Current).ToArray();
                    Check(before.All(f=>f?.Lines.Length == channels.Length),"live frames");
                    foreach (var monitor in monitors)
                    {
                        var plot = (TracePlot)monitor.FindName("Plot");
                        plot.Zoom(.5,.4,480,false);
                        plot.Zoom(.5,.3,120,true);
                        plot.Pan(.08,.05);
                    }
                    var box = (CheckBox)((StackPanel)monitors[0].FindName("Channels")).Children[0];
                    box.IsChecked = false;
                    box.RaiseEvent(new RoutedEventArgs(CheckBox.ClickEvent));
                    await Task.Delay(950);
                    var after = monitors.Select(m=>((TracePlot)m.FindName("Plot")).Current).ToArray();
                    Check(after[0].Lines.Length == channels.Length-1 && after[1].Lines.Length == channels.Length
                        && before[1]!=after[1] && !session.Interrupted, "live hide");
                    Check(monitors.All(m=>((TracePlot)m.FindName("Plot")).X.Span<.5),"live view retained");
                    Console.WriteLine("Simultaneous live Scope and FFT PASS " + channels.Length + " channels");
                }
                catch(Exception ex) { Console.WriteLine(ex); Environment.ExitCode = 1; }
                finally { foreach (var m in monitors) m.Close(); }
            }
            app.Dispatcher.InvokeAsync(Inspect);
            app.Run();
            return;
        }
        using var device = new Session(args[0]);
        Console.WriteLine($"{device.Name} {device.Rate} Hz {device.Frames} frames");
        Console.WriteLine("Rates " + string.Join(", ", device.Rates));
        Console.WriteLine("Buffers " + string.Join(", ", device.Sizes.Take(32)));
        Console.WriteLine("IN " + string.Join(", ", device.Inputs));
        Console.WriteLine("OUT " + string.Join(", ", device.Outputs));
        var inputs = device.Input = Enumerable.Range(0,Math.Min(16,device.Inputs.Length)).Select(i=>new Capture(i,device.Rate)).ToArray();
        Thread.Sleep(1050);
        Check(inputs.All(c=>c.Read()!=null) && !device.Interrupted, "ASIO stream");
        Console.WriteLine($"{inputs.Length} inputs silent-output stream PASS");
    }
}
