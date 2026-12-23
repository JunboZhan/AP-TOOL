using System.Globalization;
using System.Windows;
using System.Windows.Media;

namespace APTool;

public sealed class Meter : FrameworkElement
{
    private static Brush ColorBrush(string hex) => new SolidColorBrush((Color)ColorConverter.ConvertFromString(hex));
    internal static readonly Brush[] Palette = new[] {
        "#52DCC0", "#74B7FF", "#FFB964", "#BC9BFF", "#F4869A", "#7CD8FF", "#B4D978", "#EF8CCA",
        "#55BDA8", "#83A2F9", "#F39563", "#9582E1", "#FF8F87", "#5AC4D3", "#9FCEAF", "#DD7BE9"
    }.Select(ColorBrush).ToArray();
    private static readonly Brush Dim = ColorBrush("#A2B1C6"), Plot = ColorBrush("#131C28");
    private static readonly Pen Grid = new(ColorBrush("#304054"),1);
    private static readonly Brush Warning=ColorBrush("#FFCA80"), OverRange=ColorBrush("#222E40");
    private static readonly Pen Reference=new(ColorBrush("#B8C9DE"),1);
    private static readonly Typeface Regular = new("Segoe UI, Microsoft YaHei UI");
    private static readonly Typeface Numbers = new("Consolas");
    private int[] channels = [];
    private Reading?[] data = [];
    private string unit = "dBFS";
    private bool floating;

    public void Configure(int[] selection,bool floatInput=false)
    {
        floating=floatInput;
        channels = selection;
        data = new Reading?[channels.Length];
        InvalidateVisual();
    }

    public void Set(Reading?[] values)
    {
        if (values.Length != channels.Length) return;
        for (int i = 0; i < values.Length; i++)
            if (values[i] != null) data[i] = values[i];
        InvalidateVisual();
    }

    public void Display(string selectedUnit)
    {
        unit = selectedUnit;
        InvalidateVisual();
    }

    internal static double Value(Reading r, string unit) => unit switch
    {
        "dBFS" => r.Level,
        "Hz" => r.Frequency,
        "%" => r.Ratio * 100,
        "ppm" => r.Ratio * 1e6,
        _ => 20 * Math.Log10(r.Ratio)
    };

    internal static string Format(double value,string unit)
    {
        if (double.IsNegativeInfinity(value)) return "−∞";
        if (!double.IsFinite(value)) return "—";
        int digits = unit switch { "%" => 5, "dBFS" => 3, _ => 2 };
        // Remove the sign only when the displayed value rounds to zero.
        double rounded = Math.Round(value,digits);
        return (unit=="dBFS" && rounded>0 ? "+" : "")+
            (rounded == 0 ? 0 : rounded).ToString($"F{digits}",CultureInfo.InvariantCulture);
    }

    internal double LevelUpper
    {
        get
        {
            double max=floating ? 20 : 0;
            foreach(var r in data)
                if (r is Reading row && double.IsFinite(row.Level) && row.Level>=.0005)
                    max=Math.Max(max,20*Math.Ceiling(row.Level/20));
            return max;
        }
    }

