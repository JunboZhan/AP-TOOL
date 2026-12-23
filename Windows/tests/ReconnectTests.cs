using System.Diagnostics;
using System.Reflection;
using System.Windows;
using System.Windows.Controls.Primitives;
using System.Windows.Threading;
using APTool;

partial class Verify
{
    static void WaitForUi(Func<bool> ready,int timeout,Func<string> detail)
    {
        var frame=new DispatcherFrame();
        var watch=Stopwatch.StartNew();
        var timer=new DispatcherTimer { Interval=TimeSpan.FromMilliseconds(30) };
        timer.Tick+=(_,_)=>{if(ready() || watch.ElapsedMilliseconds>=timeout)frame.Continue=false;};
        timer.Start();
        try { Dispatcher.PushFrame(frame); }
        finally {timer.Stop();}
        Check(ready(),"Timeout: "+detail());
    }

    // Inject a reset flag and a change to the cached buffer preference. ASIO open,
    // processing, timer, WPF controls, session release and retry run as usual.
    static void Reconnect(string name)
    {
        var app=new App();
        var main=new MainWindow();
        var read=main.InDriver;
        var write=main.OutDriver;
        string Status()=>main.Status.Text;
        const BindingFlags flags=BindingFlags.Instance|BindingFlags.NonPublic;
        Session Live(string field)=>(Session)typeof(MainWindow).GetField(field,flags).GetValue(main);
        void Reset()=>typeof(Session).GetField("reset",flags).SetValue(Live("input"),true);
        void Wait()=>WaitForUi(()=>Live("input")==null && Status().Contains("自动重连"),3000,Status);
        void Ready()=>WaitForUi(()=>Live("input")?.Input?.FirstOrDefault()?.End>0,6500,Status);
        try
        {
            read.SelectedItem=name;
            write.SelectedItem=name;
            Ready();
            var first=Live("input");
            Check(first==Live("output") && first.Inputs.Length>=2 && first.Outputs.Length>=2,"duplex");
            int[] ins=[0,first.Inputs.Length-1],outs=[0,first.Outputs.Length-1];
            main.InChannel.Select(ins);
            main.OutChannel.Select(outs);
            main.Sync.IsChecked=true;
            main.Sync.RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent));
            var before=main.CreateTone(false);
            Check(main.Power.IsChecked!=true,"silent start");
            Reset();
            Wait();
            Check(!main.InChannel.IsEnabled && !main.OutChannel.IsEnabled && Equals(read.SelectedItem,name)
                && Equals(write.SelectedItem,name),"pending selections");
            Ready();
            var second=Live("input");
            Check(second!=first && second==Live("output"),"single shared reopen");
            Check(main.InChannel.Selected.SequenceEqual(ins) && main.OutChannel.Selected.SequenceEqual(outs),"routes");
            Check(main.Sync.IsChecked==true && !second.Output.Enabled && second.Output.Hertz==before.Hertz,"generator");
            Console.WriteLine($"Reset PASS {name} {second.Rate} Hz {second.Frames} frames");
            // Mimic a changed buffer preference without writing to the hardware.
            typeof(Session).GetField("reported",flags).SetValue(second,null);
            Wait(); Ready();
            Check(!Live("input").Interrupted && main.InRate.SelectedItem.Equals(main.OutRate.SelectedItem)
                && main.InBuffer.SelectedItem.Equals(main.OutBuffer.SelectedItem),"poll / settings");
            Console.WriteLine("Parameter polling PASS");
            Reset(); Wait();
            write.SelectedIndex=0;
            Ready();
            Check(Live("output")==null && main.OutDriver.SelectedIndex==0,"one side cancelled");
            Reset();Wait();
            read.SelectedIndex=0;
            var idle=Stopwatch.StartNew();
            WaitForUi(()=>idle.ElapsedMilliseconds>1000,3000,Status);
            Check(Live("input")==null && Live("output")==null && !Status().Contains("自动重连"),"cancel");
            Console.WriteLine("Cancel PASS");
        }
        finally {read.SelectedIndex=write.SelectedIndex=0;main.Close();}
    }
}
