using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
using System.Text;
using IDataObject = System.Runtime.InteropServices.ComTypes.IDataObject;

namespace Folio.App;

/// <summary>
/// A drag of the list's items or files to other programs, run through OLE directly (not WinForms' DoDragDrop) so that Word
/// under the pointer can be told apart: over Word the drag offers no file or text (Word would embed the paper or paste its
/// path) and, once let go on Word, the dragged items are cited at Word's cursor instead.
/// </summary>
public static class OleFileDrag
{
    const int CF_HDROP = 15, CF_UNICODETEXT = 13;
    const int DVASPECT_CONTENT = 1;
    const int S_OK = 0, S_FALSE = 1;
    const int DATA_S_SAMEFORMATETC = 0x00040130;
    const int DRAGDROP_S_DROP = 0x00040100, DRAGDROP_S_CANCEL = 0x00040101, DRAGDROP_S_USEDEFAULTCURSORS = 0x00040102;
    const int DV_E_FORMATETC = unchecked((int)0x80040064);
    const int OLE_E_ADVISENOTSUPPORTED = unchecked((int)0x80040003);
    const int E_NOTIMPL = unchecked((int)0x80004001);
    const uint GMEM_MOVEABLE = 0x0002, GMEM_ZEROINIT = 0x0040;
    const uint MK_LBUTTON = 1;
    const uint DROPEFFECT_COPY = 1, DROPEFFECT_LINK = 4;

    static readonly int PreferredDropEffect = RegisterClipboardFormat("Preferred DropEffect");
    static readonly int FolioItemsFormat = RegisterClipboardFormat("FolioItems");

    static bool _overWord, _dropRequested;

    /// <summary>Runs the drag to its end; true when it was let go on a Word window.</summary>
    public static bool Run(IReadOnlyList<string> paths, string? text)
    {
        _overWord = false;
        _dropRequested = false;
        var data = new DragDataObject(paths, text ?? "");
        var source = new DragSource();
        int hr = DoDragDrop(data, source, DROPEFFECT_COPY | DROPEFFECT_LINK, out _);
        return hr == S_OK && _overWord && _dropRequested;
    }

    internal static void NotePointer() => _overWord = IsWordUnderCursor();
    internal static void NoteDrop() { _overWord = IsWordUnderCursor(); _dropRequested = true; }

    /// <summary>Word's window (its frame or its document area) under the pointer, wherever the pointer is right now.</summary>
    internal static bool IsWordUnderCursor()
    {
        if (!GetCursorPos(out var point)) return false;
        var hwnd = WindowFromPoint(point);
        for (int depth = 0; depth < 6 && hwnd != IntPtr.Zero; depth++)
        {
            var name = ClassName(hwnd);
            if (name is "_WwG" or "OpusApp") return true;
            hwnd = GetParent(hwnd);
        }
        return false;
    }

    static string ClassName(IntPtr hwnd)
    {
        var buffer = new StringBuilder(128);
        return GetClassName(hwnd, buffer, buffer.Capacity) > 0 ? buffer.ToString() : "";
    }

    static FORMATETC Etc(int format) => new()
    {
        cfFormat = (short)format, ptd = IntPtr.Zero, dwAspect = (DVASPECT)DVASPECT_CONTENT, lindex = -1, tymed = TYMED.TYMED_HGLOBAL,
    };

    internal static byte[] BuildDropFiles(IReadOnlyList<string> paths)
    {
        // DROPFILES: pFiles offset (20), pt, fNC, fWide, then the wide, double-NUL-ended path list.
        var list = new StringBuilder();
        foreach (var path in paths) list.Append(path).Append('\0');
        list.Append('\0');
        var text = Encoding.Unicode.GetBytes(list.ToString());
        var bytes = new byte[20 + text.Length];
        BitConverter.GetBytes(20).CopyTo(bytes, 0);
        BitConverter.GetBytes(1).CopyTo(bytes, 16);
        text.CopyTo(bytes, 20);
        return bytes;
    }

