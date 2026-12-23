using System.Diagnostics;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using APTool;

partial class Verify
{
    static void BenchmarkRecording()
    {
        var app=new App();
        var driver=TestDriver();
        using var rec=driver.Active=new Recording(driver,Enumerable.Range(0,16).ToArray());
        FeedRecording(driver,480);
        rec.Stop();
        rec.Finished.Wait();
        const int width=1024,height=440;
        var plot=new RecordingPlot();
        plot.ShowTake(rec);
        plot.Measure(new Size(width,height));
        plot.Arrange(new Rect(0,0,width,height));
        var bmp=new RenderTargetBitmap(width,height,96,96,PixelFormats.Pbgra32);
        void Frame()
        {
            plot.UpdateLayout();
            bmp.Render(plot);
        }
        foreach (int steps in new[]{12,12,36})
        {
            plot.Reset();
            plot.Zoom(.45,.5,120*steps,ModifierKeys.Shift);
            Frame();
            long allocated=GC.GetAllocatedBytesForCurrentThread();
            var watch=Stopwatch.StartNew();
            for (int j=0;j<12;j++)
            {
                plot.Zoom(.45,.5,-120,ModifierKeys.Shift);
                Frame();
            }
            watch.Stop();
            Console.WriteLine($"16 channels, {rec.Frames} frames, offset {steps}, 12 zoom-out steps: {watch.Elapsed.TotalMilliseconds:F1} ms, UI allocations {(GC.GetAllocatedBytesForCurrentThread()-allocated)/1024:N0} KiB");
        }
    }
}
