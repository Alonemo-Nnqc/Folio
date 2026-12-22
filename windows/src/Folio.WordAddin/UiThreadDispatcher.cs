using System;
using System.Collections.Concurrent;
using System.Runtime.InteropServices;

namespace Folio.WordAddin
{
    /// <summary>
    /// Marshals work from background threads (the command long poll, the tracker) onto Word's main STA thread through
    /// a hidden message-only window. Word COM objects must only be touched on the thread that created them.
    /// </summary>
    internal sealed class UiThreadDispatcher : IDisposable
    {
        const uint WmDispatch = 0x8001; // WM_APP + 1

        [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern IntPtr CreateWindowEx(uint exStyle, string className, string windowName, uint style,
            int x, int y, int width, int height, IntPtr parent, IntPtr menu, IntPtr instance, IntPtr param);

        [DllImport("user32.dll")]
        static extern bool DestroyWindow(IntPtr hwnd);

        [DllImport("user32.dll")]
        static extern bool PostMessage(IntPtr hwnd, uint msg, IntPtr wParam, IntPtr lParam);

        readonly ConcurrentQueue<Action> _queue = new ConcurrentQueue<Action>();
        readonly Sink _sink;
        readonly IntPtr _handle;

        public int ThreadId { get; }

        public bool HasThreadAccess => Environment.CurrentManagedThreadId == ThreadId;

        public UiThreadDispatcher()
        {
            ThreadId = Environment.CurrentManagedThreadId;
            _handle = CreateWindowEx(0, "STATIC", "FolioWordAddinDispatch", 0, 0, 0, 0, 0, new IntPtr(-3), IntPtr.Zero, IntPtr.Zero, IntPtr.Zero);
            if (_handle == IntPtr.Zero)
                throw new InvalidOperationException("Cannot create the add-in dispatch window: " + Marshal.GetLastWin32Error());
            _sink = new Sink(this);
            _sink.AssignHandle(_handle);
        }

        public void Post(Action action)
        {
            if (action == null) return;
            if (HasThreadAccess)
            {
                SafeInvoke(action);
                return;
            }
            _queue.Enqueue(action);
            PostMessage(_handle, WmDispatch, IntPtr.Zero, IntPtr.Zero);
        }

        void Drain()
        {
            Action action;
            while (_queue.TryDequeue(out action)) SafeInvoke(action);
        }

        static void SafeInvoke(Action action)
        {
            try { action(); }
            catch (Exception e) { Log.Write("Dispatch: " + e); }
        }

        public void Dispose()
        {
            try { _sink.ReleaseHandle(); } catch { }
            if (_handle != IntPtr.Zero)
            {
                try { DestroyWindow(_handle); } catch { }
            }
        }

        sealed class Sink : System.Windows.Forms.NativeWindow
        {
            readonly UiThreadDispatcher _owner;
            public Sink(UiThreadDispatcher owner) { _owner = owner; }

            protected override void WndProc(ref System.Windows.Forms.Message m)
            {
                if (m.Msg == WmDispatch)
                {
                    _owner.Drain();
                    return;
                }
                base.WndProc(ref m);
            }
        }
    }
}
