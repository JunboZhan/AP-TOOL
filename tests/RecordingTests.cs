using System.IO;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Threading;
using APTool;
using NAudio.Wave.Asio;
using NAudio.Wave;

partial class Verify
{
    static RecordingInput TestDriver() => new("ASIO Test",48000,512,
        Enumerable.Range(1,32).Select(i=>$"{i:00}    Input {i}").ToArray(),
        Enumerable.Repeat(AsioSampleType.Float32LSB,32).ToArray());

    static float RecordedValue(int sample,int channel)
    {
        double t=sample/48000.0;
        double level=.55+.35*Math.Cos((channel+1.5)*t*5);
        return (float)(level*Math.Sin(Math.Tau*(channel+1)*247.35*t+.18*channel));
    }

    static unsafe void FeedRecording(RecordingInput source,int blocks)
    {
        var formats=Enumerable.Repeat(AsioSampleType.Float32LSB,32).ToArray();
        var receive=new SignalPath(source.Rate,source.BlockSize,formats,[]);
        var capture=new Capture(0,source.Rate);
        var data=new float[32*source.BlockSize];
        var buffers=new nint[32];
        fixed (float* start=data)
        {
            for (int c=0;c<32;c++) buffers[c]=(nint)(start+c*source.BlockSize);
            for (int block=0;block<blocks;block++)
            {
                foreach (int c in source.Active.Channels)
                    for (int j=0;j<source.BlockSize;j++)
                        data[c*source.BlockSize+j]=RecordedValue(block*source.BlockSize+j,c);
                receive.Process(buffers,[],[capture],null,source.Active);
                if (block%32==31)
                    Check(SpinWait.SpinUntil(()=>source.Active.Frames==(block+1)*source.BlockSize,2000),"recorder drain");
            }
        }
        Check(capture.End==blocks*source.BlockSize,"meter capture independent");
    }

    static void CheckRecorder()
    {
        CheckRawCsv();
        CheckLegacyWav();
        foreach (int count in new[]{1,2,16})
        {
            var driver=TestDriver();
            int[] tracks=Enumerable.Range(0,count).Select(i=>i*2+1).ToArray();
            using var rec=driver.Active=new Recording(driver,tracks.Reverse().ToArray());
            FeedRecording(driver,213);
            rec.Stop();
            Check(rec.Finished.Wait(3000) && rec.Warning==null && rec.Frames==213*512,"frame count");
            string file=Path.Combine(Path.GetTempPath(),Guid.NewGuid()+".wav");
            try
            {
                rec.Save(file);
                using var imported=Recording.Import(file);
                Check(imported.Rate==48000 && imported.Frames==rec.Frames && imported.Channels.SequenceEqual(tracks),"WAV track map");
                Check(imported.Maximum.SequenceEqual(rec.Maximum),"WAV peak index");
                var (level,step)=imported.Resolution(800);
                Check(level>0,"coarse recording index");
                for (int group=0;group*step<rec.Frames;group++)
                    for (int c=0;c<count;c++)
                    {
                        var peak=imported.AtGroup(group,c,level);
                        for (int i=group*step;i<Math.Min((group+1)*step,rec.Frames);i+=Recording.Group)
                        {
                            var child=rec.AtGroup(i/Recording.Group,c);
                            Check(peak.Low<=child.Low && peak.High>=child.High,"waveform retains peaks");
                        }
                    }
                using var wav=new WaveFileReader(file);
                Check(wav.WaveFormat.Encoding==WaveFormatEncoding.IeeeFloat && wav.WaveFormat.BitsPerSample==32
                    && wav.WaveFormat.SampleRate==48000 && wav.WaveFormat.Channels==count,"record format");
                Check(wav.Length==rec.Bytes,"WAV length");
                var clip=Clip.Load(file);
                for (int i=0;i<rec.Frames;i++)
                    for (int c=0;c<count;c++)
                    {
                        var actual=clip.Sample(i,c);
                        Check(actual==RecordedValue(i,tracks[c]),"WAV channel order and continuity");
                        var peaks=rec.AtGroup(i/Recording.Group,c);
                        Check(actual>=peaks.Low && actual<=peaks.High,"recording overview peaks");
                    }
            }
            finally { File.Delete(file); }
        }
        Console.WriteLine("1/2/16-track recording, ring wrap, WAV sample round-trip and peak index PASS");
    }

