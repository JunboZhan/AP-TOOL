using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace APTool;

// For dense data, draw each pixel once instead of stroking thousands of
// overlapping vertical segments. A bit per track marks the ends of a run.
internal sealed class RecordingEnvelope
{
    private WriteableBitmap? bitmap;
    private int[] pixels=[], active=[];
    private readonly int[] colors=new int[1<<ChannelPicker.Limit];
    private Recording.Peak[] columns=[];
    private ViewAxis indexedTime;
    private int indexedWidth;

    private double[] detail=[], channelData=[];
    private ViewAxis detailTime;
    private int detailSegments,validTracks;

    public void Reset() { indexedWidth=0; validTracks=0; }

    private int ColorFor(int mask)
    {
        if (mask==0) return 0;
        if (colors[mask]!=0) return colors[mask];
        int r=0,g=0,b=0,n=0;
        for (int i=0; i<ChannelPicker.Limit; i++)
        {
            if ((mask & (1<<i))==0) continue;
            var color=((SolidColorBrush)Meter.Palette[i]).Color;
            r+=color.R; g+=color.G; b+=color.B; n++;
        }
        int opacity=n==1 ? 235 : 216;
        int divisor=255*n;
        return colors[mask]=(opacity<<24) | (r*opacity/divisor<<16) | (g*opacity/divisor<<8) | b*opacity/divisor;
    }

    public void Draw(DrawingContext dc,Rect area,Recording audio,ViewAxis time,ViewAxis axis,
        bool[] visible,int level,int step,float[] samples,int first)
    {
        int w=(int)Math.Ceiling(area.Width),h=(int)Math.Ceiling(area.Height);
        if (bitmap==null || bitmap.PixelWidth!=w || bitmap.PixelHeight!=h)
        {
            bitmap=new WriteableBitmap(w,h,96,96,PixelFormats.Pbgra32,null);
            pixels=new int[w*h];
            active=new int[w];
        }
        else { Array.Clear(pixels); Array.Clear(active); }

        if (time.Span<=2*area.Width)
            DrawDetails(audio,time,axis,visible,samples,first,w,h);
        else
            DrawPeaks(audio,time,axis,visible,level,step,samples,first,w,h);
        bitmap.WritePixels(new Int32Rect(0,0,w,h),pixels,w*4,0);
        dc.DrawImage(bitmap,area);
    }

    private void DrawPeaks(Recording audio,ViewAxis time,ViewAxis axis,bool[] visible,
        int level,int step,float[] samples,int first,int w,int h)
    {
        if (indexedWidth!=w || indexedTime!=time)
        {
            if (columns.Length<w*audio.Count) columns=new Recording.Peak[w*audio.Count];
            int pos=(int)(time.Start/step);
            int limit=(int)((audio.Frames+step-1)/step);
            for (int x=0;x<w;x++)
            {
                int end=Math.Min(limit,(int)Math.Ceiling(time.At((x+1.0)/w)/step));
                int begin=Math.Min(pos,end-1);
                for (int c=0;c<audio.Count;c++)
                {
                    Recording.Peak peak;
                    if (level>=0)
                    {
                        peak=audio.AtGroup(begin,c,level);
                        for (int j=begin+1;j<end;j++)
                        {
                            var p=audio.AtGroup(j,c,level);
                            peak.Low=Math.Min(peak.Low,p.Low);
                            peak.High=Math.Max(peak.High,p.High);
                        }
                    }
                    else
                    {
                        int index=(begin-first)*audio.Count+c;
                        peak.Low=peak.High=samples[index];
                        for (int j=begin+1;j<end;j++) peak.Add(samples[index+=audio.Count]);
                    }
                    columns[c*w+x]=peak;
                }
                pos=end;
            }
            indexedWidth=w;
            indexedTime=time;
        }

        double Y(double value) => h*(1-axis.Fraction(value));
        for (int c=0;c<audio.Count;c++)
        {
            if (!visible[c]) continue;
            int bit=1<<c;
            var track=columns.AsSpan(c*w,w);
            for (int x=0;x<w;x++)
            {
                var p=track[x];
                double top=Y(p.High),bottom=Y(p.Low);
                if (x>0)
                {
                    top=Math.Min(top,(Y(track[x-1].Low)+Y(p.High))*.5);
                    bottom=Math.Max(bottom,(Y(track[x-1].High)+Y(p.Low))*.5);
                }
                if (x+1<w)
                {
                    top=Math.Min(top,(Y(track[x+1].Low)+Y(p.High))*.5);
                    bottom=Math.Max(bottom,(Y(track[x+1].High)+Y(p.Low))*.5);
                }
                if (bottom<0 || top>=h) continue;
                int from=(int)Math.Max(0,top), to=(int)Math.Min(h,bottom+1);
                pixels[from*w+x]^=bit;
                if (to<h) pixels[to*w+x]^=bit;
            }
        }
        for (int i=0;i<pixels.Length;)
            for (int x=0;x<w;x++,i++)
            {
                int mask=active[x]^=pixels[i];
                pixels[i]=mask==0 ? 0 : colors[mask]!=0 ? colors[mask] : ColorFor(mask);
            }
    }

