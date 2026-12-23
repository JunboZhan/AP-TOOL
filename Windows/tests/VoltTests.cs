using APTool;
using NAudio.Wave.Asio;
using System.Diagnostics;
using System.Windows.Controls;

partial class Verify
{
    static string VoltPath() => Process.GetCurrentProcess().Modules.Cast<ProcessModule>()
        .Single(m=>m.ModuleName.Equals("APVoltASIO.dll",StringComparison.OrdinalIgnoreCase)).FileName;

    static void VoltPortable()
    {
        var driver=VoltDriver.OpenPortable();
        try
        {
            Check(driver.Init(IntPtr.Zero),"portable init");
            Console.WriteLine(VoltPath());
            Check(VoltPath().Equals(System.IO.Path.Combine(AppContext.BaseDirectory,"APVoltASIO.dll"),
                StringComparison.OrdinalIgnoreCase),"portable activation");
        }
        finally { driver.ReleaseComAsioDriver(); }
    }
    static void VoltSelect()
    {
        var app=new App();
        var main=new MainWindow();
        var input=(ComboBox)main.FindName("InDriver");
        var output=(ComboBox)main.FindName("OutDriver");
        string Status()=>((TextBlock)main.FindName("Status")).Text;
        try
        {
            Check(input.Items.Cast<string>().Count(n=>n==Session.VoltName)==1,"Volt listed once");
            using(var occupied=new Session(Session.VoltName))
            {
                Console.WriteLine(VoltPath());
                Check(!VoltPath().StartsWith(AppContext.BaseDirectory,StringComparison.OrdinalIgnoreCase),"use installed DLL");
                input.SelectedItem=Session.VoltName;
                Console.WriteLine(Status());
                Check(Equals(input.SelectedItem,Session.VoltName) && Status().Contains("自动重连") && Status().Contains("释放设备"),"busy feedback");
            }
            WaitForUi(()=>((ChannelPicker)main.FindName("InChannel")).IsEnabled,5000,Status);
            output.SelectedItem=Session.VoltName;
            Check(Equals(input.SelectedItem,Session.VoltName) && Equals(output.SelectedItem,Session.VoltName),Status());
            var channels=(ChannelPicker)main.FindName("InChannel");
            channels.Select([4,5]);
            var text=((TextBlock)main.FindName("SourceName")).Text;
            Console.WriteLine(text);
            Check(text.Contains("Float32") && channels.Selected.SequenceEqual([4,5]),"input format");
            Thread.Sleep(700);
            Check(main.Describe(Session.VoltName).Inputs.Length==6,"live session");
            Console.WriteLine("Volt selection and retry PASS");
        }
        finally {input.SelectedIndex=0;output.SelectedIndex=0;main.Close();}
    }
    // Real 2010:002C only. Leave Output null and never persist captured samples.
    static void VoltStreams()
    {
        Check(Session.Drivers().Contains(Session.VoltName), "portable ASIO driver missing");
        int[] rates = [44100,48000,88200,96000,176400,192000];
        foreach (int rate in rates.Append(48000))
        {
            int min = rate > 96000 ? 512 : rate > 48000 ? 256 : 128;
            foreach (int frames in new[] { 128,256,512,1024,2048,4096 }.Where(n=>n>=min))
            {
                using var device = new Session(Session.VoltName,rate,frames);
                var info = device.Inspect();
                Console.Write($"{info.Rate} Hz {info.Frames} frames min={device.Sizes.Min()} ");
                Check(info.Rate==rate && info.Frames==frames && device.Rates.SequenceEqual(rates) &&
                    device.Sizes.Min()==min && device.Sizes.Max()==4096,"ASIO timing");
                Check(info.Inputs.Length==6 && info.Outputs.Length==4 &&
                    device.InputFormats.All(t=>t==AsioSampleType.Float32LSB),"ASIO format");
                var inputs = device.Input = Enumerable.Range(0,6).Select(i=>
                    new Capture(i,rate,AsioSampleType.Float32LSB)).ToArray();
                var time = Stopwatch.StartNew();
                Thread.Sleep(Math.Max(350,frames*6000/rate));
                long first=inputs[0].End;
                double expected=time.Elapsed.TotalSeconds*rate;
                Console.WriteLine($"{first} frames received, expected ~{expected:0}");
                Check(!device.Interrupted && first>0 && Math.Abs(first-expected)<Math.Max(expected*.18,frames*2),
                    "capture cadence");
                foreach (var c in inputs)
                {
                    var data=new double[frames];
                    Check(c.Copy(first,data) && data.All(double.IsFinite),"capture data");
                }
            }
        }
    }
}
