using NAudio.Wave.Asio;

[assembly: System.Runtime.CompilerServices.InternalsVisibleTo("Verify")]

namespace APTool;

public sealed class Capture(int channel, double rate, AsioSampleType format = AsioSampleType.Float64LSB)
{
    public int Channel => channel;
    public AsioSampleType Format => format;
    public readonly Analyzer Analyzer = new(rate,format);
    private readonly double[] ring = new double[rate > 218450 ? 524288 : 262144];
    private double[]? window;
    private long written, start;
    public long End => Volatile.Read(ref written);
    public double Rate => rate;
    private long last;

    // One ASIO producer, independent analyzer and monitor readers. Publish only complete blocks.
    public void Push(ReadOnlySpan<double> samples, long pos)
    {
        if (written == 0) start = pos;
        foreach (double sample in samples) ring[pos++ & (ring.Length - 1)] = sample;
        Volatile.Write(ref written, pos);
    }

    public bool Copy(long end, Span<double> dst)
    {
        long current = End;
        if (end > current || end - dst.Length < start) return false;
        int index = (int)((end - dst.Length) & (ring.Length - 1));
        int first = Math.Min(ring.Length - index,dst.Length);
        ring.AsSpan(index,first).CopyTo(dst);
        ring.AsSpan(0,dst.Length-first).CopyTo(dst[first..]);
        return End - end <= ring.Length - dst.Length - 16384;
    }

    public Reading? Read(bool levelOnly = false)
    {
        long end = Volatile.Read(ref written);
        int n = Analyzer.Size;
        if (end < n || end == last) return null;
        var x = window ??= new double[n];
        if (!Copy(end,x)) return null;
        last = end;
        return Analyzer.Measure(x,levelOnly);
    }
}

public enum Signal { Sine, Square, Noise, Constant, File }

public readonly record struct ChannelTone(double Hertz, double Db)
{
    public double Gain { get; } = Math.Pow(10, Db / 20);
}

public sealed record Tone(int[] Channels, double Hertz, double Db, bool Enabled,
    Signal Mode = Signal.Sine, int Code = 0, Clip? File = null, ChannelTone[]? Independent = null)
{
    private readonly ChannelTone shared = new(Hertz,Db);
    internal ChannelTone At(int index) => Independent?[index] ?? shared;
}

public sealed class Generator(double rate)
{
    private double phase, gain, target, delta;
    public bool Silent => gain == 0 && target == 0;
    private int left;
    private uint seed = 0x326aff97;

    private double Noise()
    {
        seed ^= seed << 13;
        seed ^= seed >> 17;
        seed ^= seed << 5;
        return seed / 2147483648.0 - 1;
    }

    public void Reset()
    {
        phase = gain = target = 0;
        seed = 0x326aff97;
        left = 0;
    }

    public void Follow(Generator source)
    {
        phase = source.phase;
        seed = source.seed;
    }

    public void Fill(Span<double> samples, Tone tone, int index = 0)
    {
        if (!tone.Enabled && gain == 0)
        {
            samples.Clear();
            return;
        }
        var channel = tone.At(index);
        double next = tone.Enabled ? channel.Gain : 0;
        if (target != next)
        {
            target = next;
            left = (int)(rate * .005);
            delta = (target - gain) / left;
        }
        double step = Math.Tau * channel.Hertz / rate;
        for (int i = 0; i < samples.Length; i++)
        {
            if (left > 0) gain = --left == 0 ? target : gain + delta;
            samples[i] = gain * (tone.Mode switch
            {
                Signal.Noise => Noise(),
                Signal.Square => phase < Math.PI ? 1.0 : -1.0,
                Signal.File => 1.0, // common gain envelope
                _ => Math.Sin(phase)
            });
            phase += step;
            if (phase >= Math.Tau) phase -= Math.Tau;
        }
    }
}

internal static unsafe class Pcm
{
    internal static string Label(AsioSampleType type) => type.ToString().Replace("LSB","");
    internal static bool Floating(AsioSampleType type) => type is AsioSampleType.Float32LSB or AsioSampleType.Float64LSB;
    internal static int Bytes(AsioSampleType t) => t switch
    {
        AsioSampleType.Int16LSB => 2,
        AsioSampleType.Int24LSB => 3,
        AsioSampleType.Int32LSB or AsioSampleType.Float32LSB => 4,
        AsioSampleType.Float64LSB => 8,
        _ => throw new NotSupportedException($"不支持音频格式 {t}")
    };