    private void DrawDetails(Recording audio,ViewAxis time,ViewAxis axis,bool[] visible,
        float[] samples,int first,int w,int h)
    {
        int segments=(int)Math.Ceiling(Math.Min(4*w,96*time.Span));
        if (detailTime!=time || detailSegments!=segments)
        {
            validTracks=0;
            detailTime=time;
            detailSegments=segments;
        }
        int length=audio.Count*(segments+1);
        if (detail.Length<length) detail=new double[length];
        int start=Math.Max(0,(int)time.Start-ScopeInterpolation.Padding);
        int count=Math.Min((int)audio.Frames,(int)Math.Ceiling(time.End)+ScopeInterpolation.Padding+1)-start;
        if (channelData.Length<count) channelData=new double[count*2];
        for (int c=0;c<audio.Count;c++)
        {
            if (!visible[c]) continue;
            var trace=detail.AsSpan(c*(segments+1),segments+1);
            if ((validTracks & (1<<c))==0)
            {
                for (int i=0;i<count;i++) channelData[i]=samples[(start+i-first)*audio.Count+c];
                for (int i=0;i<=segments;i++)
                {
                    double t=Math.Min(time.At((double)i/segments)-start,count-1);
                    int k=(int)t;
                    trace[i]=k>=ScopeInterpolation.Padding && k+ScopeInterpolation.Padding<count
                        ? ScopeInterpolation.At(channelData,t)
                        : channelData[k]+(t-k)*(channelData[Math.Min(k+1,count-1)]-channelData[k]);
                }
                validTracks|=1<<c;
            }

            var color=((SolidColorBrush)Meter.Palette[c]).Color;
            double x0=0,y0=h*(1-axis.Fraction(trace[0]));
            for (int i=1;i<=segments;i++)
            {
                double x1=(double)i*w/segments,y1=h*(1-axis.Fraction(trace[i]));
                if (Math.Max(y0,y1)>=0 && Math.Min(y0,y1)<h)
                    Line(x0,y0,x1,y1,color,w,h);
                x0=x1; y0=y1;
            }
        }
    }

    // Walk the longer axis of each segment. Limit the pixels visited, never
    // the endpoints, so tall peaks cannot turn into artificial plateaus.
    private void Line(double x0,double y0,double x1,double y1,Color color,int w,int h)
    {
        bool steep=Math.Abs(y1-y0)>x1-x0;
        if (steep)
        {
            (x0,y0)=(y0,x0);
            (x1,y1)=(y1,x1);
            if (x1<x0) { (x0,x1)=(x1,x0); (y0,y1)=(y1,y0); }
        }
        int major=steep ? h : w, minor=steep ? w : h;
        int start=(int)Math.Ceiling(Math.Max(0,x0));
        int end=(int)Math.Ceiling(Math.Min(major,x1));
        if (start>=end) return;
        double slope=(y1-y0)/(x1-x0);
        double y=y0+(start-x0)*slope;
        for (int x=start;x<end;x++,y+=slope)
        {
            int row=(int)Math.Floor(y);
            int pos=steep ? x*w+row : row*w+x;
            int fraction=(int)((y-row)*352);
            if ((uint)row<(uint)minor) Blend(pos,color,Math.Min(256,352-fraction));
            if ((uint)(row+1)<(uint)minor) Blend(pos+(steep ? 1 : w),color,Math.Min(256,fraction));
        }
    }

    private void Blend(int i,Color color,int opacity)
    {
        int old=pixels[i], rest=256-opacity;
        int b=((old&255)*rest+color.B*opacity)>>8;
        int g=(((old>>8)&255)*rest+color.G*opacity)>>8;
        int r=(((old>>16)&255)*rest+color.R*opacity)>>8;
        int a=(((old>>>24)*rest)+255*opacity)>>8;
        pixels[i]=a<<24 | r<<16 | g<<8 | b;
    }
}