    static void CheckLegacyWav()
    {
        string path=Path.Combine(Path.GetTempPath(),Guid.NewGuid()+".wav");
        try
        {
            using (var writer=new WaveFileWriter(path,WaveFormat.CreateIeeeFloatWaveFormat(44100,2)))
                writer.WriteSamples(new float[]{-.5f,.75f,.25f,-.125f},0,4);
            using var old=Recording.Import(path);
            Check(old.Rate==44100 && old.Channels.SequenceEqual([0,1]) && old.Maximum.SequenceEqual([.5f,.75f]),"legacy WAV");
            using (var writer=new WaveFileWriter(path,new WaveFormat(96000,24,1)))
                writer.Write(new byte[]{0,0,128,0,0,64},0,6);
            using var pcm=Recording.Import(path);
            var values=new float[2];
            pcm.Read(0,values);
            Check(pcm.Rate==96000 && values.SequenceEqual([-1f,.5f]),"PCM WAV import");
            try { using var canceled=Recording.Import(path,new CancellationToken(true)); Check(false,"cancel import"); }
            catch (OperationCanceledException) {}
        }
        finally { File.Delete(path); }
        Console.WriteLine("Legacy float WAV, PCM24 import and cancellation PASS");
    }

    static void RecorderControls(RecordingWindow view,Action<string,int,int> render)
    {
        var driver=TestDriver();
        var tracks=(ChannelPicker)view.FindName("Tracks");
        var record=(Button)view.FindName("Record");
        var save=(Button)view.FindName("Save");
        var plot=(RecordingPlot)view.FindName("Plot");
        var import=(Button)view.FindName("ImportFile");
        void Press() => record.RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        Check(!record.IsEnabled && !save.IsEnabled && import.IsEnabled,"offline import available");
        render("tests/recordidle.png",1054,601);
        view.Connect(driver,[0,2]);
        Check(tracks.Selected.SequenceEqual([0,2]),"record default selection");
        tracks.Select([0,2,7,26]);
        view.Connect(driver,[1]);
        Check(tracks.Selected.SequenceEqual([0,2,7,26]),"independent channel selection");
        Press();
        var rec=driver.Active;
        Check(rec!=null && !tracks.IsEnabled && !save.IsEnabled && !import.IsEnabled,"recording");
        FeedRecording(driver,270);
        view.Refresh();
        render("tests/recording.png",1054,601);
        Press();
        Check(rec.Finished.Wait(3000),"finalize");
        view.Refresh();
        Check(record.IsEnabled && save.IsEnabled && driver.Active==null,"ready to save");
        Check(Math.Abs(plot.SpanFrames*247.35/rec.Rate-6.5)<.1,"automatic recording period");
        ((Button)view.FindName("Reset")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        render("tests/recorded.png",1054,601);
        var tx=plot.TimeAxis;
        var ay=plot.AmplitudeAxis;
        plot.Zoom(.4,.7,120);
        Check(Math.Abs(tx.At(.4)-plot.TimeAxis.At(.4))<1e-8 && Math.Abs(ay.At(.7)-plot.AmplitudeAxis.At(.7))<1e-10 &&
            plot.SpanFrames==tx.Span*.8 && plot.AmplitudeAxis.Span==ay.Span*.8,"XY pointer zoom");
        var zoomed=plot.TimeAxis;
        plot.Zoom(.4,.7,120,ModifierKeys.Control);
        Check(plot.TimeAxis==zoomed && Math.Abs(ay.At(.7)-plot.AmplitudeAxis.At(.7))<1e-10,"Y only anchored");
        var beforePan=plot.AmplitudeAxis;
        plot.Pan(.05,.08);
        Check(plot.First<zoomed.Start && plot.AmplitudeAxis.Start>beforePan.Start,"XY drag");
        plot.Reset();
        plot.Zoom(.4,.5,120*Math.Log(1000,1.25),ModifierKeys.Shift);
        Check(plot.AmplitudeAxis==ay,"X only");
        render("tests/recordzoom.png",1054,601);
        Check(plot.First>0 && plot.SpanFrames<200,"recording zoom");
        plot.Move(0);
        plot.Reset();
        Check(plot.SpanFrames==rec.Frames,"recording view reset");

        void RunUi(Func<Task> action)
        {
            var wait=new DispatcherFrame();
            var task=view.Dispatcher.InvokeAsync(async ()=>
            {
                try { await action(); }
                finally { wait.Continue=false; }
            }).Task.Unwrap();
            Dispatcher.PushFrame(wait);
            task.GetAwaiter().GetResult();
        }
        void Export(RecordingFormat format=RecordingFormat.Wav,bool reload=false)
        {
            var selector=(ComboBox)view.FindName("ExportFormat");
            selector.SelectedIndex=(int)format;
            string file=Path.Combine(Path.GetTempPath(),Guid.NewGuid()+(format==RecordingFormat.Wav ? ".wav" : ".csv"));
            try
            {
                // Invoke the command in the dispatcher just as a real button click would.
                RunUi(()=>view.SaveToAsync(file,(RecordingFormat)selector.SelectedIndex));
                if (format==RecordingFormat.Wav)
                    Check(File.Exists(file) && Clip.Load(file).Frames==rec.Frames,"window export");
                else
                {
                    var lines=File.ReadLines(file);
                    Check(lines.Count()==rec.Frames+1 && lines.First().Split(',').Length==rec.Count+2,"CSV preserves hidden tracks");
                    Check(lines.Skip(1).First().Split(',')[2].StartsWith("0x")== (format==RecordingFormat.HexCsv),"CSV base");
                }
                if (reload)
                {
                    RunUi(()=>view.ImportFromAsync(file));
                    var status=(TextBlock)view.FindName("Status");
                    var autoTime=plot.TimeAxis;
                    Check(status.Text.StartsWith("已导入") && Math.Abs(plot.SpanFrames*247.35/rec.Rate-6.5)<.1 && plot.VisibleCount==rec.Count,status.Text);
                    Check(save.IsEnabled && selector.SelectedIndex==(int)format,"import permits save");
                    File.WriteAllText(file,"garbage");
                    RunUi(()=>view.ImportFromAsync(file));
                    Check(status.Text.StartsWith("导入失败") && plot.TimeAxis==autoTime && save.IsEnabled,"failed import retains previous");
                }
            }
            finally { File.Delete(file); }
        }
        Export(RecordingFormat.Wav,true);
        tracks.Select(Enumerable.Range(0,16));
        Press();
        rec=driver.Active;
        FeedRecording(driver,31);
        view.Connect(null,[]);
        Check(rec.Finished.Wait(3000),"finish after disconnect");
        view.Refresh();
        Check(!record.IsEnabled && save.IsEnabled && rec.Frames==31*512,"recording survives disconnect");
        plot.Reset();
        render("tests/record16.png",814,408);
        var list=(ScrollViewer)view.FindName("ChannelScroll");
        Check(rec.Count==16 && list.ScrollableHeight>0 && plot.VisibleCount==16,"16 recording tracks scrollable");
        list.ScrollToBottom();
        list.UpdateLayout();
        Check(list.VerticalOffset>0 && list.VerticalOffset==list.ScrollableHeight,"last track accessible");
        plot.Zoom(.5,.5,120*Math.Log(10,1.25),ModifierKeys.Shift);
        plot.Zoom(.5,.5,120*Math.Log(2,1.25),ModifierKeys.Control);
        var timeline=(System.Windows.Controls.Primitives.ScrollBar)view.FindName("Timeline");
        timeline.Value=timeline.Maximum;
        Check(Math.Abs(plot.Gain-2)<1e-10 && Math.Abs(plot.First+plot.SpanFrames-rec.Frames)<.01,"recording timeline end");
        double position=plot.First;
        ((Button)view.FindName("HideAll")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        Check(plot.VisibleCount==0 && save.IsEnabled,"hide all");
        var last=(CheckBox)((StackPanel)view.FindName("Channels")).Children[15];
        last.IsChecked=true;
        last.RaiseEvent(new RoutedEventArgs(CheckBox.ClickEvent));
        Check(plot.VisibleCount==1 && plot.First==position && Math.Abs(plot.Gain-2)<1e-10,"visibility retains zoom");
        Export(RecordingFormat.DecimalCsv);
        Export(RecordingFormat.HexCsv);
        render("tests/record16end.png",814,408);
        ((Button)view.FindName("ShowAll")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        Check(plot.VisibleCount==16,"show all");
        Export(RecordingFormat.HexCsv,true);
        Export(RecordingFormat.DecimalCsv,true);
        driver=new RecordingInput("ASIO Test",48000,480,driver.Names,Enumerable.Repeat(AsioSampleType.Int32LSB,32).ToArray());
        view.Connect(driver,[4,5]);
        Press();
        rec=driver.Active;
        FeedSine(rec);
        Press();
        Check(rec.Finished.Wait(3000),"sine recording finished");
        view.Refresh();
        Check(Math.Abs(plot.SpanFrames-312)<.01 && plot.AmplitudeAxis.Span is >1 and <1.2,"1kHz auto view");
        render("tests/auto-period.png",1230,690);
        VerifyRecordingUnits(view,plot,render);
        plot.Reset();
        plot.AutoFit(1.68*rec.Rate);
        Check(Math.Abs(plot.TimeAxis.At(.5)-1.68*rec.Rate)<.01 && Math.Abs(plot.SpanFrames-312)<.01,"local double-click auto view");
        plot.Reset();
        plot.Zoom(.5,.5,120*Math.Log(rec.Seconds/.003572,1.25),ModifierKeys.Shift);
        plot.Move(1.501045*rec.Rate);
        var interval=plot.TimeAxis;
        plot.Zoom(.5,.5,120*Math.Log(1478,1.25),ModifierKeys.Control);
        render("tests/record1478.png",1054,601);
        VerifyCrossings(plot);
        ((Button)view.FindName("ResetY")).RaiseEvent(new RoutedEventArgs(Button.ClickEvent));
        Check(plot.TimeAxis==interval && plot.Gain==1,"amplitude reset keeps time");
        render("tests/recordsine.png",1054,601);
        Export();
        VerifyPeriodicView(plot);
        Console.WriteLine("Recording UI, independent selection, preview, zoom, save and disconnect PASS");
    }
}
