using System.Buffers.Binary;
using System.Globalization;
using System.IO;
using NAudio.Wave;
using NAudio.Wave.Asio;

namespace APTool;

internal sealed partial class Recording
{
    public bool Imported => blockSize==0;
    public RecordingFormat OriginalFormat { get; private set; }

    public static Recording Import(string path,CancellationToken cancel=default,IProgress<int>? progress=null)
    {
        cancel.ThrowIfCancellationRequested();
        return Path.GetExtension(path).ToLowerInvariant() switch
        {
            ".wav" => ImportWav(path,cancel,progress),
            ".csv" => ImportCsv(path,cancel,progress),
            _ => throw new InvalidDataException("请选择 WAV 或 AP Tool 导出的 CSV 文件。")
        };
    }

    // Optional RIFF chunk. Older recordings without this mapping use WAV channel order.
    private void SaveChannelMap(string path)
    {
        if (Channels.SequenceEqual(Enumerable.Range(0,Count))) return;
        using var fileStream=File.Open(path,FileMode.Open,FileAccess.Write,FileShare.None);
        using var writer=new BinaryWriter(fileStream);
        fileStream.Seek(0,SeekOrigin.End);
        writer.Write("apCH"u8);
        writer.Write(Count*4);
        foreach (int channel in Channels) writer.Write(channel+1);
        fileStream.Position=4;
        writer.Write(checked((uint)(fileStream.Length-8)));
    }

    private static int[] WavChannels(WaveFileReader reader,int count)
    {
        int[] ids=Enumerable.Range(0,count).ToArray();
        var map=reader.ExtraChunks.FirstOrDefault(c=>c.IdentifierAsString=="apCH" && c.Length==count*4);
        if (map==null) return ids;
        var data=reader.GetChunkData(map);
        for (int c=0;c<count;c++)
        {
            int id=BinaryPrimitives.ReadInt32LittleEndian(data.AsSpan(c*4));
            if (id<=0 || (c>0 && id<=ids[c-1]+1)) throw new InvalidDataException("WAV 通道编号无效。");
            ids[c]=id-1;
        }
        return ids;
    }

    private static Recording ImportWav(string path,CancellationToken cancel,IProgress<int>? progress)
    {
        using var reader=new WaveFileReader(path);
        var format=reader.WaveFormat;
        int count=format.Channels;
        if (count is <1 or >ChannelPicker.Limit || format.SampleRate<=0)
            throw new InvalidDataException("请使用 1 至 16 个通道的 WAV 文件。");
        var encoding=format.Encoding;
        if (format is WaveFormatExtensible ext)
        {
            if (ext.SubFormat==new Guid("00000001-0000-0010-8000-00aa00389b71")) encoding=WaveFormatEncoding.Pcm;
            if (ext.SubFormat==new Guid("00000003-0000-0010-8000-00aa00389b71")) encoding=WaveFormatEncoding.IeeeFloat;
        }
        var type=(encoding,format.BitsPerSample) switch
        {
            (WaveFormatEncoding.Pcm,16) => AsioSampleType.Int16LSB,
            (WaveFormatEncoding.Pcm,24) => AsioSampleType.Int24LSB,
            (WaveFormatEncoding.Pcm,32) => AsioSampleType.Int32LSB,
            (WaveFormatEncoding.IeeeFloat,32) => AsioSampleType.Float32LSB,
            (WaveFormatEncoding.IeeeFloat,64) => AsioSampleType.Float64LSB,
            _ => throw new InvalidDataException("支持 16/24/32 位 PCM 或 32/64 位浮点 WAV。")
        };
        if (format.BlockAlign!=count*Pcm.Bytes(type) || reader.Length==0 || reader.Length%format.BlockAlign!=0)
            throw new InvalidDataException("WAV 数据为空或采样帧不完整。");
        var audio=new Recording(Path.GetFileName(path),format.SampleRate,WavChannels(reader,count),
            Enumerable.Repeat(type,count).ToArray());
        try
        {
            var bytes=new byte[16384*audio.stride];
            int last=-1;
            while (audio.Bytes<reader.Length)
            {
                cancel.ThrowIfCancellationRequested();
                int size=(int)Math.Min(reader.Length-audio.Bytes,bytes.Length);
                reader.ReadExactly(bytes,0,size);
                audio.Append(bytes.AsSpan(0,size));
                int next=(int)(audio.Bytes*100/reader.Length);
                if (last!=next) progress?.Report(last=next);
            }
            return audio.CompleteImport(cancel);
        }
        catch { audio.Dispose(); throw; }
    }

    private void Append(ReadOnlySpan<byte> bytes)
    {
        int frames=bytes.Length/stride;
        if (consumed+frames>maxFrames) throw new InvalidDataException("录音超出当前支持的 WAV 长度。");
        file.Write(bytes);
        Index(bytes,consumed,frames);
        consumed+=frames;
    }