    internal static void Decode(nint buffer, AsioSampleType t, Span<double> dst)
    {
        byte* p = (byte*)buffer;
        for (int i = 0; i < dst.Length; i++)
        {
            double value = t switch
            {
                AsioSampleType.Int16LSB => ((short*)p)[i] / 32768.0,
                AsioSampleType.Int24LSB => (p[3*i] | p[3*i+1] << 8 | (sbyte)p[3*i+2] << 16) / 8388608.0,
                AsioSampleType.Int32LSB => ((int*)p)[i] / 2147483648.0,
                AsioSampleType.Float32LSB => ((float*)p)[i],
                AsioSampleType.Float64LSB => ((double*)p)[i],
                _ => throw new NotSupportedException($"不支持音频格式 {t}")
            };
            dst[i] = double.IsFinite(value) ? value : 0;
        }
    }

    internal static void Constant(int code, nint buffer, int frames, AsioSampleType type)
    {
        // The most significant bits of Q1.31 are the native integer sample.
        switch (type)
        {
            case AsioSampleType.Int32LSB: new Span<int>((void*)buffer,frames).Fill(code); break;
            case AsioSampleType.Int16LSB: new Span<short>((void*)buffer,frames).Fill((short)(code >> 16)); break;
            case AsioSampleType.Int24LSB:
                byte* p = (byte*)buffer;
                for (int i = 0; i < frames; i++)
                {
                    *p++ = (byte)(code >> 8);
                    *p++ = (byte)(code >> 16);
                    *p++ = (byte)(code >> 24);
                }
                break;
            case AsioSampleType.Float32LSB: new Span<float>((void*)buffer,frames).Fill(code/2147483648f); break;
            case AsioSampleType.Float64LSB: new Span<double>((void*)buffer,frames).Fill(code/2147483648.0); break;
        }
    }

    internal static void Encode(ReadOnlySpan<double> src, nint buffer, AsioSampleType t)
    {
        byte* p = (byte*)buffer;
        for (int i = 0; i < src.Length; i++)
        {
            double v = src[i];
            switch (t)
            {
                case AsioSampleType.Int16LSB: ((short*)p)[i] = (short)Math.Round(v * 32767); break;
                case AsioSampleType.Int24LSB:
                    int s = (int)Math.Round(v * 8388607);
                    p[3*i] = (byte)s;
                    p[3*i+1] = (byte)(s >> 8);
                    p[3*i+2] = (byte)(s >> 16);
                    break;
                case AsioSampleType.Int32LSB: ((int*)p)[i] = (int)Math.Round(v * int.MaxValue); break;
                case AsioSampleType.Float32LSB: ((float*)p)[i] = (float)v; break;
                case AsioSampleType.Float64LSB: ((double*)p)[i] = v; break;
            }
        }
    }
}

internal sealed class SignalPath(double rate, int frames, AsioSampleType[] inputs, AsioSampleType[] outputs)
{
    private readonly Generator[] generators = outputs.Select(_ => new Generator(rate)).ToArray();
    private int[]? active;
    private readonly double[] block = new double[frames], fileSamples = new double[frames];
    private long sampleTime;
    private Clip? playing;
    private double cursor;
    private Signal mode;

    private double PlayChannel(Clip clip, int track)
    {
        double step = clip.Rate / rate, pos = cursor;
        for (int i = 0; i < frames; i++)
        {
            fileSamples[i] = Math.Clamp(block[i] * clip.Sample(pos,track),-1,1);
            pos += step;
            if (pos >= clip.Frames) pos %= clip.Frames;
        }
        return pos;
    }

    public unsafe void Process(nint[] ins, nint[] outs, Capture[]? captures, Tone? tone, Recording? recording = null,
        LatencyStream? test = null)
    {
        long stamp = test == null ? 0 : System.Diagnostics.Stopwatch.GetTimestamp();
        for (int i = 0; i < outs.Length; i++)
            new Span<byte>((void*)outs[i], frames * Pcm.Bytes(outputs[i])).Clear();
        recording?.Push(ins);
        if (captures != null)
        {
            foreach (var input in captures)
            {
                int c = input.Channel;
                Pcm.Decode(ins[c], inputs[c], block);
                input.Push(block,sampleTime);
            }
        }
        sampleTime += frames;
        if (test != null)
        {
            test.Process(ins,outs,inputs,outputs,block,stamp);
            tone = null;
        }
        if (tone == null || mode != tone.Mode)
        {
            if (active != null)
                foreach (int c in active) generators[c].Reset();
            active = null;
            playing = null;
            if (tone == null) return;
            mode = tone.Mode;
        }
        if (active != tone.Channels)
        {
            if (active != null)
                foreach (int c in active)
                    if (Array.IndexOf(tone.Channels,c) < 0) generators[c].Reset();
            active = tone.Channels;
        }
        if (mode == Signal.Constant)
        {
            if (tone.Enabled)
                foreach (int c in active) Pcm.Constant(tone.Code,outs[c],frames,outputs[c]);
            return;
        }
        if (playing != tone.File) { cursor = 0; playing = tone.File; }
        double nextCursor = cursor;
        // Each oscillator advances independently. Every file track starts at the
        // same frame, regardless of the number of outputs or their gain ramps.
        for (int i = active.Length - 1; i >= 0; i--)
        {
            int c = active[i];
            var generator = generators[c];
            if (!tone.Enabled && generator.Silent) continue;
            if (i != 0 && tone.Independent == null) generator.Follow(generators[active[0]]);
            generator.Fill(block,tone,i);
            if (mode == Signal.File)
            {
                if (playing == null) continue;
                nextCursor = PlayChannel(playing,i % playing.Channels);
                Pcm.Encode(fileSamples,outs[c],outputs[c]);
            }
            else Pcm.Encode(block,outs[c],outputs[c]);
        }
        cursor = tone.Enabled ? nextCursor : 0;
    }
}

