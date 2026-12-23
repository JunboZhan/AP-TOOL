using System.Buffers;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using NAudio.Wave;
using NAudio.Wave.Asio;

namespace APTool;

// The driver already maps all inputs. Recording does not change the measurement routes.
internal sealed record RecordingInput(string Name, int Rate, int BlockSize, string[] Names, AsioSampleType[] Formats)
{
    public volatile Recording? Active;
}

internal enum RecordingFormat { Wav, DecimalCsv, HexCsv }

internal sealed partial class Recording : IDisposable
{
    public const int Group = 64;
    internal struct Peak
    {
        public float Low, High;
        public void Add(float x) { Low = Math.Min(Low,x); High = Math.Max(High,x); }
    }

    private readonly FileStream file;
    private readonly byte[] ring;
    private readonly RawChannel[] tracks;
    private readonly int stride, blockSize;
    private readonly int capacity;
    private readonly long maxFrames;
    private long written, consumed, stopAt = long.MaxValue;
    private const int Page = 1024;
    private readonly List<Peak[]> overview = [];
    private readonly List<List<Peak[]>> levels = [];
    public int[] Channels { get; }
    public int Count => Channels.Length;
    public int Rate { get; }
    public string Device { get; }
    public float[] Maximum { get; }
    public Task Finished { get; }
    public string? Warning { get; private set; }
    public long Frames => Volatile.Read(ref consumed);
    public double Seconds => (double)Frames/Rate;
    public long Bytes => Frames*stride;
    public string SampleFormat { get; }
    public DateTime Started { get; } = DateTime.Now;

    public Recording(RecordingInput input,int[] channels)
        : this(input.Name,input.Rate,channels.Distinct().Order().ToArray(),input.Formats,input.BlockSize)
    {
    }

    private Recording(string device,int rate,int[] channels,AsioSampleType[] formats,int framesPerBlock=0)
    {
        Channels=channels;
        if (Count is < 1 or > ChannelPicker.Limit || Channels.Any(c=>c<0 || (framesPerBlock!=0 && c>=formats.Length)))
            throw new ArgumentException("请选择 1 至 16 路输入通道。");
        Rate = rate;
        Device = device;
        blockSize = framesPerBlock;
        tracks = new RawChannel[Count];
        for (int c=0;c<Count;c++)
        {
            tracks[c]=new RawChannel(formats[blockSize==0 ? c : Channels[c]],stride);
            stride+=tracks[c].Width;
        }
        SampleFormat=string.Join(" / ",tracks.Select(t=>t.Label).Distinct());
        capacity = Math.Max(Rate,4*blockSize);
        maxFrames = (uint.MaxValue-65536L)/(Count*sizeof(float));
        ring = blockSize==0 ? [] : new byte[capacity*stride];
        Maximum = new float[Count];
        file = new FileStream(Path.Combine(Path.GetTempPath(),Path.GetRandomFileName()),
            FileMode.CreateNew,FileAccess.ReadWrite,FileShare.Read,1,FileOptions.DeleteOnClose);
        levels.Add(overview);
        Finished = blockSize==0 ? Task.CompletedTask :
            Task.Factory.StartNew(Drain,CancellationToken.None,TaskCreationOptions.LongRunning,TaskScheduler.Default);
    }

    // Single ASIO producer. Publish a complete interleaved block or none of it.
    // No allocations, locks, waits or file operations on the audio thread.
    public unsafe void Push(nint[] buffers)
    {
        if (Volatile.Read(ref stopAt)!=long.MaxValue) return;
        long start = written;
        int n = blockSize;
        if (start+n-Volatile.Read(ref consumed)>capacity || start+n>maxFrames)
        {
            Warning = start+n>maxFrames ? "已达到单个 WAV 文件的大小上限。" : "磁盘写入跟不上采集速度，已在丢帧前停止。";
            Stop();
            return;
        }
        for (int c=0;c<Count;c++)
        {
            var track=tracks[c];
            int width=track.Width;
            var source=new ReadOnlySpan<byte>((void*)buffers[Channels[c]],n*width);
            int pos = (int)(start%capacity)*stride+track.Offset;
            for (int i=0;i<n;i++)
            {
                source.Slice(i*width,width).CopyTo(ring.AsSpan(pos,width));
                pos += stride;
                if (pos>=ring.Length) pos -= ring.Length;
            }
        }
        Volatile.Write(ref written,start+n);
    }