    private Recording CompleteImport(CancellationToken cancel)
    {
        file.Flush();
        BuildLevels(cancel);
        cancel.ThrowIfCancellationRequested();
        return this;
    }

    private static Recording ImportCsv(string path,CancellationToken cancel,IProgress<int>? progress)
    {
        using var csv=new StreamReader(path);
        var header=csv.ReadLine()?.Split(',') ?? [];
        int count=header.Length-2;
        if (count is <1 or >ChannelPicker.Limit || header[0]!="Sample" || header[1]!="Time_s")
            throw new InvalidDataException("请选择 AP Tool 导出的 CSV 表格，需包含 Sample、Time_s 和通道列。");
        var channels=new int[count];
        var formats=new AsioSampleType[count];
        for (int c=0;c<count;c++)
        {
            var field=header[c+2];
            int divider=field.IndexOf('_');
            if (divider<3 || !field.StartsWith("CH",StringComparison.Ordinal) ||
                !int.TryParse(field.AsSpan(2,divider-2),NumberStyles.None,CultureInfo.InvariantCulture,out int id) ||
                id<=0 || (c>0 && id<=channels[c-1]+1)) throw new InvalidDataException("CSV 通道编号无效。");
            channels[c]=id-1;
            formats[c]=field[(divider+1)..] switch
            {
                "Int16" => AsioSampleType.Int16LSB, "Int24" => AsioSampleType.Int24LSB,
                "Int32" => AsioSampleType.Int32LSB, "Float32" => AsioSampleType.Float32LSB,
                "Float64" => AsioSampleType.Float64LSB,
                _ => throw new InvalidDataException($"无法识别 CH{id} 的采样格式。")
            };
        }
        string first=csv.ReadLine() ?? throw new InvalidDataException("CSV 没有采样数据。");
        string? second=csv.ReadLine();
        int rate=48000;
        if (second!=null)
        {
            string[] fields=second.Split(',');
            if (fields.Length!=count+2 || !double.TryParse(fields[1],NumberStyles.Float,CultureInfo.InvariantCulture,out double t)
                || !double.IsFinite(t) || t<=0 || 1/t is <1 or >1000000)
                throw new InvalidDataException("无法从 CSV 时间列计算采样率。");
            rate=(int)Math.Round(1/t);
        }
        bool hex=first.Split(',').ElementAtOrDefault(2)?.StartsWith("0x",StringComparison.OrdinalIgnoreCase)==true;
        var audio=new Recording(Path.GetFileName(path),rate,channels,formats)
        {
            OriginalFormat=hex ? RecordingFormat.HexCsv : RecordingFormat.DecimalCsv,
            Warning=second==null ? "仅有一帧，无法推算采样率，按 48 kHz 打开。" : null
        };
        try
        {
            const int chunk=4096;
            var data=new byte[chunk*audio.stride];
            int used=0,last=-1;
            for (long number=0;;number++)
            {
                if (used==0) cancel.ThrowIfCancellationRequested();
                string? line=number switch { 0=>first,1=>second,_=>csv.ReadLine() };
                if (line==null) break;
                audio.ParseFrame(line,number,data.AsSpan(used*audio.stride),hex);
                if (++used!=chunk) continue;
                audio.Append(data);
                used=0;
                int next=(int)(100*csv.BaseStream.Position/csv.BaseStream.Length);
                if (last!=next) progress?.Report(last=next);
            }
            if (used>0) audio.Append(data.AsSpan(0,used*audio.stride));
            return audio.CompleteImport(cancel);
        }
        catch { audio.Dispose(); throw; }
    }

    private void ParseFrame(ReadOnlySpan<char> row,long expected,Span<byte> frame,bool hex)
    {
        Span<Range> fields=stackalloc Range[ChannelPicker.Limit+3];
        var culture=CultureInfo.InvariantCulture;
        if (row.Split(fields,',')!=Count+2 ||
            !long.TryParse(row[fields[0]],NumberStyles.None,culture,out long number) || number!=expected ||
            !double.TryParse(row[fields[1]],NumberStyles.Float,culture,out double time) || !double.IsFinite(time) ||
            Math.Abs(time-(double)expected/Rate)>1e-9)
            throw new InvalidDataException($"CSV 第 {expected+2} 行的帧号、时间或列数无效。");
        for (int c=0;c<Count;c++)
            if (!tracks[c].TryParse(row[fields[c+2]],frame[tracks[c].Offset..],hex))
                throw new InvalidDataException($"CSV 第 {expected+2} 行 CH{Channels[c]+1} 的采样值无效。");
    }
}