    protected override void OnRender(DrawingContext dc)
    {
        double w = ActualWidth, h = ActualHeight;
        if (w < 260 || h < 100) return;
        double dpi = VisualTreeHelper.GetDpi(this).PixelsPerDip;
        void Text(string s, double x, double y, double size, Brush color, double align = 0, bool numeric = false)
        {
            FormattedText ft = new(s,CultureInfo.CurrentCulture,FlowDirection.LeftToRight,
                numeric ? Numbers : Regular,size,color,dpi);
            dc.DrawText(ft,new Point(x - ft.Width*align,y - ft.Height/2));
        }

        bool freq = unit == "Hz", level = unit == "dBFS";
        int n = channels.Length;
        double height = h - 35, left = 65;
        double font = Math.Min(n <= 4 ? 24 : 19, Math.Min(w/33, height/Math.Max(1,n)*.66));
        double width = w - left - Math.Max(level && w>=340 ? 172 : 0,font*6.4+54);
        double upper = freq ? 20000 : level ? LevelUpper : 0;
        if (freq)
            foreach (var r in data)
                if (r.HasValue && double.IsFinite(r.Value.Frequency))
                    upper = Math.Max(upper,Math.Ceiling(r.Value.Frequency/10000)*10000);
        double lower = freq ? 0 : -120;
        int divisions = freq ? 4 : 6;
        if (width < 300 && !freq) divisions = 3;
        dc.DrawRectangle(Plot,null,new Rect(left,0,width,height));
        bool extended=level && upper>0;
        double zero=left+width*(-lower)/(upper-lower);
        if (extended) dc.DrawRectangle(OverRange,null,new Rect(zero,0,left+width-zero,height));
        int positive=extended ? Math.Max(1,Math.Min(4,(int)(upper/20))) : 0;
        if (extended && upper>60) divisions=width<400 ? 1 : 3;
        for (int i = 0; i <= divisions+positive; i++)
        {
            double tick = extended ? (i<=divisions ? lower-lower*i/divisions : upper*(i-divisions)/positive)
                : lower + (upper-lower)*i/divisions;
            double x=left+width*(tick-lower)/(upper-lower);
            if (extended && i!=divisions && Math.Abs(x-zero)<23) continue;
            dc.DrawLine(Grid,new Point(x,0),new Point(x,height));
            string label = unit switch {
                "%" => Math.Pow(10,2+tick/20).ToString("0.####",CultureInfo.InvariantCulture),
                "ppm" => Math.Pow(10,6+tick/20).ToString("0",CultureInfo.InvariantCulture),
                "Hz" when tick > 0 => $"{tick/1000:0.#}k",
                "dBFS" when tick>0 => $"+{tick:0}",
                _ => $"{tick:0}"
            };
            Text(label,x,height+16,12,Dim,.5);
        }
        if (n == 0)
        {
            dc.DrawRoundedRectangle(Plot,null,new Rect(left+width/2-93,height/2-20,186,40),6,6);
            Text("请选择输入驱动和通道",left+width/2,height/2,15,Dim,.5);
            return;
        }
        double pitch = height/n;
        for (int i = 0; i < n; i++)
        {
            var color = Palette[i % Palette.Length];
            double y = (i+.5)*pitch;
            dc.DrawLine(Grid,new Point(left,i*pitch),new Point(left+width,i*pitch));
            dc.DrawRoundedRectangle(color,null,new Rect(0,y-5,5,10),2,2);
            Text($"CH {channels[i]+1}",13,y,14,Brushes.WhiteSmoke);
            var r = data[i];
            double value = r.HasValue ? Value(r.Value,unit) : double.NaN;
            double scale = r.HasValue && !freq && !level ? Value(r.Value,"dB") : value;
            double bar=0;
            if (double.IsFinite(scale))
            {
                bar = width*Math.Clamp((scale-lower)/(upper-lower),0,1);
                double bh = Math.Min(38,pitch*.56);
                if (bar > 0) dc.DrawRoundedRectangle(color,null,new Rect(left,y-bh/2,bar,bh),2,2);
            }
            string detail="";
            bool clipped=level && r is {Clipped:true};
            if (level && r is Reading reading)
            {
                if (reading.Clipped)
                {
                    detail=reading.SineEstimate is double estimate
                        ? $"正弦估算 {Format(estimate,unit)} dBFS" : "满幅平台 · 无法估算";
                }
                else if (reading.Peak>1)
                    detail=$"采样峰值 {reading.Peak:G6} FS";
            }
            bool twoLines=detail.Length>0 && w>=340 && pitch>=25;
            if (clipped)
            {
                string warning=!twoLines && r?.SineEstimate is double db && bar>150
                    ? $"削波 · 正弦估算 {Format(db,unit)} dBFS" : "疑似削波";
                if (bar>70) Text(warning,left+7,y,pitch<27 ? 11 : 12,Plot);
                else if (width>=80) Text("满幅平台",left+width-6,y,11,Warning,1);
            }
            else if (!twoLines && detail.Length>0 && bar>150) Text(detail,left+7,y,11,Plot);
            double mainY=twoLines ? y-8 : y;
            double mainFont=twoLines ? Math.Min(font,pitch-15) : font;
            Text(Format(value,unit),w-46,mainY,mainFont,Brushes.White,1,true);
            Text(unit,w-38,mainY+1,13,Dim);
            if (twoLines) Text(detail,w-5,y+mainFont*.5+2,12,clipped ? Warning : Dim,1);
        }
        if (extended) dc.DrawLine(Reference,new Point(zero,0),new Point(zero,height));
        dc.DrawLine(Grid,new Point(left,height),new Point(left+width,height));
    }
}
