using System.Globalization;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;

namespace APTool;

internal readonly record struct ViewAxis(double Start,double Span)
{
    public static double WheelFactor(double delta) => Math.Pow(1.25,-delta/120);
    public ViewAxis ZoomFS(double anchor,double factor,double peak)
    {
        double min=peak>0 ? Math.Min(peak,1)*2e-7 : 2e-7;
        return Zoom(anchor,factor,Math.Min(Span,min),Math.Max(Span,Math.Max(32,4*peak)));
    }
    public ViewAxis PanFS(double fraction,double peak)
    {
        double bound=Math.Max(1,peak)+Span;
        return Move(fraction).Limit(-bound,bound);
    }
    public double End => Start+Span;
    public double At(double fraction) => Start+Span*fraction;
    public double Fraction(double value) => (value-Start)/Span;
    public ViewAxis Zoom(double anchor,double factor,double min,double max)
    {
        double next = Math.Clamp(Span*factor,min,max);
        return new(At(anchor)-next*anchor,next);
    }
    public ViewAxis Move(double fraction) => new(Start+Span*fraction,Span);
    public ViewAxis Limit(double min,double max) => new(Math.Clamp(Start,min,Math.Max(min,max-Span)),Span);
}

public sealed class TracePlot : FrameworkElement
{
    private static readonly Typeface Font = new("Segoe UI, Microsoft YaHei UI");
    private static readonly Pen Major = new(new SolidColorBrush(Color.FromRgb(51,68,88)),1);
    private static readonly Pen Minor = new(new SolidColorBrush(Color.FromRgb(34,47,64)),1);
    private static readonly Brush Background = new SolidColorBrush(Color.FromRgb(16,23,34));
    private static readonly Brush Labels = new SolidColorBrush(Color.FromRgb(174,192,213));
    internal Frame? Current { get; private set; }
    internal bool Interpolate { get; set; } = true;
    private string prompt = "等待输入信号";
    private Rect area;
    private Point? drag;
    private ViewAxis? manualY;
    internal ViewAxis X { get; private set; } = new(0,1);
    internal ViewAxis Y => manualY ?? DefaultY;
    private bool LogAmplitude => Current?.Range is { Fft:true, YUnit:"dBFS" };
    private ViewAxis DefaultY
    {
        get
        {
            if (Current == null) return new(-1,2);
            double peak = Current.MaxAmplitude;
            if (LogAmplitude)
            {
                double top=Math.Max(6,6*Math.Ceiling((Spectrum.Decibels(peak)+2)/6));
                double bottom=-Current.Range.DbDepth-6;
                return new(bottom,top-bottom);
            }
            double upper = peak <= 1e-10 ? 1 : 1.1*Math.Pow(2,Math.Ceiling(Math.Log2(peak/1.05)));
            return Current.Range.Fft ? new(0,upper) : new(-upper,2*upper);
        }
    }

    internal void Update(Frame? frame,string message = "")
    {
        if (frame != null && previous != frame.Range)
        {
            var next=frame.Range;
            if (previous==null || (previous with {XUnit=next.XUnit,YUnit=next.YUnit})!=next)
                ResetView();
            else if (next.Fft && previous.YUnit!=next.YUnit)
                manualY=null;
            previous=next;
        }
        Current = frame;
        prompt = message;
        InvalidateVisual();
    }
    private PlotRange? previous;

    internal void ResetView()
    {
        X = new(0,1);
        manualY = null;
        InvalidateVisual();
    }

    private ViewAxis BoundX(ViewAxis axis)
    {
        if (Current?.Range is not { Fft:true } r) return axis.Limit(-.5,1.5);
        double margin = .25*axis.Span;
        return axis.Limit((r.Log ? r.Map(1) : 0)-margin,r.Map(r.Rate/2)+margin);
    }

    internal void Zoom(double x,double y,double delta,bool yOnly)
    {
        if (Current == null) return;
        double factor = ViewAxis.WheelFactor(delta);
        if (!yOnly) X = BoundX(X.Zoom(x,factor,1.0/4096,Current.Range.Fft ? 1.5 : 2));
        manualY = LogAmplitude ? Y.Zoom(y,factor,Math.Min(Y.Span,320/1e7),Math.Max(640,DefaultY.Span*2))
            : Y.ZoomFS(y,factor,Current.MaxAmplitude);
        InvalidateVisual();
    }

