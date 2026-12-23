using NAudio.Wave;
using System.IO;

namespace APTool;

// Decode off the audio thread. Page boundaries are aligned to complete sample frames.
public sealed class Clip
{
    private const int PageFrames = 16384;
    private readonly List<float[]> pages = [];
    public int Channels { get; }
    public int Rate { get; }
    public int Frames { get; private set; }
    public string Name { get; }

    public static Clip Load(string path)
    {
        using WaveStream stream = Path.GetExtension(path).ToLowerInvariant() switch
        {
            ".wav" => new WaveFileReader(path),
            ".aif" or ".aiff" => new AiffFileReader(path),
            _ => new MediaFoundationReader(path, new MediaFoundationReader.MediaFoundationReaderSettings { RequestFloatOutput = true })
        };
        return new Clip(Path.GetFileName(path), stream.ToSampleProvider());
    }

    private Clip(string name, ISampleProvider source)
    {
        Name = name;
        Channels = source.WaveFormat.Channels;
        Rate = source.WaveFormat.SampleRate;
        if (Channels is < 1 or > 64 || Rate <= 0) throw new InvalidDataException("不支持该音频格式");
        while (true)
        {
            var page = new float[PageFrames * Channels];
            int count = 0;
            while (count < page.Length)
            {
                int read = source.Read(page, count, page.Length - count);
                if (read == 0) break;
                count += read;
            }
            if (count < Channels) break;
            if ((long)(Frames + count / Channels) * Channels > 134217728)
                throw new InvalidDataException("文件解码后超过 512 MiB，请选择较短的音频。");
            for (int i = 0; i < count; i++)
                if (!float.IsFinite(page[i])) page[i] = 0;
            pages.Add(page);
            Frames += count / Channels;
            if (count < page.Length) break;
        }
        if (Frames == 0) throw new InvalidDataException("音频文件为空");
    }

    private double At(int frame, int ch) => pages[frame / PageFrames][frame % PageFrames * Channels + ch];

    public double Sample(double position, int channel)
    {
        int i = (int)position;
        double a = At(i,channel);
        if (position == i) return a;
        return a + (At(i+1 == Frames ? 0 : i+1,channel) - a) * (position-i);
    }
}
