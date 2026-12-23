using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Media;

namespace APTool;

public sealed class ChannelPicker : Button
{
    public const int Limit = 16;
    public int[] Selected { get; private set; } = [];
    public event EventHandler? Changed;
    private string[] names = [];
    private readonly Popup popup;
    private readonly StackPanel choices = new();
    private readonly TextBlock count = new() { VerticalAlignment = VerticalAlignment.Center };
    private readonly TextBlock label = new() { TextTrimming = TextTrimming.CharacterEllipsis };

    public ChannelPicker()
    {
        Padding = new Thickness(0);
        var display = new DockPanel { Margin = new Thickness(10,0,10,0) };
        var arrow = new TextBlock { Text = "⌄", Margin = new Thickness(6,-3,0,0), Foreground = Brushes.LightSteelBlue };
        DockPanel.SetDock(arrow, Dock.Right);
        display.Children.Add(arrow);
        display.Children.Add(label);
        Content = display;
        SizeChanged += (_,_) => display.Width = Math.Max(0,ActualWidth-20);
        var panel = new DockPanel();
        var head = new DockPanel { Margin = new Thickness(5,2,5,9) };
        void Shortcut(string text, Func<int[]> range)
        {
            var button = new Button { Content = text, FontSize = 13, Padding = new Thickness(9,5,9,5), Margin = new Thickness(4,0,0,0) };
            button.Click += (_,_) => Select(range());
            DockPanel.SetDock(button,Dock.Right);
            head.Children.Add(button);
        }
        Shortcut("清空", () => []);
        Shortcut("选前 16 路", () => Enumerable.Range(0, Math.Min(names.Length,Limit)).ToArray());
        head.Children.Add(count);
        DockPanel.SetDock(head,Dock.Top);
        panel.Children.Add(head);
        panel.Children.Add(new ScrollViewer { Content = choices, MaxHeight = 320, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
        popup = new Popup
        {
            PlacementTarget = this, Placement = PlacementMode.Bottom, StaysOpen = false, AllowsTransparency = true,
            Child = new Border { Background = new SolidColorBrush(Color.FromRgb(31,42,57)),
                BorderThickness = new Thickness(1), BorderBrush = Brushes.SlateGray,
                CornerRadius = new CornerRadius(6), Padding = new Thickness(9), Child = panel }
        };
        System.Windows.Documents.TextElement.SetForeground(panel, Brushes.WhiteSmoke);
        Click += (_,_) =>
        {
            popup.Child.SetValue(WidthProperty,Math.Max(305, ActualWidth));
            popup.IsOpen = true;
        };
        panel.PreviewKeyDown += (_,e) => { if (e.Key == System.Windows.Input.Key.Escape) popup.IsOpen = false; };
        Unloaded += (_,_) => popup.IsOpen = false;
    }

    public void Configure(string[]? items, int[]? restore = null)
    {
        if (names == items && restore == null) return;
        popup.IsOpen = false;
        names = items ?? [];
        IsEnabled = names.Length > 0;
        choices.Children.Clear();
        for (int i = 0; i < names.Length; i++)
        {
            var check = new CheckBox { Content = names[i], Foreground = Brushes.WhiteSmoke,
                Padding = new Thickness(8,0,0,0), Margin = new Thickness(6,5,0,5), VerticalContentAlignment = VerticalAlignment.Center };
            check.Click += (_,_) => Select(choices.Children.Cast<CheckBox>().Select((c,j) => c.IsChecked == true ? j : -1));
            choices.Children.Add(check);
        }
        Select(restore ?? [0],false);
    }

    public void Select(IEnumerable<int> channels, bool notify = true)
    {
        Selected = channels.Where(i => i >= 0 && i < names.Length).Distinct().Order().Take(Limit).ToArray();
        count.Text = $"已选 {Selected.Length} / {Limit}";
        for (int i = 0; i < names.Length; i++)
        {
            var check = (CheckBox)choices.Children[i];
            check.IsChecked = Selected.Contains(i);
            check.IsEnabled = check.IsChecked == true || Selected.Length < Limit;
        }
        var ranges = new List<string>();
        for (int i = 0; i < Selected.Length; i++)
        {
            int start = Selected[i]+1;
            while (i+1 < Selected.Length && Selected[i+1] == Selected[i]+1) i++;
            ranges.Add(start == Selected[i]+1 ? $"{start}" : $"{start}–{Selected[i]+1}");
        }
        label.Text = Selected.Length switch {
            0 => IsEnabled ? "请选择通道" : "未连接",
            1 => names[Selected[0]],
            _ => $"{Selected.Length} 路    CH {string.Join(", ",ranges)}"
        };
        ToolTip = Selected.Length == 0 ? "最多选择 16 路" : string.Join("\n",Selected.Select(i=>names[i]));
        if (notify) Changed?.Invoke(this,EventArgs.Empty);
    }
}
