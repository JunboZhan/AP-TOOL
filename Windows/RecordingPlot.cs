using System.Globalization;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;

namespace APTool;

public sealed class RecordingPlot : FrameworkElement
{
    private double Left=>AmplitudeUnit=="Float" ? 114 : 88;
    private const double Right=24, Top=32;
    private static readonly Typeface Font = new("Segoe UI, Microsoft YaHei UI");
    private static readonly Pen GridLine = new(new SolidColorBrush(Color.FromRgb(44,59,78)),1);
    private static readonly Pen Zero = new(new SolidColorBrush(Color.FromRgb(74,92,112)),1);
    private static readonly Brush Panel = new SolidColorBrush(Color.FromRgb(16,23,34));
    private static readonly Brush Muted = new SolidColorBrush(Color.FromRgb(165,183,204));
    private Recording? take;
    private readonly RecordingEnvelope envelope=new();
    private float[] samples=[];
    private int cachedStart,cachedEnd;
    private bool[] visible=[];
    internal int VisibleCount => visible.Count(x=>x);
    private Point? drag;
    private static readonly ViewAxis FullScale=new(-1.1,2.2);
    private double Peak => take?.Maximum.Max() ?? 0;
    internal ViewAxis TimeAxis { get; private set; }
    internal ViewAxis AmplitudeAxis { get; private set; }=FullScale;
    internal double Gain => FullScale.Span/AmplitudeAxis.Span;
    internal double First => TimeAxis.Start;
    internal double SpanFrames => TimeAxis.Span;
    internal const string AutoTime="自动";
    private string timeUnit=AutoTime;
    internal string AmplitudeUnit { get; private set; }="FS";
    internal string TimeUnit => timeUnit==AutoTime
        ? (take!=null && SpanFrames/take.Rate<.5 ? "ms" : "s") : timeUnit;
    private double UnitsPerFrame => take==null ? 1 : TimeUnit switch
    {
        "ms"=>1000.0/take.Rate, "s"=>1.0/take.Rate, _=>1
    };
    internal string TimeRange
    {
        get
        {
            if (take==null) return "";
            if (TimeUnit=="采样点")
                return $"{Math.Ceiling(First):0} – {Math.Ceiling(TimeAxis.End)-1:0} 采样点";
            double scale=UnitsPerFrame;
            return $"{First*scale:0.#########} – {TimeAxis.End*scale:0.#########} {TimeUnit}";
        }
    }

    // Keep the viewport in frames and FS. Changing units only relabels the axes.
    internal void SetUnits(string time,string amplitude)
    {
        timeUnit=time;
        AmplitudeUnit=amplitude;
        InvalidateVisual();
        ViewChanged?.Invoke();
    }

    internal event Action? ViewChanged;
    private double PlotWidth => ActualWidth-Left-Right;
    private double PlotHeight => ActualHeight-Top;
    private bool Inside(Point p) => take!=null && PlotWidth>0 && PlotHeight>0 &&
        p.X>=Left && p.X<=ActualWidth-Right && p.Y>=Top && p.Y<=ActualHeight;

    internal void ShowTake(Recording? value)
    {
        take=value;
        envelope.Reset();
        cachedStart=cachedEnd=0;
        if (value==null) samples=[];
        visible=Enumerable.Repeat(true,value?.Count ?? 0).ToArray();
        AutoFit((value?.Frames ?? 0)*.5,true);
    }

    internal void AutoFit(double center,bool opening=false)
    {
        if (take!=null && PeriodicView.Find(take,visible,center,opening) is { } fit)
        {
            TimeAxis=fit.Time;
            AmplitudeAxis=fit.Amplitude;
            Changed();
        }
        else Reset();
    }

    internal void SetVisible(bool[] channels)
    {
        if (channels.Length!=take?.Count) return;
        visible=channels;
        InvalidateVisual();
    }

    internal void Reset()
    {
        TimeAxis=new(0,take?.Frames ?? 0);
        ResetAmplitude();
    }

    internal void ResetAmplitude()
    {
        double scale=Math.Max(1,Peak);
        AmplitudeAxis=new(FullScale.Start*scale,FullScale.Span*scale);
        Changed();
    }

    private void Changed()
    {
        TimeAxis=TimeAxis.Limit(0,take?.Frames ?? 0);
        InvalidateVisual();
        ViewChanged?.Invoke();
    }

    internal void Move(double first)
    {
        TimeAxis=new(first,SpanFrames);
        Changed();
    }

    internal void Zoom(double x,double y,double delta,ModifierKeys keys=ModifierKeys.None)
    {
        if (take==null) return;
        double factor=ViewAxis.WheelFactor(delta);
        bool yOnly=keys.HasFlag(ModifierKeys.Control);
        if (!yOnly) TimeAxis=TimeAxis.Zoom(x,factor,Math.Min(8,take.Frames),take.Frames);
        if (yOnly || !keys.HasFlag(ModifierKeys.Shift)) AmplitudeAxis=AmplitudeAxis.ZoomFS(y,factor,Peak);
        Changed();
    }

    internal void Pan(double dx,double dy)
    {
        if (take==null) return;
        TimeAxis=TimeAxis.Move(-dx);
        AmplitudeAxis=AmplitudeAxis.PanFS(dy,Peak);
        Changed();
    }

