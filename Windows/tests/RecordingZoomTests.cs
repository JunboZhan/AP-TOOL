using System.Windows.Media;
using System.Windows.Media.Imaging;
using APTool;

partial class Verify
{
    static unsafe void FeedSine(Recording rec)
    {
        int* samples=stackalloc int[480];
        for (int i=0;i<480;i++)
            samples[i]=(int)(Math.Pow(10,-6.8/20)*int.MaxValue*Math.Sin(i*Math.Tau/48));
        var buffers=new nint[32];
        buffers[4]=buffers[5]=(nint)samples;
        for (int block=0;block<235;block++)
        {
            rec.Push(buffers);
            if (block%50==49)
                Check(SpinWait.SpinUntil(()=>rec.Frames==(block+1)*480,2000),"sine drain");
        }
    }

    static void VerifyCrossings(RecordingPlot plot)
    {
        // Verify the pixels WPF actually paints. Seven zero crossings must be
        // separated at every height, including where the old clamp drew plateaus.
        int width=(int)plot.ActualWidth, height=(int)plot.ActualHeight;
        var bmp=new RenderTargetBitmap(width,height,96,96,PixelFormats.Pbgra32);
        bmp.Render(plot);
        var pixels=new byte[4*width*height];
        bmp.CopyPixels(pixels,width*4,0);
        for (int y=35; y<height-3; y++)
        {
            int runs=0, lit=0;
            bool previous=false;
            for (int x=88; x<width-24; x++)
            {
                int pos=(y*width+x)*4;
                bool blue=pixels[pos]>142 && pixels[pos]-pixels[pos+2]>55;
                if (blue && !previous) runs++;
                if (blue) lit++;
                previous=blue;
            }
            Check(runs==7 && lit<=21,$"1478x row {y}: {runs} runs and {lit} pixels");
        }
        Console.WriteLine("1478x recording zoom, clipping and anchor PASS");
    }
}