// One stream per physical driver. All channels stay mapped for live routing.
public sealed class Session : IDisposable, ILatencySession
{
    internal const string VoltName = "AP Volt Float ASIO";
    public static string[] Drivers()
    {
        var names = AsioDriver.GetAsioDriverNames();
        return VoltDriver.PortableAvailable ? names.Prepend(VoltName).Distinct(StringComparer.OrdinalIgnoreCase).ToArray() : names;
    }
    internal static AsioDriver OpenDriver(string name) => name == VoltName
        ? VoltDriver.Open()
        : AsioDriver.GetAsioDriverByName(name);
    public string Name { get; }
    public double Rate { get; }
    public int Frames { get; }
    public string[] Inputs { get; }
    internal AsioSampleType[] InputFormats => Recorder.Formats;
    public string[] Outputs { get; }
    public volatile Capture[]? Input;
    internal RecordingInput Recorder { get; }
    public volatile Tone? Output;
    private volatile LatencyStream? Test;
    LatencyStream? ILatencySession.Test { set=>Test=value; }
    LatencyDevice ILatencySession.Inspect()=>Inspect();
    internal LatencyDevice Inspect()
    {
        var driver = asio.Driver;
        if (Interrupted || driver.GetSampleRate() != Rate)
            throw new InvalidOperationException($"{Name} 数据流中断或采样率已改变");
        driver.GetChannels(out int inputs,out int outputs);
        if (inputs!=Inputs.Length || outputs!=Outputs.Length)
            throw new InvalidOperationException($"{Name} 通道数已变更，请刷新驱动");
        void Verify(string[] labels,bool input)
        {
            for(int i=0;i<labels.Length;i++)
                if ($"{i+1:00}    {driver.GetChannelInfo(i,input).name}"!=labels[i])
                    throw new InvalidOperationException($"{Name} 通道配置有变化，请重新打开驱动");
        }
        Verify(Inputs,true);
        Verify(Outputs,false);
        int? read=null,write=null;
        if (driver.GetLatencies(out int a,out int b) is AsioError.ASE_OK or AsioError.ASE_SUCCESS)
        {
            if (a>=0) read=a;
            if (b>=0) write=b;
        }
        return new(Name,(int)Math.Round(Rate),Frames,Inputs,Outputs,Rates,Sizes,read,write);
    }
    private readonly AsioDriverExt asio;
    private readonly SignalPath path;
    private volatile bool reset, disposed;
    private long lastBuffer;
    public bool Interrupted => disposed || reset || asio.Capabilities.SampleRate != Rate ||
        Environment.TickCount64 - Volatile.Read(ref lastBuffer) > 2500;

    // Some drivers update their control panel without sending an ASIO reset.
    // Query on the owning STA, never on the audio callback. A preferred block
    // size is not necessarily the block size requested by this host.
    private readonly record struct BufferSpec(int Min,int Max,int Preferred,int Step);
    private BufferSpec reported;
    private long checkAt;

    private BufferSpec ReadBufferSpec()
    {
        asio.Driver.GetBufferSize(out int min,out int max,out int preferred,out int step);
        return new(min,max,preferred,step);
    }

    internal bool NeedsReconnect(long now)
    {
        if (Interrupted) return true;
        if (now<checkAt) return false;
        checkAt=now+1000;
        try
        {
            if (asio.Driver.GetSampleRate()!=Rate || ReadBufferSpec()!=reported) return true;
            asio.Driver.GetChannels(out int ins,out int outs);
            return ins!=Inputs.Length || outs!=Outputs.Length;
        }
        catch
        {
            // Some drivers reject queries during streaming. The reset callback
            // and audio watchdog stay active without cycling a healthy stream.
            return Interrupted;
        }
    }

    public int[] Rates { get; }
    public int[] Sizes { get; }

