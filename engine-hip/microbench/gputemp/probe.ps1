Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class Kmt {
  [StructLayout(LayoutKind.Sequential)] public struct LUID { public uint Low; public int High; }
  [StructLayout(LayoutKind.Sequential)] public struct ADAPTER_INFO { public uint hAdapter; public LUID Luid; public uint NumOfSources; public int bPrecisePresentRegionsPreferred; }
  [StructLayout(LayoutKind.Sequential)] public struct ENUM2 { public uint NumAdapters; public IntPtr pAdapters; }
  [StructLayout(LayoutKind.Sequential)] public struct QUERY { public uint hAdapter; public int Type; public IntPtr pData; public uint Size; }
  [StructLayout(LayoutKind.Sequential)] public struct PERF { public uint PhysIdx; public ulong MemFreq, MaxMemFreq, MaxMemFreqOC, MemBw, PcieBw; public uint FanRPM, Power, Temperature; public byte PowerStateOverride; }
  [DllImport("gdi32.dll")] public static extern int D3DKMTEnumAdapters2(ref ENUM2 e);
  [DllImport("gdi32.dll")] public static extern int D3DKMTQueryAdapterInfo(ref QUERY q);
  [DllImport("gdi32.dll")] public static extern int D3DKMTCloseAdapter(ref uint h);
  public static string Run() {
    var sb = new System.Text.StringBuilder();
    var e = new ENUM2();
    int st = D3DKMTEnumAdapters2(ref e); sb.AppendLine("enum1 st=" + st + " n=" + e.NumAdapters + " sizeof(PERF)=" + Marshal.SizeOf(typeof(PERF)));
    int isz = Marshal.SizeOf(typeof(ADAPTER_INFO));
    e.pAdapters = Marshal.AllocHGlobal(isz * (int)e.NumAdapters);
    st = D3DKMTEnumAdapters2(ref e);
    for (int i = 0; i < e.NumAdapters; i++) {
      var a = (ADAPTER_INFO)Marshal.PtrToStructure(e.pAdapters + i * isz, typeof(ADAPTER_INFO));
      IntPtr reg = Marshal.AllocHGlobal(4 * 260 * 2);
      var q = new QUERY { hAdapter = a.hAdapter, Type = 8, pData = reg, Size = 4 * 260 * 2 };
      int r1 = D3DKMTQueryAdapterInfo(ref q);
      string name = r1 == 0 ? Marshal.PtrToStringUni(reg) : "?";
      Marshal.FreeHGlobal(reg);
      IntPtr pp = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(PERF)));
      var pz = new PERF(); Marshal.StructureToPtr(pz, pp, false);
      q = new QUERY { hAdapter = a.hAdapter, Type = 62, pData = pp, Size = (uint)Marshal.SizeOf(typeof(PERF)) };
      int r2 = D3DKMTQueryAdapterInfo(ref q);
      var pf = (PERF)Marshal.PtrToStructure(pp, typeof(PERF));
      Marshal.FreeHGlobal(pp);
      sb.AppendLine(string.Format("luid 0x{0:x8}_0x{1:x8} name='{2}' perf st=0x{3:x} temp={4} fan={5} power={6} memfreq={7}",
        a.Luid.High, a.Luid.Low, name, r2, pf.Temperature, pf.FanRPM, pf.Power, pf.MemFreq));
      uint h = a.hAdapter; D3DKMTCloseAdapter(ref h);
    }
    return sb.ToString();
  }
}
'@
[Kmt]::Run()