    public void Stop() => Interlocked.CompareExchange(ref stopAt,Volatile.Read(ref written),long.MaxValue);

    private void Drain()
    {
        try
        {
            while (true)
            {
                long start = consumed;
                long end = Math.Min(Volatile.Read(ref written),Volatile.Read(ref stopAt));
                if (start>=end)
                {
                    if (start>=Volatile.Read(ref stopAt)) break;
                    Thread.Sleep(8);
                    continue;
                }
                int offset = (int)(start%capacity);
                int n = (int)Math.Min(end-start,Math.Min(16384,capacity-offset));
                var block = ring.AsSpan(offset*stride,n*stride);
                file.Write(block);
                Index(block,start,n);
                Volatile.Write(ref consumed,start+n);
            }
            file.Flush();
            BuildLevels(default);
        }
        catch (Exception ex)
        {
            Stop();
            Warning = $"录制中断，临时文件写入失败。{ex.Message}";
        }
    }

    // Keep only two extrema per channel per group in memory, independent of GUI refresh.
    private void Index(ReadOnlySpan<byte> data,long first,int n)
    {
        int pos=0;
        while (n>0)
        {
            int group=(int)(first/Group);
            if (group/Page==overview.Count) overview.Add(new Peak[Page*Count]);
            var peaks=overview[group/Page].AsSpan(group%Page*Count,Count);
            int step=Math.Min(n,Group-(int)(first%Group));
            for (int i=0;i<step;i++)
                for (int c=0;c<Count;c++)
                {
                    float value=tracks[c].Normalized(data[pos..]);
                    pos+=tracks[c].Width;
                    if (i==0 && first%Group==0) peaks[c].Low=peaks[c].High=value;
                    else peaks[c].Add(value);
                    Maximum[c]=Math.Max(Maximum[c],Math.Abs(value));
                }
            first+=step;
            n-=step;
        }
    }

    // Merge eight neighbouring peak pairs at a time, once, off the UI thread.
    private void BuildLevels(CancellationToken cancel)
    {
        int count=(int)((Frames+Group-1)/Group);
        while (count>512)
        {
            int level=levels.Count-1;
            var coarser=new List<Peak[]>();
            for (int i=0;i<count;i+=8)
            {
                int group=i/8;
                if (group%Page==0)
                {
                    cancel.ThrowIfCancellationRequested();
                    coarser.Add(new Peak[Page*Count]);
                }
                for (int c=0;c<Count;c++)
                {
                    var peak=AtGroup(i,c,level);
                    for (int j=i+1;j<Math.Min(i+8,count);j++)
                    {
                        var p=AtGroup(j,c,level);
                        peak.Low=Math.Min(peak.Low,p.Low);
                        peak.High=Math.Max(peak.High,p.High);
                    }
                    coarser[group/Page][group%Page*Count+c]=peak;
                }
            }
            levels.Add(coarser);
            count=(count+7)/8;
        }
    }

    public (int Level,int Step) Resolution(double framesPerPixel)
    {
        if (framesPerPixel<Group) return (-1,1);
        int level=0, step=Group;
        while (level+1<levels.Count && step*8<=framesPerPixel) { level++; step*=8; }
        return (level,step);
    }

    public Peak AtGroup(int group,int channel,int level=0) => levels[level][group/Page][group%Page*Count+channel];

