using System.Globalization;

namespace APTool;

internal sealed class ThdSeries
{
    public required int Channel { get; init; }
    public required int Row { get; init; }
    public required string Name { get; init; }
    public List<double> Times { get; } = [];
    public List<double> Values { get; } = [];
}

/// Records THD+N over time for each selected input channel.
internal sealed class ThdRecorder
{
    public event Action? StateChanged;

    public bool IsRecording { get; private set; }
    public List<ThdSeries> Series { get; } = [];
    public HashSet<int> Hidden { get; } = [];
    public double Elapsed { get; private set; }
    public string StopReason { get; private set; } = "";
    public int Revision { get; private set; }
    public int SessionId { get; private set; }
    public DateTime StartedAt { get; private set; }

    public int[] ChannelIDs => Series.Select(s => s.Channel).ToArray();
    public int SampleCount => Series.Count == 0 ? 0 : Series[0].Times.Count;
    public bool HasData => SampleCount > 0;
    public int VisibleCount => Series.Count(s => !Hidden.Contains(s.Channel));

    public void Start((int Channel, int Row, string Name)[] channels)
    {
        Series.Clear();
        foreach (var (channel, row, name) in channels)
            Series.Add(new ThdSeries { Channel = channel, Row = row, Name = name });
        Hidden.RemoveWhere(id => channels.All(c => c.Channel != id));
        Elapsed = 0;
        StopReason = "";
        StartedAt = DateTime.UtcNow;
        IsRecording = true;
        SessionId++;
        Revision++;
        StateChanged?.Invoke();
    }

    public void Append(double time, double[] values)
    {
        if (!IsRecording || values.Length != Series.Count || Series.Count == 0) return;
        double t = Math.Max(0, time);
        for (int i = 0; i < Series.Count; i++)
        {
            Series[i].Times.Add(t);
            Series[i].Values.Add(values[i]);
        }
        Elapsed = Math.Max(Elapsed, t);
        Revision++;
    }

    public void Stop(string reason = "")
    {
        if (!IsRecording) return;
        IsRecording = false;
        StopReason = reason;
        Elapsed = Math.Max(Elapsed, (DateTime.UtcNow - StartedAt).TotalSeconds);
        Revision++;
        StateChanged?.Invoke();
    }

    public void Clear()
    {
        if (IsRecording) return;
        Series.Clear();
        Elapsed = 0;
        StopReason = "";
        SessionId++;
        Revision++;
        StateChanged?.Invoke();
    }

    public bool IsVisible(int channel) => !Hidden.Contains(channel);

    public void ToggleVisible(int channel)
    {
        if (!Hidden.Remove(channel)) Hidden.Add(channel);
        Revision++;
    }

    public void ShowAll()
    {
        Hidden.Clear();
        Revision++;
    }

    public void HideAll()
    {
        Hidden.Clear();
        foreach (var s in Series) Hidden.Add(s.Channel);
        Revision++;
    }

    public double Latest(int index) =>
        index >= 0 && index < Series.Count && Series[index].Values.Count > 0
            ? Series[index].Values[^1]
            : double.NaN;
}

/// Formatters shared by the THD+N trend recorder, window and plot.
internal static class ThdFormat
{
    public static double Db(Reading? reading)
    {
        if (reading is not Reading value || !double.IsFinite(value.Ratio)) return double.NaN;
        if (value.Ratio <= 0) return double.NegativeInfinity;
        return 20 * Math.Log10(value.Ratio);
    }

    public static double UnitValue(double db, string unit) => unit switch
    {
        "%" => Math.Pow(10, 2 + db / 20),
        "ppm" => Math.Pow(10, 6 + db / 20),
        _ => db
    };

    public static string ValueText(double db, string unit)
    {
        if (double.IsNaN(db)) return "—";
        if (double.IsNegativeInfinity(db)) return unit switch
        {
            "%" => "0.00000 %",
            "ppm" => "0.00 ppm",
            _ => "−∞ dB"
        };
        if (!double.IsFinite(db)) return "—";
        return unit switch
        {
            "%" => FormatValue(UnitValue(db, "%"), "%") + " %",
            "ppm" => FormatValue(UnitValue(db, "ppm"), "ppm") + " ppm",
            _ => (db > 0.004 ? "+" : "") + db.ToString("F2", CultureInfo.InvariantCulture) + " dB"
        };
    }

    private static string FormatValue(double value, string unit)
    {
        int digits = unit == "%" ? 5 : 2;
        double rounded = Math.Round(value, digits);
        if (rounded == 0) rounded = 0;
        return rounded.ToString($"F{digits}", CultureInfo.InvariantCulture);
    }

    public static string AxisLabel(double db, string unit, double step)
    {
        if (!double.IsFinite(db)) return "";
        return unit switch
        {
            "%" => UnitValue(db, "%").ToString("G", CultureInfo.InvariantCulture),
            "ppm" => UnitValue(db, "ppm").ToString("F0", CultureInfo.InvariantCulture),
            _ => db.ToString(step >= 1 ? "F0" : step >= 0.1 ? "F1" : "F2", CultureInfo.InvariantCulture)
        };
    }

    public static string Plain(double value)
    {
        if (value == 0) return "0";
        if (Math.Abs(value) >= 100000 || Math.Abs(value) < 0.0001)
            return value.ToString("G6", CultureInfo.InvariantCulture);
        return value.ToString("0.####", CultureInfo.InvariantCulture);
    }

    public static string Duration(double seconds)
    {
        if (!double.IsFinite(seconds) || seconds <= 0) return "00:00.0";
        int tenths = (int)Math.Round(seconds * 10);
        int fraction = tenths % 10;
        int total = tenths / 10;
        int s = total % 60;
        int m = (total / 60) % 60;
        int h = total / 3600;
        return h > 0
            ? $"{h:00}:{m:00}:{s:00}.{fraction}"
            : $"{m:00}:{s:00}.{fraction}";
    }
}
