using System.Buffers.Binary;
using System.Globalization;
using System.IO;
using NAudio.Wave.Asio;

namespace APTool;

// Offset is in bytes in one interleaved frame. Drivers may report a different
// native width for each channel. Only the display and WAV conversion normalize it.
internal readonly struct RawChannel(AsioSampleType type, int offset)
{
    public int Offset => offset;
    public int Width { get; } = Pcm.Bytes(type);
    public string Label => Pcm.Label(type);

    public bool TryParse(ReadOnlySpan<char> text,Span<byte> destination,bool hex)
    {
        var culture=CultureInfo.InvariantCulture;
        if (hex)
        {
            if (text.Length!=2+Width*2 || !text.StartsWith("0x",StringComparison.OrdinalIgnoreCase) ||
                !ulong.TryParse(text[2..],NumberStyles.AllowHexSpecifier,culture,out ulong bits)) return false;
            for (int j=0;j<Width;j++) destination[j]=(byte)(bits>>(8*j));
        }
        else if (type==AsioSampleType.Float32LSB)
        {
            if (!float.TryParse(text,NumberStyles.Float,culture,out var v)) return false;
            BinaryPrimitives.WriteSingleLittleEndian(destination,v);
        }
        else if (type==AsioSampleType.Float64LSB)
        {
            if (!double.TryParse(text,NumberStyles.Float,culture,out var v)) return false;
            BinaryPrimitives.WriteDoubleLittleEndian(destination,v);
        }
        else
        {
            long bound=1L<<(8*Width-1);
            if (!int.TryParse(text,NumberStyles.Integer,culture,out int value) || value < -bound || value>=bound)
                return false;
            for (int j=0;j<Width;j++) destination[j]=(byte)(value>>(8*j));
        }
        return true;
    }

    private int Integer(ReadOnlySpan<byte> sample) => type switch
    {
        AsioSampleType.Int16LSB => BinaryPrimitives.ReadInt16LittleEndian(sample),
        AsioSampleType.Int24LSB => sample[0] | sample[1]<<8 | (sbyte)sample[2]<<16,
        _ => BinaryPrimitives.ReadInt32LittleEndian(sample)
    };

    public float Normalized(ReadOnlySpan<byte> sample)
    {
        float x = type switch
        {
            AsioSampleType.Float32LSB => BinaryPrimitives.ReadSingleLittleEndian(sample),
            AsioSampleType.Float64LSB => (float)BinaryPrimitives.ReadDoubleLittleEndian(sample),
            _ => (float)(Integer(sample)/(double)(1L<<(8*Width-1)))
        };
        return float.IsFinite(x) ? x : 0;
    }

    public void WriteValue(TextWriter writer, ReadOnlySpan<byte> sample, bool hex)
    {
        Span<char> text = stackalloc char[32];
        int length;
        if (hex)
        {
            const string digits = "0123456789ABCDEF";
            text[0]='0';
            text[1]='x';
            length=2;
            for (int i=Width-1;i>=0;i--)
            {
                text[length++]=digits[sample[i]>>4];
                text[length++]=digits[sample[i]&15];
            }
        }
        else if (type==AsioSampleType.Float32LSB)
            BinaryPrimitives.ReadSingleLittleEndian(sample).TryFormat(text,out length,"R",CultureInfo.InvariantCulture);
        else if (type==AsioSampleType.Float64LSB)
            BinaryPrimitives.ReadDoubleLittleEndian(sample).TryFormat(text,out length,"R",CultureInfo.InvariantCulture);
        else
            Integer(sample).TryFormat(text,out length,provider:CultureInfo.InvariantCulture);
        writer.Write(text[..length]);
    }
}
