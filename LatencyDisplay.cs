using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Shapes;

namespace APTool;

public partial class LatencyWindow
{
    private LatencyResult? displayed;
    private double[] preview=[];
    private void Present()
    {
        Tabs.Children.Clear();
        Tabs.Visibility=log.Count>1 ? Visibility.Visible : Visibility.Collapsed;
        for(int i=0;i<log.Count && log.Count>1;i++)
        {
            int n=i;
            var c=log.Choices[n];
            var value=results.TryGetValue(n+1,out var list) ? LatencyResult.Median(list).Row : null;
            string link=c.OutIndex<0 || c.InIndex<0 || c.Output=="" || c.Input=="" ? "待选" : $"{c.OutIndex+1}→{c.InIndex+1}";
            var button=new Button { Content=$"{n+1}组   {link}\n"+(value==null ? "—" : value.Samples==null ? "无结果" : value.Result+" ms"),
                Padding=new Thickness(1,4,1,4),FontSize=12,Margin=new Thickness(2,0,2,0),
                ToolTip=value?.Detail ?? $"{c.Output}  {c.OutLabel} → {c.Input}  {c.InLabel}" };
            if (n==index) { button.Background=new SolidColorBrush(Color.FromRgb(25,73,69)); button.Foreground=(Brush)FindResource("Aqua"); }
            button.Click+=(_,_)=>SelectGroup(n);
            Tabs.Children.Add(button);
        }
        LatencyRoute[] routes=[];
        try
        {
            routes=Routes();
            var plan=LatencyRoute.Plan(routes,true);
            Sweep.ToolTip="每档测一次，结束时恢复设备设置\n"+string.Join(" → ",plan.Select(s=>s[0].In.Device.Rate/1000.0))+" kHz";
        }
        catch(Exception ex) { Sweep.ToolTip=ex.Message; }

        var values=results.GetValueOrDefault(index+1) ?? [];
        var valid=values.Where(v=>v.Row.Samples.HasValue).Select(v=>v.Row.Ms!.Value).ToArray();
        displayed=values.Count>0 ? LatencyResult.Median(values) : null;
        var r=displayed?.Row;
        preview=[];
        GraphTitle.Text="互相关   /   ms";
        LatencyRow? reports=r;
        if (r==null && routes.Length>index)
        {
            var route=routes[index];
            int level=(int)Level.SelectedItem;
            int rate=route.Out.Device.Rate;
            preview=LatencyRound.Probe(routes,route,rate,level).Take((int)Math.Round(.008*rate)).ToArray();
            GraphTitle.Text="发送预览   /   ms";
            reports=LatencyRow.From(route,Guid.Empty,0,false,level,null) with
                { OutReport=route.Out.Device.OutputReport,InReport=route.In.Device.InputReport };
        }
        Heading.Text=$"第 {index+1} 组   ·   "+(r?.Mode ?? "往返延迟")+
            (valid.Length>1 ? (valid.Length%2==0 ? "   ·   上中位数" : "   ·   中位数") : "");
        Valid.Text=values.Count==0 ? "等待测量" : (valid.Length>1 ? $"极差 {valid.Max()-valid.Min():F3} ms    " : "")+$"有效 {valid.Length} / {values.Count}";
        TimeValue.Text=r?.Result ?? "—";
        Points.Text=r?.Samples is int sample ? $"{sample} 采样点" : "";
        PathLabel.Text=reports==null ? "选择驱动和通道后开始测试" : $"{reports.Rate} kHz   ·   {reports.Buffer} 帧   ·   {reports.Level} dBFS   ·   {reports.Pair}";
        PathLabel.ToolTip=reports?.Pair;
        Peak.Text="峰值   "+(r?.Peak is double p ? $"{p:F1} dBFS" : "—");
        Noise.Text="底噪   "+(r?.Noise is double v ? $"{v:F1} dBFS" : "—");
        Quality.Text="相关系数   "+LatencyRow.Value(r?.Quality);
        string Report(string label,double? ms,int? samples) => label+"\n"+(ms.HasValue ? $"{LatencyRow.Value(ms)} ms / {samples} 点" : "—");
        Sent.Text=Report("输出报告",reports?.OutMs,reports?.OutReport);
        Received.Text=Report("输入报告",reports?.InMs,reports?.InReport);
        Total.Text=Report("报告合计",reports?.Total,reports?.Report);
        Delta.Text=Report("实测 − 报告",r?.Difference,r?.Delta);
        Note.Text=r==null ? "同一驱动按采样点实测，跨驱动按系统时钟估算。" :
            r.Note.Length>0 ? r.Note : r.Cross ? "跨驱动结果受时钟漂移和回调调度影响。" : "已匹配回传信号";
        Note.ToolTip=Note.Text;
        Draw();
    }

    private void ResizeGraph(object sender,SizeChangedEventArgs e) => Draw();
    private void Draw()
    {
        Graph.Children.Clear();
        double w=Graph.ActualWidth-46,h=Graph.ActualHeight-32;
        if (w<60 || h<12) return;
        var grid=new SolidColorBrush(Color.FromRgb(48,64,83));
        void Line(double x,double y,double x2,double y2,Brush color) =>
            Graph.Children.Add(new Line {X1=x,Y1=y,X2=x2,Y2=y2,Stroke=color});
        void Label(string text,double x,double y)
        {
            var label=new TextBlock {Text=text,Foreground=(Brush)FindResource("Dim"),FontSize=12};
            label.Measure(new Size(double.PositiveInfinity,22));
            Canvas.SetLeft(label,x-label.DesiredSize.Width/2);
            Canvas.SetTop(label,y);
            Graph.Children.Add(label);
        }
        var a=displayed?.Match;
        for(int i=0;i<=4;i++)
        {
            double x=23+i*w/4,y=10+i*h/4;
            Line(x,10,x,10+h,grid);
            Line(23,y,23+w,y,grid);
            Label(((a?.SpanMs ?? (preview.Length>0 ? 8 : 1000))*i/4).ToString("0.##"),x,h+12);
        }
        var trace=new Polyline {Stroke=(Brush)FindResource("Aqua"),StrokeThickness=1.5,StrokeLineJoin=PenLineJoin.Round};
        if (preview.Length>0)
        {
            double peak=preview.Max(x=>Math.Abs(x));
            for(int k=0;k<preview.Length;k++)
                trace.Points.Add(new Point(23+w*k/(preview.Length-1),10+h*(.5-.45*preview[k]/peak)));
            Graph.Children.Add(trace);
            return;
        }
        if (a==null || a.Curve.Length<2)
        {
            Label(displayed==null ? "等待回环信号" : "无回传曲线",23+w/2,h/2);
            return;
        }
        for(int k=0;k<a.Curve.Length;k++) trace.Points.Add(new Point(23+w*k/(a.Curve.Length-1),10+h*(1-a.Curve[k])));
        if (displayed?.Row.Ms is double ms)
        {
            double x=23+w*ms/a.SpanMs;
            Line(x,6,x,10+h,Brushes.SteelBlue);
        }
        Graph.Children.Add(trace);
    }
}
