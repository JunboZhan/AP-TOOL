using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace APTool;

internal record LatencyRow(DateTime Time,Guid Batch,int Group,int Round,bool Auto,bool Cross,
    string Output,string Input,int OutHz,int InHz,int OutSize,int InSize,int Level,int? Samples,
    int? OutReport,int? InReport,double? Peak,double? Noise,double? Quality,string Note)
{
    public static LatencyRow From(LatencyRoute r,Guid batch,int round,bool auto,int level,LatencyMatch? match,string error="")
    {
        var o=r.Out.Device;
        var i=r.In.Device;
        return new(DateTime.UtcNow,batch,r.Group,round,auto,!r.Same,r.Out.ToString(),r.In.ToString(),
            o.Rate,i.Rate,o.Frames,i.Frames,level,match?.Samples,match==null ? null : o.OutputReport,
            match==null ? null : i.InputReport,match?.Peak,match?.Noise,match?.Quality,match?.Note ?? error);
    }
    public double? Ms => Samples*1000.0/InHz;
    public double? OutMs => OutReport*1000.0/OutHz;
    public double? InMs => InReport*1000.0/InHz;
    public double? Total => OutMs+InMs;
    public int? Report => Total is double t ? (int)Math.Round(t*InHz/1000,MidpointRounding.AwayFromZero) : null;
    public int? Delta => Samples-Report;
    public double? Difference => Ms-Total;
    public string Mode => (Auto ? "自动 · " : "")+(Peak==null ? "未测" : Cross ? "跨设备估算" : "同设备实测");
    public string Status => Note.Length>0 ? Note : "正常";
    public string Local => Time.ToLocalTime().ToString("MM-dd HH:mm:ss");
    public string Rate => OutHz==InHz ? $"{InHz/1000.0:g}" : $"{OutHz/1000.0:g} → {InHz/1000.0:g}";
    public string Buffer => OutSize==InSize ? $"{InSize}" : $"{OutSize} → {InSize}";
    public static string Value(double? v) => v.HasValue ? (Math.Abs(v.Value)<.0005 ? 0 : v.Value).ToString("F3",CultureInfo.InvariantCulture) : "—";
    public string Result => Value(Ms);
    public string SumText => Value(Total);
    public string DiffText => Value(Difference);
    public string Pair => Output+"   →   "+Input;
    public string Detail => $"{Pair}\n{Rate} kHz  ·  {Buffer} 帧  ·  {Level} dBFS  ·  {Mode}\n输出报告 {Value(OutMs)} ms / {OutReport} 点     输入报告 {Value(InMs)} ms / {InReport} 点\n{Status}";
}

internal record LatencyChoice(string Output="",int OutIndex=0,string Input="",int InIndex=0,
    string OutLabel="",string InLabel="");
internal sealed class LatencyLog
{
    public int Wait {get;set;}=20;
    public int Count {get;set;}=1;
    public List<LatencyChoice> Choices {get;set;}=[];
    public List<LatencyRow> Rows {get;set;}=[];
    internal void Add(IEnumerable<LatencyRow> batch)
    {
        Rows.InsertRange(0,batch);
        if (Rows.Count>500) Rows.RemoveRange(500,Rows.Count-500);
    }
    internal void ClearHistory(string? path)
    {
        var previous=Rows;
        Rows=[];
        try { if (path!=null) Save(path); }
        catch { Rows=previous; throw; }
    }
    internal static readonly string FileName=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"APTool","latency.json");
    static readonly JsonSerializerOptions Options=new(){ IgnoreReadOnlyProperties=true };
    internal static LatencyLog Load(string path)
    {
        if (!File.Exists(path)) return new();
        var result=JsonSerializer.Deserialize<LatencyLog>(File.ReadAllText(path),Options);
        if (result?.Choices==null || result.Rows==null || result.Rows.Any(r=>r?.Note==null) ||
            result.Choices.Any(c=>c?.Output==null || c.Input==null) || result.Count is <1 or >10)
            throw new InvalidDataException("记录文件无效");
        return result;
    }
    internal void Save(string path)
    {
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllText(path+".tmp",JsonSerializer.Serialize(this,Options));
        File.Move(path+".tmp",path,true);
    }
    internal string Csv()
    {
        static string Q(string str)
        {
            if (str.Length>0 && "=+-@\t\r\n".Contains(str[0])) str="'"+str;
            return "\"" + str.Replace("\"","\"\"") + "\"";
        }
        static string N(double? v) => v==null ? "" : LatencyRow.Value(v);
        var s=new StringBuilder("时间,批次,组号,轮次,模式,输出,输入,输出Hz,输入Hz,输出缓冲帧,输入缓冲帧,测试dBFS,往返ms,输入采样点,输出估算ms,输入估算ms,报告总计ms,偏差ms,峰值dBFS,底噪dBFS,相关系数,备注,报告值采样点,差值采样点,输出报告值采样点,输入报告值采样点\r\n");
        foreach(var r in Rows)
            s.AppendLine(string.Join(",",r.Time.ToString("O"),r.Batch,r.Group,r.Round,Q(r.Mode),Q(r.Output),Q(r.Input),
                r.OutHz,r.InHz,r.OutSize,r.InSize,r.Level,N(r.Ms),r.Samples,N(r.OutMs),N(r.InMs),N(r.Total),
                N(r.Difference),N(r.Peak),N(r.Noise),N(r.Quality),Q(r.Note),r.Report,r.Delta,r.OutReport,r.InReport));
        return s.ToString();
    }
}
