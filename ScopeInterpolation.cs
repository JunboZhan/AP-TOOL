using System.Numerics;

namespace APTool;

// Reconstruct the captured signal, including harmonics and relative channel phase.
// The caller keeps real samples either side of the entire pan range.
internal static class ScopeInterpolation
{
    private const int Radius = 128, Taps = 2*Radius, Phases = 512;
    internal const int Padding = Radius+2; // fractional trigger and odd-sized spans
    private static readonly double[][] Kernel = MakeKernel();

    private static double[][] MakeKernel()
    {
        var table = new double[Phases+1][];
        for (int p=0; p<=Phases; p++)
        {
            double[] row = table[p] = new double[Taps];
            double sum = 0;
            for (int j=0; j<Taps; j++)
            {
                double t = j+1-Radius-(double)p/Phases;
                double u = Math.PI*t/Radius;
                double window = .35875+.48829*Math.Cos(u)+.14128*Math.Cos(2*u)+.01168*Math.Cos(3*u);
                double sinc = t == 0 ? 1 : Math.Sin(Math.PI*t)/(Math.PI*t);
                sum += row[j] = sinc*window;
            }
            for (int j=0; j<Taps; j++) row[j] /= sum;
        }
        return table;
    }

    public static double At(double[] data,double position)
    {
        int index = (int)position;
        double phase = (position-index)*Phases;
        if (phase == 0) return data[index];
        int p = (int)phase;
        var a = Kernel[p];
        var b = Kernel[p+1];
        var lo = Vector<double>.Zero;
        var hi = Vector<double>.Zero;
        int first = index+1-Radius;
        for (int j=0; j<Taps; j+=Vector<double>.Count)
        {
            var x = new Vector<double>(data,first+j);
            lo += x*new Vector<double>(a,j);
            hi += x*new Vector<double>(b,j);
        }
        return Vector.Sum(lo+(hi-lo)*(phase-p));
    }

    // Refine the crossing inside the bracket, even at a few samples per period.
    public static double RisingEdge(double[] data,int right)
    {
        if (data[right] == 0) return right;
        double low = right-1, high = right;
        for (int i=0; i<21; i++)
        {
            double mid = (low+high)*.5;
            if (At(data,mid)<0) low = mid;
            else high = mid;
        }
        return (low+high)*.5;
    }
}