    protected override void OnMouseWheel(MouseWheelEventArgs e)
    {
        var p=e.GetPosition(this);
        if (!Inside(p)) return;
        Zoom((p.X-Left)/PlotWidth,(ActualHeight-p.Y)/PlotHeight,e.Delta,Keyboard.Modifiers);
        e.Handled=true;
    }
    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        var p=e.GetPosition(this);
        if (!Inside(p)) return;
        if (e.ClickCount==2) AutoFit(TimeAxis.At((p.X-Left)/PlotWidth));
        else if (CaptureMouse()) { drag=p; Cursor=Cursors.SizeAll; }
        e.Handled=true;
    }
    protected override void OnMouseMove(MouseEventArgs e)
    {
        if (drag is not Point old || !IsMouseCaptured || PlotWidth<=0 || PlotHeight<=0) return;
        drag=e.GetPosition(this);
        Pan((drag.Value.X-old.X)/PlotWidth,(drag.Value.Y-old.Y)/PlotHeight);
    }
    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        if (IsMouseCaptured) ReleaseMouseCapture();
    }
    protected override void OnLostMouseCapture(MouseEventArgs e)
    {
        drag=null;
        Cursor=null;
        base.OnLostMouseCapture(e);
    }

    protected override void OnRender(DrawingContext dc)
    {
        dc.DrawRectangle(Panel,null,new Rect(RenderSize));
        if (take is not Recording audio || PlotWidth<30 || ActualHeight<=Top || SpanFrames<=0) return;
        double dpi=VisualTreeHelper.GetDpi(this).PixelsPerDip;
        void Text(string label,double x,double y,Brush brush,double align=0)
        {
            var text=new FormattedText(label,CultureInfo.CurrentCulture,FlowDirection.LeftToRight,Font,12,brush,dpi);
            dc.DrawText(text,new Point(x-text.Width*align,y-text.Height*.5));
        }
        double width=PlotWidth, height=PlotHeight, mid=Top+height/2;
        double X(double frame) => Left+TimeAxis.Fraction(frame)*width;
        var axis=AmplitudeAxis;
        double Y(double value) => ActualHeight-axis.Fraction(value)*height;
        double unit=UnitsPerFrame;
        Text(AmplitudeUnit,Left-10,15,Muted,1);
        Text(TimeUnit,ActualWidth-4,15,Muted,1);
        bool integer=AmplitudeUnit is "Int32" or "Hex";
        double yStep=TracePlot.Step(axis.Span,Math.Max(3,(int)(height/26)));
        if (integer) yStep=Math.Max(yStep,1.0/2147483648);
        double yBase=Math.Ceiling(axis.Start/yStep);
        for (int j=0;j<100;j++)
        {
            double level=(yBase+j)*yStep;
            if (level>axis.End) break;
            double y=Y(level);
            dc.DrawLine(level==0 ? Zero : GridLine,new Point(Left,y),new Point(Left+width,y));
            if (!integer || Math.Abs(level)<=1)
                Text(TracePlot.Amplitude(level,AmplitudeUnit,yStep),Left-10,y,Muted,1);
        }
        double tick=TracePlot.Step(SpanFrames*unit,Math.Max(3,(int)(width/110)));
        if (TimeUnit=="采样点") tick=Math.Max(1,Math.Ceiling(tick));
        double initial=Math.Ceiling(First*unit/tick);
        double labelEnd=Left-4;
        for (int j=0;j<width/40+2;j++)
        {
            double time=(initial+j)*tick;
            double x=X(time/unit);
            if (x>Left+width+.01) break;
            dc.DrawLine(GridLine,new Point(x,Top),new Point(x,ActualHeight));
            if (TimeUnit=="采样点" && time>=TimeAxis.End) continue;
            var label=new FormattedText($"{time:0.#########}",CultureInfo.CurrentCulture,FlowDirection.LeftToRight,Font,12,Muted,dpi);
            double left=Math.Max(Left,x-label.Width*.5);
            if (left<labelEnd || left+label.Width>ActualWidth-(TimeUnit=="采样点" ? 48 : 28)) continue;
            dc.DrawText(label,new Point(left,15-label.Height*.5));
            labelEnd=left+label.Width+8;
        }

        int shown=VisibleCount;
        if (shown==0)
        {
            Text("已隐藏全部通道，请在右侧勾选通道",Left+width/2,mid-16,Muted,.5);
            return;
        }
        var area=new Rect(Left,Top,width,height);
        var (peakLevel,step)=audio.Resolution(SpanFrames/width);
        bool smooth=SpanFrames<=2*width;
        int padding=smooth ? ScopeInterpolation.Padding : 0;
        int first=Math.Max(0,(int)First-padding);
        int end=Math.Min((int)audio.Frames,(int)Math.Ceiling(TimeAxis.End)+padding+1);
        if (peakLevel<0 && (first<cachedStart || end>cachedEnd))
        {
            // Read a margin on both sides so small pans and zooms stay in RAM.
            int margin=Math.Max(256,(end-first)/2);
            int start=Math.Max(0,first-margin);
            int stop=Math.Min((int)audio.Frames,end+margin);
            int length=(stop-start)*audio.Count;
            if (samples.Length<length) samples=new float[Math.Max(length,samples.Length*2)];
            cachedStart=cachedEnd=0;
            try { audio.Read(start,samples.AsSpan(0,length)); }
            catch (Exception ex) { Text($"无法读取录音。{ex.Message}",12,56,Brushes.Orange); return; }
            cachedStart=start;
            cachedEnd=stop;
        }
        envelope.Draw(dc,area,audio,TimeAxis,axis,visible,peakLevel,step,samples,cachedStart);
    }
}
