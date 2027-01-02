// A folder whose files can be "online only", like in OneDrive with Files On-Demand. It uses the
// part of Windows that OneDrive uses too (cldapi.dll), but the "cloud" is only this program.
// For test-folders.ps1. C# 5, because Windows PowerShell can't compile anything newer.
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

public static class CloudFolder {
    const uint ReadWrite = 0xC0000000, WriteAttributes = 0x100, BackupSemantics = 0x02000000, OpenReparsePoint = 0x00200000;
    const int OnlineOnly = 0x00400000; // FILE_ATTRIBUTE_RECALL_ON_DATA_ACCESS
    const int InSync = 1, Dehydrate = 2, NoNetwork = unchecked((int) 0xC000CF11);

    [StructLayout(LayoutKind.Sequential)] struct Registration {
        public int Size;
        [MarshalAs(UnmanagedType.LPWStr)] public string Name;
        [MarshalAs(UnmanagedType.LPWStr)] public string Version;
        public IntPtr RootId; public int RootIdLength;
        public IntPtr FileId; public int FileIdLength;
        public Guid Id;
    }
    [StructLayout(LayoutKind.Sequential)] struct Policies {
        public int Size; public short Hydration, HydrationMore, Population, PopulationMore; public int Sync, HardLinks, Placeholders;
    }
    delegate void Callback(IntPtr info, IntPtr parameters);
    [StructLayout(LayoutKind.Sequential)] struct Entry { public int Type; public IntPtr Callback; }
    [StructLayout(LayoutKind.Sequential)] struct Info {
        public int Size; public long Connection; public IntPtr Context, VolumeGuid, VolumeName; public int Serial; public long RootFile;
        public IntPtr RootId; public int RootIdLength; public long File, FileSize; public IntPtr FileId; public int FileIdLength;
        public IntPtr Path; public long Transfer; public byte Priority; public IntPtr Vector, Process; public long Request;
    }
    [StructLayout(LayoutKind.Sequential)] struct Operation { public int Size, Type; public long Connection, Transfer; public IntPtr Vector, Status; public long Request; }
    [StructLayout(LayoutKind.Sequential)] struct Data { public int Size; public int Pad, Flags, Status; public IntPtr Buffer; public long Offset, Length; }

    [DllImport("cldapi.dll", CharSet = CharSet.Unicode)] static extern int CfRegisterSyncRoot(string path, ref Registration registration, ref Policies policies, int flags);
    [DllImport("cldapi.dll", CharSet = CharSet.Unicode)] static extern int CfUnregisterSyncRoot(string path);
    [DllImport("cldapi.dll", CharSet = CharSet.Unicode)] static extern int CfConnectSyncRoot(string path, Entry[] table, IntPtr context, int flags, out long key);
    [DllImport("cldapi.dll")] static extern int CfDisconnectSyncRoot(long key);
    [DllImport("cldapi.dll")] static extern int CfExecute(ref Operation operation, ref Data data);
    [DllImport("cldapi.dll")] static extern int CfConvertToPlaceholder(SafeFileHandle file, byte[] id, int length, int flags, IntPtr usn, IntPtr overlapped);
    [DllImport("cldapi.dll")] static extern int CfSetInSyncState(SafeFileHandle file, int state, int flags, IntPtr usn);
    [DllImport("cldapi.dll")] static extern int CfDehydratePlaceholder(SafeFileHandle file, long start, long length, int flags, IntPtr overlapped);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern SafeFileHandle CreateFileW(string path, uint access, int share, IntPtr security, int how, uint flags, IntPtr template);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern int GetFileAttributesW(string path);

    static readonly Dictionary<string, byte[]> Cloud = new Dictionary<string, byte[]>();
    static readonly List<string> Asked = new List<string>();
    static readonly Callback Fetch = Give; // a field, so that it is never collected
    static string root;
    static long key;
    static bool connected;
    public static bool NoInternet;

    static void Check(int result, string what) { if (result < 0) throw new Win32Exception(result, what + ": 0x" + result.ToString("X8") + " " + new Win32Exception(result & 0xFFFF).Message); }