    internal static int[] BufferChoices(int min, int max, int preferred, int step)
    {
        var sizes = new SortedSet<int> { preferred };
        max = Math.Min(max, 16384);
        if (step == -1)
        {
            for (int n = 1; n <= max; n *= 2)
                if (n >= min) sizes.Add(n);
        }
        else if (step > 0 && min > 0)
        {
            for (long n = min; n <= max; n += step) sizes.Add((int)n);
        }
        return sizes.ToArray();
    }

    private static int[] SupportedRates(AsioDriverExt asio)
    {
        int[] candidates = [8000,11025,12000,16000,22050,24000,32000,44100,48000,64000,88200,96000,
            128000,176400,192000,352800,384000];
        var rates = new SortedSet<int> { (int)Math.Round(asio.Capabilities.SampleRate) };
        foreach (var rate in candidates)
        {
            try { if (asio.IsSampleRateSupported(rate)) rates.Add(rate); }
            catch (Exception) { /* Some drivers report unsupported rates as errors. */ }
        }
        return rates.ToArray();
    }

    public Session(string name, int? rate = null, int? frames = null, bool panel = false)
    {
        Name = name;
        if (panel)
        {
            var settings = OpenDriver(name);
            try
            {
                if (!settings.Init(IntPtr.Zero)) throw new InvalidOperationException(settings.GetErrorMessage());
                settings.ControlPanel();
            }
            finally { settings.ReleaseComAsioDriver(); }
        }
        var driver = OpenDriver(name);
        try
        {
            asio = new(driver);
            if (rate.HasValue && rate != asio.Capabilities.SampleRate)
                asio.SetSampleRate(rate.Value);
            var caps = asio.Capabilities;
            Rate = caps.SampleRate;
            if (!(Rate >= 8000 && Rate <= 384000)) throw new InvalidOperationException("请检查驱动采样率");
            if (rate.HasValue && Rate != rate) throw new InvalidOperationException("驱动未接受所选采样率");
            Rates = SupportedRates(asio);
            reported = new(caps.BufferMinSize,caps.BufferMaxSize,caps.BufferPreferredSize,caps.BufferGranularity);
            Sizes = BufferChoices(caps.BufferMinSize,caps.BufferMaxSize,caps.BufferPreferredSize,caps.BufferGranularity);
            // AsioDriverExt uses this instance's preferred size in createBuffers.
            if (frames.HasValue && Sizes.Contains(frames.Value)) caps.BufferPreferredSize = frames.Value;
            Inputs = caps.InputChannelInfos.Select((c,i) => $"{i + 1:00}    {c.name}").ToArray();
            Outputs = caps.OutputChannelInfos.Select((c,i) => $"{i + 1:00}    {c.name}").ToArray();
            var inputs = caps.InputChannelInfos.Select(c => c.type).ToArray();
            var outputs = caps.OutputChannelInfos.Select(c => c.type).ToArray();
            foreach (var t in inputs.Concat(outputs)) Pcm.Bytes(t);
            if (inputs.Length + outputs.Length == 0) throw new InvalidOperationException("没有可用通道");
            Frames = asio.CreateBuffers(outputs.Length, inputs.Length, false);
            if (Frames < 1 || Frames > 16384) throw new InvalidOperationException("请调整驱动缓冲区大小");
            path = new(Rate, Frames, inputs, outputs);
            Recorder = new(name,(int)Math.Round(Rate),Frames,Inputs,inputs);
            asio.FillBufferCallback = Process;
            lastBuffer = Environment.TickCount64;
            asio.ResetRequestCallback = () => reset = true;
            asio.Start();
            checkAt=Environment.TickCount64+1000;
            try { reported=ReadBufferSpec(); }
            catch { /* Keep the capabilities reported at initialization. */ }
        }
        catch (Exception ex)
        {
            if (asio != null) asio.ReleaseDriver();
            else driver.ReleaseComAsioDriver();
            if (name == VoltName && ex.Message.Contains("KS open",StringComparison.OrdinalIgnoreCase))
                throw new InvalidOperationException("Volt 无法开流。请先让 REAPER 等软件释放设备，再重新选择驱动。"+ex.Message, ex);
            throw;
        }
    }

    private void Process(nint[] ins, nint[] outs)
    {
        Volatile.Write(ref lastBuffer, Environment.TickCount64);
        bool ready = !disposed && !reset && asio.Capabilities.SampleRate == Rate;
        path.Process(ins, outs, ready ? Input : null, ready ? Output : null, ready ? Recorder.Active : null, ready ? Test : null);
    }

    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        Test = null;
        Recorder.Active?.Stop();
        Recorder.Active = null;
        try { asio.Stop(); }
        finally { asio.ReleaseDriver(); }
    }
}
