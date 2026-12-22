using System;
using System.Runtime.InteropServices;
using Extensibility;
using Microsoft.Office.Core;
using Word = Microsoft.Office.Interop.Word;

namespace Folio.WordAddin
{
    /// <summary>
    /// The COM entry point Word loads through HKCU\Software\Microsoft\Office\Word\Addins\Folio.WordAddin.
    /// AutoDual exposes the ribbon callback methods through IDispatch on this same object.
    /// </summary>
    [ComVisible(true)]
    [Guid("B5C7D9E2-6E4B-4B7F-9A44-2F0C9C1E7A10")]
    [ProgId("Folio.WordAddin")]
    [ClassInterface(ClassInterfaceType.AutoDual)]
    public sealed class Addin : IDTExtensibility2, IRibbonExtensibility
    {
        UiThreadDispatcher _ui;
        AddinController _controller;

        public void OnConnection(object Application, ext_ConnectMode ConnectMode, object AddInInst, ref Array custom)
        {
            try
            {
                var app = (Word.Application)Application;
                _ui = new UiThreadDispatcher();
                _controller = new AddinController(app, _ui);
                _controller.Start();
                Log.Write("Connected (" + ConnectMode + ")");
            }
            catch (Exception e)
            {
                Log.Write("OnConnection: " + e);
            }
        }

        public void OnDisconnection(ext_DisconnectMode RemoveMode, ref Array custom)
        {
            try
            {
                _controller?.Stop();
                _ui?.Dispose();
                Log.Write("Disconnected (" + RemoveMode + ")");
            }
            catch (Exception e) { Log.Write("OnDisconnection: " + e); }
        }

        public void OnAddInsUpdate(ref Array custom) { }

        public void OnStartupComplete(ref Array custom) { }

        public void OnBeginShutdown(ref Array custom) { _controller?.Stop(); }

        // MARK: IRibbonExtensibility

        public string GetCustomUI(string RibbonID)
        {
            try
            {
                string xml = Ribbon.Xml;
                Log.Write("GetCustomUI " + RibbonID + " (" + xml.Length + " chars)");
                return xml;
            }
            catch (Exception e)
            {
                Log.Write("GetCustomUI: " + e);
                return "";
            }
        }

        // MARK: Ribbon callbacks (invoked through IDispatch/auto-dual)

        public object GetImage(IRibbonControl control)
        {
            try
            {
                return RibbonIcons.Get(control?.Id);
            }
            catch (Exception e)
            {
                Log.Write("GetImage(" + control?.Id + "): " + e);
                return null;
            }
        }

        public void OnRibbonLoad(IRibbonUI ribbon)
        {
            Log.Write("OnRibbonLoad");
            _controller?.AttachRibbon(ribbon);
        }

        public void OnCite(IRibbonControl control) => _controller?.OnCiteClicked();

        public void OnRefresh(IRibbonControl control) => _controller?.OnRefreshClicked();

        public void OnBibliography(IRibbonControl control) => _controller?.OnBibliographyClicked();

        public void OnOpenFolio(IRibbonControl control) => _controller?.OnOpenFolioClicked();

        public void OnAbout(IRibbonControl control) => _controller?.OnAboutClicked();

        // 样式符号仅作图标展示，实际选择由下方下拉框完成。
        public void OnStyleIcon(IRibbonControl control) { }

        public void OnStyleSelected(IRibbonControl control, string selectedId, int selectedIndex) => _controller?.OnStyleSelected(selectedId);

        public int GetStyleCount(IRibbonControl control) => _controller?.StyleCount ?? 0;

        public string GetStyleLabel(IRibbonControl control, int index) => _controller?.StyleLabel(index) ?? "";

        public string GetStyleId(IRibbonControl control, int index) => _controller?.StyleId(index) ?? "";

        public int GetStyleIndex(IRibbonControl control) => _controller?.SelectedStyleIndex() ?? 0;

        public bool GetRibbonEnabled(IRibbonControl control) => true;
    }
}
