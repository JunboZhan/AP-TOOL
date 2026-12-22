using APTool;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;

partial class Verify
{
    static void EditOutputs(MainWindow window,Action<string,int,int> render)
    {
        double[] points = [20,25,31.5,40,50,63,80,100,125,160,200,250,315,400,500,630,800,1000,
            1250,1600,2000,2500,3150,4000,5000,6300,8000,10000,12500,16000,20000];
        for (int i=1;i<points.Length;i++)
        {
            var low = points[i-1];
            var high = points[i];
            double between = low + .2*(high-low);
            Check(MainWindow.ScrollFrequency(low,1,20000)==high && MainWindow.ScrollFrequency(high,-1,20000)==low,"frequency grid");
            Check(MainWindow.ScrollFrequency(between,1,20000)==high && MainWindow.ScrollFrequency(between,-1,20000)==low,"between points");
        }
        Check(MainWindow.ScrollFrequency(20000,1,20000)==20000 && MainWindow.ScrollFrequency(20,-3,20000)==20,"ends");
        Check(MainWindow.ScrollFrequency(22,2,20000)==31.5 && MainWindow.ScrollFrequency(32,-2,20000)==25,"multi-step");
        Check(MainWindow.ScrollFrequency(3150,1,3980)==3150 && MainWindow.ScrollFrequency(3700,-1,3980)==3150,"rate limit");
        var channels = (ChannelPicker)window.FindName("OutChannel");
        channels.Configure(Enumerable.Range(1,16).Select(c=>$"{c}  Output").ToArray());
        var rows = (StackPanel)window.FindName("OutputRows");
        var scroll = (ScrollViewer)window.FindName("OutputScroll");
        var mode = (ComboBox)window.FindName("Mode");
        var link = (ToggleButton)window.FindName("Sync");
        TextBox Field(int row, int column)
        {
            var grid = (Grid)rows.Children[row];
            var border = (Border)grid.Children[column];
            return (TextBox)((DockPanel)border.Child).Children[2];
        }
        void Wheel(UIElement element, int delta)
        {
            var e = new MouseWheelEventArgs(Mouse.PrimaryDevice,0,delta){ RoutedEvent = Mouse.PreviewMouseWheelEvent };
            element.RaiseEvent(e);
            Check(e.Handled,"wheel handled");
        }
        void Link(bool toggle)
        {
            link.IsChecked = toggle;
            link.RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent));
        }
        channels.Select([0,2,7]);
        Check(rows.Children.Count==3,"three independent rows");
        Check(((TextBlock)((Grid)rows.Children[1]).Children[0]).Text=="CH 3","physical number");
        var freq = Field(1,2);
        freq.Text = "22";
        Wheel(freq,120);
        Check(freq.Text=="25","22 up");
        freq.Text = "22";
        Wheel(freq,-120);
        Check(freq.Text=="20","22 down");
        Wheel(freq,240);
        Check(freq.Text=="31.5","fractional point");
        freq.Text = "1000";
        Wheel(freq,60);
        Check(freq.Text=="1000","partial step");
        Wheel(freq,60);
        Wheel(Field(1,1),-240);
        var tone = window.CreateTone(true);
        Check(tone.At(0)==new ChannelTone(1000,-20) && tone.At(1)==new ChannelTone(1250,-22)
            && tone.At(2)==tone.At(0),"independent wheel");
        mode.SelectedIndex = 4;
        Wheel(Field(1,1),360);
        Check(window.CreateTone(true).At(1).Db == -17 && window.CreateTone(true).At(0).Db == -20,"file gain");
        mode.SelectedIndex = 0;
        Check(window.CreateTone(true).At(1).Db == -22,"tone level retained");
        render("tests/edit.png",944,626);
        Link(true);
        Check(rows.Children.Count==1 && window.CreateTone(true).At(1).Db==-20,"sync");
        Wheel(Field(0,2),240);
        Wheel(Field(0,1),-120);
        mode.SelectedIndex = 4;
        Check(window.CreateTone(true).At(1).Db == -20,"gain copied");
        Wheel(Field(0,1),120);
        Link(false);
        Check(window.CreateTone(true).At(2).Db == -19 && rows.Children.Count==3,"sync gain retained");
        mode.SelectedIndex = 0;
        Check(window.CreateTone(true).At(2) == new ChannelTone(1600,-21),"sync retained");
        channels.Select([2,7]);
        Link(true);
        Check((string)link.Content=="同步 CH3","non-contiguous source");
        Link(false);
        channels.Select(Enumerable.Range(0,16));
        render("tests/channels.png",1154,766);
        var setup = (Grid)window.FindName("Setup");
        double[] Layout() => setup.RowDefinitions.Select(r=>r.ActualHeight)
            .Append(Field(0,1).ActualWidth).Append(Field(0,2).ActualWidth).ToArray();
        var compact = Layout();
        Check(rows.Children.Count==16 && scroll.ScrollableHeight>0,"scrollable rows");
        Wheel(((Grid)rows.Children[0]).Children[0],-120);
        scroll.UpdateLayout();
        Check(scroll.VerticalOffset>0,"wheel scroll");
        var bar = (ScrollBar)scroll.Template.FindName("PART_VerticalScrollBar",scroll);
        var track = (Track)bar.Template.FindName("PART_Track",bar);
        double beforeDrag = scroll.VerticalOffset;
        track.Thumb.RaiseEvent(new DragStartedEventArgs(0,0){RoutedEvent=Thumb.DragStartedEvent});
        track.Thumb.RaiseEvent(new DragDeltaEventArgs(0,32){RoutedEvent=Thumb.DragDeltaEvent});
        track.Thumb.RaiseEvent(new DragCompletedEventArgs(0,32,false){RoutedEvent=Thumb.DragCompletedEvent});
        scroll.UpdateLayout();
        Check(scroll.VerticalOffset>beforeDrag,"scrollbar drag");
        scroll.ScrollToBottom();
        scroll.UpdateLayout();
        Check(scroll.VerticalOffset==scroll.ScrollableHeight,"bottom");
        Wheel(Field(15,2),-120);
        Check(window.CreateTone(true).At(15).Hertz==1250,"last channel");
        render("tests/bottom.png",1154,766);
        Link(true);
        render("tests/synced.png",1154,766);
        Check(compact.SequenceEqual(Layout()),"linked layout must stay compact");
        Check(rows.Children.Count==1 && scroll.VerticalOffset==0,"single linked row");
        Link(false);
        setup.UpdateLayout();
        Check(compact.SequenceEqual(Layout()),"unlink layout must stay compact");
        channels.Select([0]);
        render("tests/single.png",1154,766);
        Check(compact.SequenceEqual(Layout()),"single layout must stay compact");
        channels.Select([]);
        setup.UpdateLayout();
        Check(compact.SequenceEqual(Layout()),"empty layout must stay compact");
        mode.SelectedIndex=3;
        setup.UpdateLayout();
        Check(compact.Take(14).SequenceEqual(setup.RowDefinitions.Select(r=>r.ActualHeight)),"constant compact");
        mode.SelectedIndex=0;
        channels.Configure(null);
        Console.WriteLine("31 frequency points, channel list, scroll, independent and linked outputs PASS");
    }

    static void ViewControls(TracePlot plot, APTool.Frame frame)
    {
        double x = .4,y = .7;
        var beforeX = plot.X;
        var beforeY = plot.Y;
        plot.Zoom(x,y,120,false);
        var zoom = plot.X;
        Check(Math.Abs(zoom.At(x)-beforeX.At(x)) < 1e-9 &&
              Math.Abs(plot.Y.At(y)-beforeY.At(y)) < 1e-9 &&
              zoom.Span < beforeX.Span && plot.Y.Span < beforeY.Span,"anchored zoom");
        var partial = plot.Y;
        plot.Zoom(x,y,120,true);
        Check(plot.X==zoom && plot.Y.Span<partial.Span,"Y only");
        var old = plot.Y;
        plot.Pan(.1,.1);
        Check(plot.X.Start < zoom.Start && plot.Y.Start > old.Start,"pan");
        var panned = plot.X;
        plot.Update(frame);
        Check(plot.X==panned,"view retained");
        plot.ResetView();
        Check(plot.X==beforeX && plot.Y==beforeY,"reset view");
        var data = new Capture(0,44100);
        data.Push(new double[30000],0);
        var scope = new MonitorData(false,44100,0,0,Array.IndexOf(MonitorData.Durations,10.0));
        Check(scope.Read([(data,0)]).Lines[0].Samples.Length == 883+2*ScopeInterpolation.Padding,"odd-length scope frame");
    }
}