    internal void Pan(double dx,double dy)
    {
        if (Current == null) return;
        X = BoundX(X.Move(-dx));
        manualY = LogAmplitude ? Y.Move(dy).Limit(-320-Y.Span,Math.Max(32,DefaultY.End)+Y.Span)
            : Y.PanFS(dy,Current.MaxAmplitude);
        InvalidateVisual();
    }

    protected override void OnMouseWheel(MouseWheelEventArgs e)
    {
        var p = e.GetPosition(this);
        if (Current == null || !area.Contains(p)) return;
        Zoom((p.X-area.Left)/area.Width,(area.Bottom-p.Y)/area.Height,e.Delta,
            Keyboard.Modifiers.HasFlag(ModifierKeys.Control));
        e.Handled = true;
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        var p = e.GetPosition(this);
        if (Current == null || !area.Contains(p)) return;
        if (e.ClickCount == 2) ResetView();
        else if (CaptureMouse()) { drag = p; Cursor = Cursors.SizeAll; }
        e.Handled = true;
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        if (drag is not Point start || !IsMouseCaptured) return;
        var p = e.GetPosition(this);
        if (area.Width > 0 && area.Height > 0) Pan((p.X-start.X)/area.Width,(p.Y-start.Y)/area.Height);
        drag = p;
    }

    protected override void OnMouseLeftButtonUp(MouseButtonEventArgs e)
    {
        if (IsMouseCaptured) ReleaseMouseCapture();
    }

    protected override void OnLostMouseCapture(MouseEventArgs e)
    {
        drag = null;
        Cursor = null;
        base.OnLostMouseCapture(e);
    }

    internal static string Amplitude(double y,string unit,double step=1)
    {
        if (unit=="Float")
        {
            if (Math.Abs(y)>=10000 || step<1e-9 || (y!=0 && Math.Abs(y)<1e-6)) return $"{y:G9}";
            int digits=Math.Clamp(1-(int)Math.Floor(Math.Log10(step)),6,10);
            return y.ToString($"F{digits}",CultureInfo.InvariantCulture);
        }
        if (unit=="%FS") return $"{y*100:G8}";
        if (unit!="Hex" && unit!="Int32") return $"{y:G8}";
        int sample = (int)Math.Clamp(Math.Round(y*2147483648.0),int.MinValue,int.MaxValue);
        return unit=="Hex" ? sample.ToString("X8") : sample.ToString();
    }

    internal static double Step(double extent,int ticks)
    {
        double raw = extent / ticks;
        double power = Math.Pow(10,Math.Floor(Math.Log10(raw)));
        return power * ((raw/power) switch { <= 1 => 1, <= 2 => 2, <= 2.5 => 2.5, <= 5 => 5, _ => 10 });
    }

    protected override void OnRender(DrawingContext dc)
    {
        double dpi = VisualTreeHelper.GetDpi(this).PixelsPerDip;
        void Text(string label,double x,double y,double align = .5)
        {
            var text = new FormattedText(label,CultureInfo.CurrentCulture,FlowDirection.LeftToRight,Font,12,Labels,dpi);
            dc.DrawText(text,new Point(x-align*text.Width,y-text.Height/2));
        }
        if (Current is not Frame view)
        {
            Text(prompt,ActualWidth/2,ActualHeight/2);
            return;
        }
        var range = view.Range;
        double left = range.YUnit=="Float" ? 114 : range.Fft ? 82 : 100, top = 27;
        double w = ActualWidth-left-26, h = ActualHeight-top-49;
        if (w < 50 || h < 50) return;
        area = new Rect(left,top,w,h);
        dc.DrawRectangle(Background,Major,area);
        Text(range.YUnit, left,10,0);
        Text(range.XUnit,left+w/2,ActualHeight-9);
        var yAxis = Y;
        double yStep = Step(yAxis.Span,Math.Max(3,(int)(h/24)));
        bool integer = range.YUnit is "Hex" or "Int32";
        if (integer) yStep = Math.Max(yStep,1.0/2147483648);
        double yBase = Math.Ceiling(yAxis.Start/yStep);
        for (int i=0;i<100;i++)
        {
            double value = (yBase+i)*yStep;
            if (value > yAxis.End) break;
            double y = area.Bottom-h*yAxis.Fraction(value);
            dc.DrawLine(value == 0 ? new Pen(Labels,1) : Major,new Point(left,y),new Point(left+w,y));
            if (!integer || Math.Abs(value)<=1) Text(Amplitude(value,range.YUnit,yStep),left-9,y,1);
        }

        double last = double.NegativeInfinity;
        void Vertical(double value,string label,bool major)
        {
            double x = left+w*X.Fraction(range.Map(value));
            dc.DrawLine(major ? Major : Minor,new Point(x,top),new Point(x,top+h));
            if (major && x-last >= 59)
            {
                Text(label,x,top+h+15);
                last = x;
            }
        }
        double min = range.Unmap(X.Start), max = range.Unmap(X.End);
        if (range.Log && max/min > 5)
        {
            for (double decade = Math.Pow(10,Math.Floor(Math.Log10(min))); decade <= max; decade *= 10)
                for (int j=1; j<10; j++)
                {
                    double f = decade*j;
                    if (f < min || f > max) continue;
                    Vertical(f,f >= 1000 ? $"{f/1000:g}k" : $"{f}",j is 1 or 2 or 5);
                }
        }
        else
        {
            double scale = range.XUnit switch { "s" => 1/range.Rate, "ms" => 1000/range.Rate, _ => 1 };
            double step = Step((max-min)*scale,Math.Max(3,(int)(w/75)));
            if (range.XUnit == "采样点") step = Math.Max(1,Math.Ceiling(step));
            double first = Math.Ceiling(min*scale/step);
            for (int i=0; i<100; i++)
            {
                double value = (first+i)*step;
                if (value > max*scale) break;
                if (range.Fft && value<0) continue;
                Vertical(value/scale,$"{value:G8}",true);
            }
        }
        dc.PushClip(new RectangleGeometry(area));
        foreach (var trace in view.Lines)
            DrawLine(dc,trace,range,min,max,yAxis);
        dc.Pop();
    }

