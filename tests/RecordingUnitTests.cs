using System.Windows.Controls;
using APTool;

partial class Verify
{
    static void VerifyRecordingUnits(RecordingWindow view,RecordingPlot plot,Action<string,int,int> render)
    {
        var x=(ComboBox)view.FindName("TimeUnit");
        var y=(ComboBox)view.FindName("AmplitudeUnit");
        var range=(TextBlock)view.FindName("RangeLabel");
        Check(x.Items.Cast<string>().SequenceEqual(MonitorData.Times.Prepend(RecordingPlot.AutoTime)) &&
            y.Items.Cast<string>().SequenceEqual(MonitorData.Units),"recording and scope choices");
        Check(plot.TimeUnit=="ms" && plot.AmplitudeUnit=="FS","auto units for periodic fit");
        var time=plot.TimeAxis;
        var amplitude=plot.AmplitudeAxis;
        x.SelectedItem="采样点";
        y.SelectedItem="Hex";
        Check(range.Text.Contains("采样点") && plot.AmplitudeUnit=="Hex","sample and hex units");
        render("tests/record-units.png",1054,601);
        y.SelectedItem="Int32";
        x.SelectedItem="s";
        render("tests/record-int32.png",814,408);
        Check(plot.TimeUnit=="s" && range.Text.Contains(" s ") && plot.AmplitudeUnit=="Int32","forced seconds");
        plot.SetVisible([false,true]);
        foreach (string timeUnit in MonitorData.Times)
        foreach (string amplitudeUnit in MonitorData.Units)
        {
            x.SelectedItem=timeUnit;
            y.SelectedItem=amplitudeUnit;
            Check(plot.TimeUnit==timeUnit && plot.AmplitudeUnit==amplitudeUnit &&
                plot.TimeAxis==time && plot.AmplitudeAxis==amplitude && plot.VisibleCount==1,"unit switch keeps view");
        }
        plot.SetVisible([true,true]);
        plot.Reset();
        Check(plot.TimeRange=="0 – 112799 采样点","zero-based sample range");
        x.SelectedItem="ms";
        y.SelectedItem="%FS";
        Check(plot.TimeRange=="0 – 2350 ms" && TracePlot.Amplitude(-.5,plot.AmplitudeUnit)=="-50","percent and ms");
        render("tests/record-percent.png",1054,601);
        x.SelectedItem=RecordingPlot.AutoTime;
        y.SelectedItem="FS";
        Check(plot.TimeUnit=="s" && plot.TimeRange.Contains(" s"),"auto seconds for whole take");
        Console.WriteLine("Recording X/Y units, sample range and retained viewport PASS");
    }
}
