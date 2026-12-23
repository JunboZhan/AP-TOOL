using System.Globalization;
using System.Windows;
using System.Windows.Input;
using System.Windows.Media;

namespace APTool;

/// <summary>THD+N over time plot: X axis seconds, Y axis THD+N in dB/%/ppm.</summary>
public sealed class ThdTrendPlot : FrameworkElement
{
    private static readonly Typeface Regular = new("Segoe UI, Microsoft YaHei UI");
    private static readonly Typeface Numbers = new("Consolas");
    private static readonly Brush Background = Frozen(16, 23, 34);
    private static readonly Brush PlotBackground = Frozen(19, 28, 40);
    private static readonly Brush Labels = Frozen(174, 192, 213);
    private static readonly Brush HoverValue = Frozen(240, 244, 250);
    private static readonly Brush BoxFill = FrozenAlpha(240, 14, 22, 33);
    private static readonly Brush HoverLine = FrozenAlpha(115, 82, 226, 194);
    private static readonly Pen Major = FrozenPen(51, 68, 88, 1);
    private static readonly Pen Grid = FrozenPen(44, 59, 78, 1);
    private static readonly Pen BoxBorder = FrozenPen(58, 77, 102, 1);
    private static readonly double[] Mantissas = [1, 2, 5];

    private ThdRecorder? recorder;
    private int lastRevision = -1;
    private int lastSession = -1;
    private ViewAxis xAxis = new(0, 1);
    private ViewAxis? manualY;
    private bool autoFollow = true;
    private ViewAxis? cachedAutoY;
    private Point? drag;
    private Point? hover;
    private Rect area;

    internal string Unit { get; set; } = "dB";

    private static Brush Frozen(byte r, byte g, byte b)
    {
        var brush = new SolidColorBrush(Color.FromRgb(r, g, b));
        brush.Freeze();
        return brush;
    }

    private static Brush FrozenAlpha(byte a, byte r, byte g, byte b)
    {
        var brush = new SolidColorBrush(Color.FromArgb(a, r, g, b));
        brush.Freeze();
        return brush;
    }

    private static Pen FrozenPen(byte r, byte g, byte b, double width)
    {
        var pen = new Pen(Frozen(r, g, b), width);
        pen.Freeze();
        return pen;
    }

    private static Brush SeriesBrush(int row)
    {
        int count = Meter.Palette.Length;
        return Meter.Palette[((row % count) + count) % count];
    }

    internal void Bind(ThdRecorder value)
    {
        recorder = value;
        lastRevision = -1;
        lastSession = -1;
        ResetView();
    }

    internal void Refresh()
    {
        if (recorder == null) return;
        if (lastSession == -1 || recorder.SessionId != lastSession)
        {
            lastSession = recorder.SessionId;
            autoFollow = true;
            manualY = null;
            cachedAutoY = null;
            xAxis = new(0, AutoSpan(recorder));
        }
        if (recorder.Revision != lastRevision)
        {
            lastRevision = recorder.Revision;
            cachedAutoY = null;
            if (autoFollow && recorder.HasData) xAxis = new(0, AutoSpan(recorder));
        }
        InvalidateVisual();
    }

    internal void ResetView()
    {
        manualY = null;
        cachedAutoY = null;
        autoFollow = true;
        xAxis = recorder != null ? new(0, AutoSpan(recorder)) : new(0, 1);
        InvalidateVisual();
    }

    private static double DataTotal(ThdRecorder rec)
    {
        double last = rec.Series.Count > 0 && rec.Series[0].Times.Count > 0 ? rec.Series[0].Times[^1] : 0;
        return Math.Max(rec.Elapsed, last);
    }

    private static double DomainMax(ThdRecorder rec) => Math.Max(1, Math.Max(DataTotal(rec) * 1.08, 1));

    private static double AutoSpan(ThdRecorder rec) => Math.Max(1.05, DataTotal(rec) * 1.05);

    private Rect AreaRect()
    {
        double left = 74, top = 28, right = 20, bottom = 44;
        return new Rect(left, top, Math.Max(0, ActualWidth - left - right), Math.Max(0, ActualHeight - top - bottom));
    }

    private static int LowerBound(List<double> values, double target)
    {
        int lo = 0, hi = values.Count;
        while (lo < hi)
        {
            int mid = (lo + hi) >> 1;
            if (values[mid] < target) lo = mid + 1; else hi = mid;
        }
        return lo;
    }

    private static int UpperBound(List<double> values, double target)
    {
        int lo = 0, hi = values.Count;
        while (lo < hi)
        {
            int mid = (lo + hi) >> 1;
            if (values[mid] <= target) lo = mid + 1; else hi = mid;
        }
        return lo;
    }