    public static void Start(string folder) {
        root = folder;
        var registration = new Registration { Name = "mywc test", Version = "1", Id = new Guid("5a1b6c1e-6a0c-4a55-9d0f-6d7977632031") };
        registration.Size = Marshal.SizeOf(registration);
        // As OneDrive: whole files, and every folder is complete. Files with more than one name are allowed.
        var policies = new Policies { Hydration = 2, Population = 3, HardLinks = 0 };
        policies.Size = Marshal.SizeOf(policies);
        Check(CfRegisterSyncRoot(root, ref registration, ref policies, 0), "CfRegisterSyncRoot");
        Connect();
    }
    public static void Connect() {
        var table = new[] { new Entry { Type = 0, Callback = Marshal.GetFunctionPointerForDelegate(Fetch) }, new Entry { Type = -1 } };
        Check(CfConnectSyncRoot(root, table, IntPtr.Zero, 0, out key), "CfConnectSyncRoot");
        connected = true;
    }
    public static void Disconnect() { if (connected) Check(CfDisconnectSyncRoot(key), "CfDisconnectSyncRoot"); connected = false; }
    public static void Stop() { Disconnect(); Check(CfUnregisterSyncRoot(root), "CfUnregisterSyncRoot"); }

    // Somebody reads a file that is only in the cloud.
    static void Give(IntPtr at, IntPtr parameters) {
        var info = (Info) Marshal.PtrToStructure(at, typeof(Info));
        var id = Marshal.PtrToStringUni(info.FileId, info.FileIdLength / 2);
        lock (Asked) Asked.Add(id);
        var operation = new Operation { Type = 0, Connection = info.Connection, Transfer = info.Transfer, Request = info.Request };
        operation.Size = Marshal.SizeOf(operation);
        byte[] bytes; lock (Cloud) Cloud.TryGetValue(id, out bytes);
        var data = new Data { Length = info.FileSize }; data.Size = Marshal.SizeOf(data);
        if (NoInternet || bytes == null) { data.Status = NoNetwork; CfExecute(ref operation, ref data); return; }
        var pin = GCHandle.Alloc(bytes, GCHandleType.Pinned);
        try { data.Buffer = pin.AddrOfPinnedObject(); data.Length = bytes.Length; CfExecute(ref operation, ref data); } finally { pin.Free(); }
    }

    // The files that were fetched since the last call.
    public static string[] Fetched() { lock (Asked) { var all = Asked.ToArray(); Asked.Clear(); return all; } }
    public static bool IsOnlineOnly(string path) { var a = GetFileAttributesW(path); return a != -1 && (a & OnlineOnly) != 0; }

    // Puts the contents back on this PC, as if nobody had taken them away.
    public static void Keep(string path) {
        if (!IsOnlineOnly(path)) return;
        bool before = NoInternet;
        NoInternet = false;
        try { File.ReadAllBytes(path); } finally { NoInternet = before; }
        Fetched();
    }

    // What OneDrive does after an upload, and with online: what "Free up space" does.
    public static void Upload(string path, bool online) {
        bool folder = Directory.Exists(path);
        var id = path.Substring(root.Length + 1);
        if (!folder && !IsOnlineOnly(path)) lock (Cloud) Cloud[id] = File.ReadAllBytes(path);
        using (var file = CreateFileW(path, folder ? WriteAttributes | 2 : ReadWrite, folder ? 7 : 0, IntPtr.Zero, 3, BackupSemantics | OpenReparsePoint, IntPtr.Zero)) {
            if (file.IsInvalid) throw new Win32Exception(Marshal.GetLastWin32Error(), path + ": " + new Win32Exception().Message);
            var name = System.Text.Encoding.Unicode.GetBytes(id);
            bool empty = !folder && new FileInfo(path).Length == 0;
            int result = CfConvertToPlaceholder(file, name, name.Length, InSync | (online && !folder && !empty ? Dehydrate : 0), IntPtr.Zero, IntPtr.Zero);
            if (result >= 0) return;
            // It is one already.
            Check(CfSetInSyncState(file, 1, 0, IntPtr.Zero), "CfSetInSyncState " + id);
            if (online && !folder && !empty && !IsOnlineOnly(path)) Check(CfDehydratePlaceholder(file, 0, -1, 0, IntPtr.Zero), "CfDehydratePlaceholder " + id);
        }
    }
    // The whole folder. Returns how many files are online only then.
    public static int UploadAll(string folder, bool online) {
        int count = 0;
        foreach (var d in Directory.GetDirectories(folder, "*", SearchOption.AllDirectories)) Upload(d, false);
        foreach (var f in Directory.GetFiles(folder, "*", SearchOption.AllDirectories)) { Upload(f, online); if (IsOnlineOnly(f)) count++; }
        return count;
    }
}
