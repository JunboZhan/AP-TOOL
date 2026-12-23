using System.IO;
using APTool;
using NAudio.Wave.Asio;

partial class Verify
{
    static unsafe void CheckRawCsv()
    {
        AsioSampleType[] formats=[AsioSampleType.Int16LSB,AsioSampleType.Int24LSB,AsioSampleType.Int32LSB,
            AsioSampleType.Float32LSB,AsioSampleType.Float64LSB];
        var input=new RecordingInput("Mixed",48000,3,["a","b","c","d","e"],formats);
        using var rec=new Recording(input,[4,3,2,1,0]);
        short* s16=stackalloc short[]{short.MinValue,-1,7};
        byte* s24=stackalloc byte[]{0,0,128, 255,255,255, 1,0,0};
        int* s32=stackalloc int[]{int.MaxValue,-2147483647,0x12345679};
        float* f32=stackalloc float[]{.5f,-.125f,0f};
        double* f64=stackalloc double[]{1.0000000000000002,-.25,0d};
        rec.Push([(nint)s16,(nint)s24,(nint)s32,(nint)f32,(nint)f64]);
        rec.Stop();
        Check(rec.Finished.Wait(3000) && rec.Frames==3 && rec.Bytes==63,"native stride");
        string file=Path.Combine(Path.GetTempPath(),Guid.NewGuid()+".csv");
        try
        {
            rec.Save(file,RecordingFormat.DecimalCsv);
            var lines=File.ReadAllLines(file);
            Check(lines[0]=="Sample,Time_s,CH1_Int16,CH2_Int24,CH3_Int32,CH4_Float32,CH5_Float64","CSV header");
            Check(lines[1]=="0,0.000000000000,-32768,-8388608,2147483647,0.5,1.0000000000000002",lines[1]);
            Check(lines[2]=="1,0.000020833333,-1,-1,-2147483647,-0.125,-0.25",lines[2]);
            using var decimalData=Recording.Import(file);
            rec.Save(file,RecordingFormat.HexCsv);
            lines=File.ReadAllLines(file);
            Check(lines[1].EndsWith(",0x8000,0x800000,0x7FFFFFFF,0x3F000000,0x3FF0000000000001"),lines[1]);
            Check(lines[2].EndsWith(",0xFFFF,0xFFFFFF,0x80000001,0xBE000000,0xBFD0000000000000"),lines[2]);
            Check(lines[3].EndsWith(",0x0007,0x000001,0x12345679,0x00000000,0x0000000000000000"),lines[3]);
            using var hexData=Recording.Import(file);
            foreach (var loaded in new[]{decimalData,hexData})
            {
                Check(loaded.Imported && loaded.Rate==48000 && loaded.Frames==3,"CSV timing");
                loaded.Save(file,RecordingFormat.HexCsv);
                Check(File.ReadAllLines(file).SequenceEqual(lines),"CSV preserves all raw bits");
            }
            try { rec.Save(file,RecordingFormat.DecimalCsv,new CancellationToken(true)); Check(false,"expected cancellation"); }
            catch (OperationCanceledException) {}
            Check(File.ReadAllLines(file).SequenceEqual(lines),"cancel preserves destination");
            var samples=new float[15];
            rec.Read(0,samples);
            Check(samples[0]==-1 && samples[1]==-1 && samples[2]==1 && samples[3]==.5 && samples[4]==1 &&
                samples[6]==-1/8388608f && samples[11]==1/8388608f,"native to normalized");
        }
        finally { File.Delete(file); }
        Console.WriteLine("Mixed native ASIO integer and float decimal/hex CSV, precision and cancellation PASS");
    }
}