    public void Read(long first,Span<float> samples)
    {
        int size=samples.Length/Count*stride;
        byte[] buffer=ArrayPool<byte>.Shared.Rent(size);
        try
        {
            ReadRaw(first,buffer.AsSpan(0,size));
            for (int frame=0, i=0; frame<size; frame+=stride)
                foreach (var track in tracks)
                    samples[i++]=track.Normalized(buffer.AsSpan(frame+track.Offset));
        }
        finally { ArrayPool<byte>.Shared.Return(buffer); }
    }

    private void ReadRaw(long first,Span<byte> bytes)
    {
        if (!Finished.IsCompleted || first<0 || first*stride+bytes.Length>Bytes)
            throw new InvalidOperationException("无效的录音范围。");
        long offset=first*stride;
        while (bytes.Length>0)
        {
            int read=RandomAccess.Read(file.SafeFileHandle,bytes,offset);
            if (read==0) throw new EndOfStreamException();
            offset+=read;
            bytes=bytes[read..];
        }
    }

    public void Save(string path, RecordingFormat format=RecordingFormat.Wav,
        CancellationToken cancel=default, IProgress<int>? progress=null)
    {
        if (!Finished.IsCompleted || Frames==0) throw new InvalidOperationException("尚无可保存的录音。");
        string temp=Path.Combine(Path.GetDirectoryName(Path.GetFullPath(path))!,Path.GetRandomFileName());
        using var stream=new FileStream(temp,FileMode.CreateNew,FileAccess.Write);
        try
        {
            if (format!=RecordingFormat.Wav)
                SaveCsv(stream,format==RecordingFormat.HexCsv,cancel,progress);
            else using (var wav=new WaveFileWriter(stream,WaveFormat.CreateIeeeFloatWaveFormat(Rate,Count)))
            {
                var buffer=new byte[16384*Count*sizeof(float)];
                int percent=-1;
                for (long first=0;first<Frames;first+=16384)
                {
                    cancel.ThrowIfCancellationRequested();
                    int n=(int)Math.Min(Frames-first,16384)*Count;
                    Read(first,MemoryMarshal.Cast<byte,float>(buffer.AsSpan())[..n]);
                    wav.Write(buffer,0,n*sizeof(float));
                    int next=(int)((first+n/Count)*100/Frames);
                    if (next!=percent) progress?.Report(percent=next);
                }
            }
            cancel.ThrowIfCancellationRequested();
            if (format==RecordingFormat.Wav) SaveChannelMap(temp);
            File.Move(temp,path,true);
        }
        finally
        {
            stream.Dispose();
            if (File.Exists(temp)) File.Delete(temp);
        }
    }

    private void SaveCsv(Stream stream,bool hex,CancellationToken cancel,IProgress<int>? progress)
    {
        using var csv=new StreamWriter(stream,new UTF8Encoding(true),65536);
        csv.Write("Sample,Time_s");
        for (int c=0;c<Count;c++) csv.Write($",CH{Channels[c]+1}_{tracks[c].Label}");
        csv.WriteLine();
        const int chunk=4096;
        var buffer=new byte[chunk*stride];
        Span<char> text=stackalloc char[32];
        int percent=-1;
        for (long first=0;first<Frames;first+=chunk)
        {
            cancel.ThrowIfCancellationRequested();
            int n=(int)Math.Min(Frames-first,chunk);
            ReadRaw(first,buffer.AsSpan(0,n*stride));
            for (int i=0;i<n;i++)
            {
                long frame=first+i;
                frame.TryFormat(text,out int length,provider:CultureInfo.InvariantCulture);
                csv.Write(text[..length]);
                csv.Write(',');
                ((double)frame/Rate).TryFormat(text,out length,"F12",CultureInfo.InvariantCulture);
                csv.Write(text[..length]);
                foreach (var track in tracks)
                {
                    csv.Write(',');
                    track.WriteValue(csv,buffer.AsSpan(i*stride+track.Offset),hex);
                }
                csv.WriteLine();
            }
            int next=(int)((first+n)*100/Frames);
            if (next!=percent) progress?.Report(percent=next);
        }
    }

    public void Dispose()
    {
        Stop();
        Finished.GetAwaiter().GetResult();
        file.Dispose();
    }
}