    private static int NearestIndex(List<double> values, double target)
    {
        if (values.Count == 0) return 0;
        int i = LowerBound(values, target);
        if (i <= 0) return 0;
        if (i >= values.Count) return values.Count - 1;
        return Math.Abs(values[i] - target) < Math.Abs(values[i - 1] - target) ? i : i - 1;
    }

    private ViewAxis ComputeAutoY(ThdRecorder rec)
    {
        double low = double.PositiveInfinity, high = double.NegativeInfinity;
        foreach (var series in rec.Series)
        {
            if (!rec.IsVisible(series.Channel) || series.Times.Count == 0) continue;
            var times = series.Times;
            var values = series.Values;
            int i = LowerBound(times, xAxis.Start);
            while (i < times.Count && times[i] <= xAxis.End)
            {
                double v = values[i];
                if (double.IsFinite(v))
                {
                    if (v < low) low = v;
                    if (v > high) high = v;
                }
                i++;
            }
        }
        if (!double.IsFinite(low) || !double.IsFinite(high)) return new(-120, 240);
        if (high - low < 12)
        {
            double mid = (high + low) / 2;
            low = mid - 6;
            high = mid + 6;
        }
        double step = Math.Max(0.1, TracePlot.Step(high - low, 5));
        low = Math.Floor(low / step) * step - step * 0.5;
        high = Math.Ceiling(high / step) * step + step * 0.5;
        if (high - low < step * 2) high = low + step * 2;
        return new(low, high - low);
    }

    private ViewAxis YAxisNow(ThdRecorder rec)
    {
        if (manualY is ViewAxis manual) return manual;
        if (cachedAutoY is ViewAxis cached) return cached;
        var value = ComputeAutoY(rec);
        cachedAutoY = value;
        return value;
    }

    private List<(double Value, string Label)> YTicks(ViewAxis axis, double height)
    {
        var ticks = new List<(double Value, string Label)>();
        if (Unit == "%" || Unit == "ppm")
        {
            double offset = Unit == "%" ? 2 : 6;
            double minLog = offset + axis.Start / 20;
            double maxLog = offset + axis.End / 20;
            int decMin = (int)Math.Floor(minLog) - 1;
            int decMax = (int)Math.Ceiling(maxLog) + 1;
            var values = new List<double>();
            for (int dec = decMin; dec <= decMax; dec++)
            {
                foreach (double m in Mantissas)
                {
                    double logValue = dec + Math.Log10(m);
                    double db = 20 * (logValue - offset);
                    if (db >= axis.Start - 1e-9 && db <= axis.End + 1e-9) values.Add(db);
                }
            }
            values.Sort();
            if (values.Count >= 2)
            {
                foreach (double db in values)
                    ticks.Add((db, ThdFormat.Plain(ThdFormat.UnitValue(db, Unit))));
                return ticks;
            }
        }
        double step = Math.Max(0.1, TracePlot.Step(axis.Span, Math.Max(3, (int)(height / 52))));
        double start = Math.Ceiling(axis.Start / step - 1e-9) * step;
        int guard = 0;
        for (double value = start; value <= axis.End + 1e-9 && guard < 60; value += step, guard++)
            ticks.Add((value, ThdFormat.AxisLabel(value, Unit, step)));
        return ticks;
    }

    private void Zoom(double x, double y, double delta, bool yOnly)
    {
        if (recorder == null || !recorder.HasData) return;
        double factor = ViewAxis.WheelFactor(delta);
        double domain = DomainMax(recorder);
        if (!yOnly)
        {
            double minSpan = Math.Max(0.15, domain / 4000);
            double maxSpan = Math.Max(1, domain);
            double span = Math.Clamp(xAxis.Span * factor, minSpan, maxSpan);
            double anchor = xAxis.At(x);
            double start = anchor - span * x;
            start = span >= domain ? 0 : Math.Clamp(start, 0, domain - span);
            xAxis = new(start, span);
            autoFollow = false;
        }
        var baseY = YAxisNow(recorder);
        manualY = baseY.Zoom(y, factor, Math.Min(baseY.Span, 0.5), Math.Max(3000, baseY.Span * 2));
        cachedAutoY = null;
        InvalidateVisual();
    }

    private void Pan(double dx, double dy)
    {
        if (recorder == null || !recorder.HasData) return;
        double domain = DomainMax(recorder);
        double span = xAxis.Span;
        double start = xAxis.Start - dx * span;
        start = span >= domain ? 0 : Math.Clamp(start, 0, domain - span);
        xAxis = new(start, span);
        autoFollow = false;
        var baseY = YAxisNow(recorder);
        manualY = new(baseY.Start + dy * baseY.Span, baseY.Span);
        cachedAutoY = null;
        InvalidateVisual();
    }