    private void DrawLine(DrawingContext dc,Trace trace,PlotRange range,double min,double max,ViewAxis yAxis)
    {
        var path = new StreamGeometry();
        using (var draw = path.Open())
        {
            if (!range.Fft && Interpolate && max-min <= 2*area.Width)
            {
                // Budget by visible pixels, not the entire capture. Re-evaluate on zoom and pan.
                int segments = (int)Math.Ceiling(Math.Min(4*area.Width,Math.Max(64,96*(max-min))));
                for (int i=0; i<=segments; i++)
                {
                    double x = (double)i/segments;
                    double value = ScopeInterpolation.At(trace.Samples,trace.Origin+min+x*(max-min));
                    var point = new Point(area.Left+area.Width*x,area.Bottom-area.Height*yAxis.Fraction(value));
                    if (i==0) draw.BeginFigure(point,false,false);
                    else draw.LineTo(point,true,false);
                }
            }
            else DrawEnvelope(draw,trace,range,min,max,yAxis);
        }
        path.Freeze();
        dc.DrawGeometry(null,new Pen(Meter.Palette[trace.Index],range.Fft ? 1.05 : 1.6),path);
    }

    private void DrawEnvelope(StreamGeometryContext draw,Trace trace,PlotRange range,double min,double max,ViewAxis yAxis)
    {
        var data = trace.Samples;
        double step = range.Fft ? range.Rate/(2*(data.Length-1)) : 1;
        double offset = trace.Origin;
        int start = Math.Max(range.Log ? 1 : 0,(int)Math.Floor(min/step+offset));
        int end = Math.Min(data.Length-1,(int)Math.Ceiling(max/step+offset));
        if (start > end) return;
        bool first = true;
        void Emit(int i)
        {
            double x = X.Fraction(range.Map((i-offset)*step));
            double amplitude=LogAmplitude ? Spectrum.Decibels(data[i]) : data[i];
            var point = new Point(area.Left+area.Width*x,area.Bottom-area.Height*yAxis.Fraction(amplitude));
            if (first) draw.BeginFigure(point,false,false);
            else draw.LineTo(point,true,false);
            first = false;
        }
        // Group by screen column only after zoom. Keep both peaks in time order.
        int low = start, high = start;
        double boundary = range.Unmap(X.At(1/area.Width))/step+offset;
        for (int i=start; i<=end; i++)
        {
            if (i >= boundary && i>start)
            {
                Emit(Math.Min(low,high));
                if (low!=high) Emit(Math.Max(low,high));
                low = high = i;
                double column = Math.Floor(area.Width*X.Fraction(range.Map((i-offset)*step)));
                boundary = range.Unmap(X.At((column+1)/area.Width))/step+offset;
            }
            if (data[i]<data[low]) low = i;
            if (data[i]>data[high]) high = i;
        }
        Emit(Math.Min(low,high));
        if (low!=high) Emit(Math.Max(low,high));
    }
}