    internal static STGMEDIUM Medium(byte[] bytes)
    {
        IntPtr global = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, (UIntPtr)(uint)bytes.Length);
        if (global == IntPtr.Zero) throw new OutOfMemoryException();
        Marshal.Copy(bytes, 0, global, bytes.Length);
        return new STGMEDIUM { tymed = TYMED.TYMED_HGLOBAL, unionmember = global, pUnkForRelease = null };
    }

    [DllImport("ole32.dll")]
    static extern int DoDragDrop([MarshalAs(UnmanagedType.Interface)] IDataObject dataObject,
                                 [MarshalAs(UnmanagedType.Interface)] IDropSource dropSource, uint okEffects, out uint effect);

    [DllImport("user32.dll")] static extern bool GetCursorPos(out POINT point);
    [DllImport("user32.dll")] static extern IntPtr WindowFromPoint(POINT point);
    [DllImport("user32.dll")] static extern IntPtr GetParent(IntPtr hwnd);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr hwnd, StringBuilder name, int count);
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr GlobalAlloc(uint flags, UIntPtr bytes);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] internal static extern int RegisterClipboardFormat(string name);

    [StructLayout(LayoutKind.Sequential)]
    struct POINT { public int X, Y; }
}

[ComImport, Guid("00000121-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IDropSource
{
    [PreserveSig] int QueryContinueDrag(int escapePressed, uint keyState);
    [PreserveSig] int GiveFeedback(uint effect);
}

/// <summary>The data offered by a drag (files, text and a Folio-only tag). Over Word the files and text are withheld.</summary>
[ComVisible(true)]
public sealed class DragDataObject : IDataObject
{
    const int CF_HDROP = 15, CF_UNICODETEXT = 13, DVASPECT_CONTENT = 1;
    const int S_OK = 0;
    const int DATA_S_SAMEFORMATETC = 0x00040130;
    const int DV_E_FORMATETC = unchecked((int)0x80040064);
    const int OLE_E_ADVISENOTSUPPORTED = unchecked((int)0x80040003);
    const int E_NOTIMPL = unchecked((int)0x80004001);
    const uint DROPEFFECT_COPY = 1;

    static readonly int PreferredDropEffect = OleFileDrag.RegisterClipboardFormat("Preferred DropEffect");
    static readonly int FolioItemsFormat = OleFileDrag.RegisterClipboardFormat("FolioItems");

    readonly IReadOnlyList<string> _paths;
    readonly string _text;

    public DragDataObject(IReadOnlyList<string> paths, string text) { _paths = paths; _text = text; }

    /// <summary>Checked at the moment OLE asks: Word is the target being hovered or dropped on.</summary>
    static bool OverWord => OleFileDrag.IsWordUnderCursor();

    public void GetData(ref FORMATETC formatetc, out STGMEDIUM medium)
    {
        int cf = formatetc.cfFormat;
        if (cf == CF_HDROP && _paths.Count > 0 && !OverWord) { medium = OleFileDrag.Medium(OleFileDrag.BuildDropFiles(_paths)); return; }
        if (cf == CF_UNICODETEXT && _paths.Count == 0 && _text.Length > 0 && !OverWord) { medium = OleFileDrag.Medium(Encoding.Unicode.GetBytes(_text + "\0")); return; }
        if (cf == PreferredDropEffect) { medium = OleFileDrag.Medium(BitConverter.GetBytes((int)DROPEFFECT_COPY)); return; }
        if (cf == FolioItemsFormat && _paths.Count > 0) { medium = OleFileDrag.Medium(Encoding.UTF8.GetBytes("folio")); return; }
        medium = default;
        throw new COMException("Unsupported format", DV_E_FORMATETC);
    }

    public void GetDataHere(ref FORMATETC formatetc, ref STGMEDIUM medium) => throw new COMException("Unsupported format", DV_E_FORMATETC);

    public int QueryGetData(ref FORMATETC formatetc)
    {
        int cf = formatetc.cfFormat;
        if (cf == CF_HDROP) return _paths.Count > 0 && !OverWord ? S_OK : DV_E_FORMATETC;
        if (cf == CF_UNICODETEXT) return _paths.Count == 0 && _text.Length > 0 && !OverWord ? S_OK : DV_E_FORMATETC;
        if (cf == PreferredDropEffect) return S_OK;
        if (cf == FolioItemsFormat && _paths.Count > 0) return S_OK;
        return DV_E_FORMATETC;
    }

    public int GetCanonicalFormatEtc(ref FORMATETC formatIn, out FORMATETC formatOut)
    {
        formatOut = formatIn;
        formatOut.ptd = IntPtr.Zero;
        return DATA_S_SAMEFORMATETC;
    }

    public void SetData(ref FORMATETC formatIn, ref STGMEDIUM medium, bool release) => throw new COMException("Read-only data", E_NOTIMPL);

    public IEnumFORMATETC EnumFormatEtc(DATADIR dwDirection)
    {
        if (dwDirection != DATADIR.DATADIR_GET) throw new COMException("Unsupported direction", E_NOTIMPL);
        var formats = new List<FORMATETC> { Etc(PreferredDropEffect) };
        if (_paths.Count > 0) { formats.Add(Etc(CF_HDROP)); formats.Add(Etc(FolioItemsFormat)); }
        if (_paths.Count == 0 && _text.Length > 0) formats.Add(Etc(CF_UNICODETEXT));
        return new DragFormatEnumerator([.. formats]);
    }

    public int DAdvise(ref FORMATETC formatetc, ADVF advf, IAdviseSink adviseSink, out int connection)
    {
        connection = 0;
        return OLE_E_ADVISENOTSUPPORTED;
    }

    public void DUnadvise(int connection) => throw new COMException("No connection", OLE_E_ADVISENOTSUPPORTED);

    public int EnumDAdvise(out IEnumSTATDATA enumAdvise)
    {
        enumAdvise = null!;
        return OLE_E_ADVISENOTSUPPORTED;
    }

    static FORMATETC Etc(int format) => new()
    {
        cfFormat = (short)format, ptd = IntPtr.Zero, dwAspect = (DVASPECT)DVASPECT_CONTENT, lindex = -1, tymed = TYMED.TYMED_HGLOBAL,
    };
}

/// <summary>Lists a DragDataObject's formats to OLE.</summary>
[ComVisible(true)]
public sealed class DragFormatEnumerator : IEnumFORMATETC
{
    readonly FORMATETC[] _formats;
    int _index;

    public DragFormatEnumerator(FORMATETC[] formats) { _formats = formats; }

    public int Next(int celt, FORMATETC[] rgelt, int[] pceltFetched)
    {
        int count = Math.Min(celt, _formats.Length - _index);
        for (int i = 0; i < count; i++) rgelt[i] = _formats[_index + i];
        _index += count;
        if (pceltFetched is { Length: > 0 }) pceltFetched[0] = count;
        return count == celt ? 0 : 1;
    }

    public int Skip(int celt)
    {
        _index = Math.Min(_formats.Length, _index + celt);
        return 0;
    }

    public int Reset() { _index = 0; return 0; }

    public void Clone(out IEnumFORMATETC newEnum) => newEnum = new DragFormatEnumerator(_formats) { _index = _index };
}

/// <summary>Tells OLE when the drag ends and keeps track of Word under the pointer.</summary>
[ComVisible(true)]
public sealed class DragSource : IDropSource
{
    public int QueryContinueDrag(int escapePressed, uint keyState)
    {
        if (escapePressed != 0) return 0x00040101;   // DRAGDROP_S_CANCEL
        if ((keyState & 1) == 0) { OleFileDrag.NoteDrop(); return 0x00040100; }   // DRAGDROP_S_DROP
        OleFileDrag.NotePointer();
        return 0;
    }

    public int GiveFeedback(uint effect) => 0x00040102;   // DRAGDROP_S_USEDEFAULTCURSORS
}