    protected override void OnMouseWheel(MouseWheelEventArgs e)
    {
        if (recorder == null || !recorder.HasData || area.Width <= 0 || area.Height <= 0) return;
        var p = e.GetPosition(this);
        if (!area.Contains(p)) return;
        Zoom((p.X - area.Left) / area.Width, (area.Bottom - p.Y) / area.Height, e.Delta,
            Keyboard.Modifiers.HasFlag(ModifierKeys.Control));
        e.Handled = true;
    }

    protected override void OnMouseLeftButtonDown(MouseButtonEventArgs e)
    {
        if (recorder == null || !recorder.HasData) return;
        var p = e.GetPosition(this);
        if (!area.Contains(p)) return;
        if (e.ClickCount == 2) ResetView();
        else if (CaptureMouse()) { drag = p; Cursor = Cursors.SizeAll; }
        e.Handled = true;
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        var p = e.GetPosition(this);
        hover = area.Contains(p) ? p : (Point?)null;
        if (drag is Point start && IsMouseCaptured && area.Width > 0 && area.Height > 0)
        {
            Pan((p.X - start.X) / area.Width, (p.Y - start.Y) / area.Height);
            drag = p;
        }
        InvalidateVisual();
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

    protected override void OnMouseLeave(MouseEventArgs e)
    {
        hover = null;
        InvalidateVisual();
        base.OnMouseLeave(e);
    }

    private static FormattedText MakeText(string text, double size, Brush brush, Typeface typeface, double dpi) =>
        new(text, CultureInfo.CurrentCulture, FlowDirection.LeftToRight, typeface, size, brush, dpi);

    protected override void OnRender(DrawingContext dc)
    {
        double w = ActualWidth, h = ActualHeight;
        if (w < 120 || h < 100) return;
        dc.DrawRectangle(Background, null, new Rect(0, 0, w, h));
        area = AreaRect();
        if (area.Width < 80 || area.Height < 60) return;
        double dpi = VisualTreeHelper.GetDpi(this).PixelsPerDip;

        void Text(string s, double x, double y, double size, Brush brush, double align = 0, bool numeric = false)
        {
            var ft = MakeText(s, size, brush, numeric ? Numbers : Regular, dpi);
            dc.DrawText(ft, new Point(x - ft.Width * align, y - ft.Height / 2));
        }

        dc.DrawRectangle(PlotBackground, null, area);
        dc.DrawRectangle(null, Major, area);
        Text("THD+N (" + Unit + ")", area.Left, 14, 12, Labels);
        Text("时间 (s)", area.Left + area.Width / 2, h - 11, 12, Labels, 0.5);

        if (recorder == null || recorder.Series.Count == 0 || !recorder.HasData)
        {
            Text(recorder?.IsRecording == true ? "正在录制，等待测量数据…" : "点击「开始录制」记录 THD+N 随时间的变化",
                area.Left + area.Width / 2, area.Top + area.Height / 2, 14, Labels, 0.5);
            return;
        }
        if (recorder.VisibleCount == 0)
        {
            Text("已隐藏全部通道，请在右侧勾选通道", area.Left + area.Width / 2, area.Top + area.Height / 2, 14, Labels, 0.5);
            return;
        }

        var yAxis = YAxisNow(recorder);
        double? lastLabelY = null;
        foreach (var tick in YTicks(yAxis, area.Height))
        {
            double y = area.Top + area.Height * (1 - yAxis.Fraction(tick.Value));
            dc.DrawLine(Grid, new Point(area.Left, y), new Point(area.Right, y));
            if (lastLabelY == null || Math.Abs(lastLabelY.Value - y) >= 22)
            {
                Text(tick.Label, area.Left - 8, y, 12, Labels, 1, true);
                lastLabelY = y;
            }
        }

        double xStep = Math.Max(0.05, TracePlot.Step(xAxis.Span, Math.Max(3, (int)(area.Width / 100))));
        double xv = Math.Ceiling(xAxis.Start / xStep) * xStep;
        for (int guard = 0; xv <= xAxis.End + 1e-9 && guard < 60; xv += xStep, guard++)
        {
            double x = area.Left + area.Width * xAxis.Fraction(xv);
            dc.DrawLine(Grid, new Point(x, area.Top), new Point(x, area.Bottom));
            Text(ThdFormat.Plain(xv) + " s", x, area.Bottom + 16, 12, Labels, 0.5, true);
        }

        dc.PushClip(new RectangleGeometry(area));
        foreach (var series in recorder.Series)
        {
            if (!recorder.IsVisible(series.Channel)) continue;
            var times = series.Times;
            var values = series.Values;
            if (times.Count == 0) continue;
            int startIdx = Math.Max(0, LowerBound(times, xAxis.Start) - 1);
            int endIdx = Math.Min(times.Count - 1, UpperBound(times, xAxis.End));
            if (startIdx > endIdx) continue;
            var brush = SeriesBrush(series.Row);
            var pen = new Pen(brush, 1.7) { LineJoin = PenLineJoin.Round };
            var geo = new StreamGeometry();
            var dots = new List<Point>();
            bool started = false, any = false;
            using (var g = geo.Open())
            {
                for (int i = startIdx; i <= endIdx; i++)
                {
                    double value = values[i];
                    if (!double.IsFinite(value))
                    {
                        started = false;
                        continue;
                    }
                    var pt = new Point(area.Left + area.Width * xAxis.Fraction(times[i]),
                        area.Top + area.Height * (1 - yAxis.Fraction(value)));
                    if (!started)
                    {
                        g.BeginFigure(pt, false, false);
                        started = true;
                        any = true;
                    }
                    else g.LineTo(pt, true, false);
                    if (endIdx - startIdx + 1 <= 300) dots.Add(pt);
                }
            }
            if (any)
            {
                geo.Freeze();
                dc.DrawGeometry(null, pen, geo);
            }
            foreach (var pt in dots) dc.DrawEllipse(brush, null, pt, 2.2, 2.2);
        }
        dc.Pop();

        DrawHover(dc, recorder, area, yAxis, dpi);

        dc.DrawRectangle(null, Major, area);
    }

    private void DrawHover(DrawingContext dc, ThdRecorder rec, Rect plot, ViewAxis yAxis, double dpi)
    {
        if (hover is not Point hp || !plot.Contains(hp)) return;
        var first = rec.Series[0];
        if (first.Times.Count == 0) return;
        double frac = Math.Clamp((hp.X - plot.Left) / plot.Width, 0, 1);
        double target = xAxis.At(frac);
        int idx = NearestIndex(first.Times, target);
        double time = first.Times[idx];
        if (time < xAxis.Start || time > xAxis.End) return;
        double px = plot.Left + plot.Width * xAxis.Fraction(time);
        var dashPen = new Pen(HoverLine, 1) { DashStyle = new DashStyle([4.0, 4.0], 0) };
        dc.DrawLine(dashPen, new Point(px, plot.Top), new Point(px, plot.Bottom));

        var rows = new List<(Brush Color, string Text)>();
        foreach (var series in rec.Series)
        {
            if (!rec.IsVisible(series.Channel) || series.Values.Count == 0) continue;
            int i = Math.Min(idx, series.Values.Count - 1);
            double value = series.Values[i];
            var color = SeriesBrush(series.Row);
            if (double.IsFinite(value))
            {
                double py = plot.Top + plot.Height * (1 - yAxis.Fraction(value));
                if (py >= plot.Top && py <= plot.Bottom)
                {
                    var markPen = new Pen(color, 1.6);
                    dc.DrawEllipse(PlotBackground, markPen, new Point(px, py), 3.5, 3.5);
                }
            }
            rows.Add((color, $"CH{series.Channel + 1}  {ThdFormat.ValueText(value, Unit)}"));
        }
        int shown = Math.Min(rows.Count, 8);
        const double lineH = 16;
        string title = $"t = {time.ToString("F2", CultureInfo.InvariantCulture)} s";
        var titleFt = MakeText(title, 11, Labels, Numbers, dpi);
        double maxWidth = titleFt.Width;
        var rowTexts = new List<FormattedText>();
        for (int i = 0; i < shown; i++)
        {
            var ft = MakeText(rows[i].Text, 11, HoverValue, Numbers, dpi);
            rowTexts.Add(ft);
            if (ft.Width > maxWidth) maxWidth = ft.Width;
        }
        bool extra = rows.Count > shown;
        double boxW = Math.Max(170, maxWidth + 46);
        double boxH = lineH * (shown + 1) + 12 + (extra ? lineH : 0);
        double boxX = hp.X > plot.Left + plot.Width / 2 ? plot.Left + 10 : plot.Right - boxW - 10;
        double boxY = plot.Top + 10;
        var box = new Rect(boxX, boxY, boxW, boxH);
        dc.DrawRoundedRectangle(BoxFill, BoxBorder, box, 5, 5);
        dc.DrawText(titleFt, new Point(boxX + 10, boxY + 13 - titleFt.Height / 2));
        double lineY = boxY + 13 + lineH;
        for (int i = 0; i < shown; i++)
        {
            dc.DrawRectangle(rows[i].Color, null, new Rect(boxX + 10, lineY - 4, 7, 7));
            dc.DrawText(rowTexts[i], new Point(boxX + 22, lineY - rowTexts[i].Height / 2));
            lineY += lineH;
        }
        if (extra)
        {
            var ft = MakeText($"… 其余 {rows.Count - shown} 路", 11, Labels, Numbers, dpi);
            dc.DrawText(ft, new Point(boxX + 10, lineY - ft.Height / 2));
        }
    }
}
