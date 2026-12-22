using System.Reflection;
using Folio.Core;
using Microsoft.Win32;

namespace Folio.App;

/// <summary>
/// Registers and removes Folio's Word COM add-in under the current user (HKCU), so no administrator is needed.
/// The add-in itself ships next to Folio.exe in the WordAddin folder; the registry points Word and COM at it.
/// </summary>
public static class WordAddinRegistration
{
    public const string ProgId = "Folio.WordAddin";
    public const string AddinKey = @"Software\Microsoft\Office\Word\Addins\Folio.WordAddin";
    const string Clsid = "{B5C7D9E2-6E4B-4B7F-9A44-2F0C9C1E7A10}";
    const string ClassName = "Folio.WordAddin.Addin";
    const string AddinFolderName = "WordAddin";
    const string AddinDllName = "Folio.WordAddin.dll";

    public sealed record Status(bool Registered, bool Installed, string Path, string Version, string? Problem);

    /// <summary>Where the add-in lives: next to Folio.exe, in WordAddin\Folio.WordAddin.dll.</summary>
    public static string AddinPath => Path.Combine(AppContext.BaseDirectory, AddinFolderName, AddinDllName);

    public static Status Query()
    {
        string path = AddinPath;
        bool installed = File.Exists(path);
        bool registered = false;
        string? problem = installed ? null : Loc.S("缺少 Word 加载项文件，请重新安装 Folio。");
        try
        {
            using var key = Registry.CurrentUser.OpenSubKey(AddinKey);
            if (key == null)
            {
                if (problem == null) problem = Loc.S("尚未注册 Word 加载项。");
            }
            else
            {
                int load = key.GetValue("LoadBehavior") is int value ? value : -1;
                registered = load == 3;
                if (!registered) problem = Loc.S("Word 加载项已被禁用或尚未启用，请点击修复。");
            }
        }
        catch (Exception e)
        {
            problem = e.Message;
        }
        return new Status(registered, installed, path, installed ? VersionOf(path) : "", problem);
    }

    public static Status Install()
    {
        string path = AddinPath;
        if (!File.Exists(path)) throw new FileNotFoundException(Loc.S("找不到 Word 加载项文件：%@", path), path);
        var name = AssemblyName.GetAssemblyName(path);
        string assembly = name.FullName;
        string version = name.Version?.ToString() ?? "1.0.0.0";
        string codeBase = "file:///" + path.Replace('\\', '/');

        using (var root = Registry.CurrentUser)
        {
            using (var prog = root.CreateSubKey(@"Software\Classes\" + ProgId))
            {
                prog.SetValue("", ClassName);
                // CLSIDFromProgID reads the default value of the CLSID subkey.
                prog.DeleteValue("CLSID", throwOnMissingValue: false);
                using (var clsidOfProg = prog.CreateSubKey("CLSID")) clsidOfProg.SetValue("", Clsid);
            }
            using (var clsid = root.CreateSubKey(@"Software\Classes\CLSID\" + Clsid))
            {
                clsid.SetValue("", ClassName);
                using (var progId = clsid.CreateSubKey("ProgId")) progId.SetValue("", ProgId);
                WriteInprocServer32(clsid.CreateSubKey("InprocServer32")!, assembly, version, codeBase);
                WriteInprocServer32(clsid.CreateSubKey("InprocServer32\\" + version)!, assembly, version, codeBase);
            }
            using (var addin = root.CreateSubKey(AddinKey))
            {
                addin.SetValue("FriendlyName", "Folio");
                addin.SetValue("Description", Loc.S("在 Word 中插入、编辑和刷新 Folio 引用与参考文献"));
                addin.SetValue("LoadBehavior", 3, RegistryValueKind.DWord);
                addin.SetValue("CommandLineSafe", 0, RegistryValueKind.DWord);
            }
        }
        return Query();
    }

    static void WriteInprocServer32(RegistryKey key, string assembly, string version, string codeBase)
    {
        using (key)
        {
            key.SetValue("", "mscoree.dll");
            key.SetValue("ThreadingModel", "Both");
            key.SetValue("Class", ClassName);
            key.SetValue("Assembly", assembly);
            key.SetValue("RuntimeVersion", "v4.0.30319");
            key.SetValue("CodeBase", codeBase);
        }
    }

    public static Status Uninstall()
    {
        using (var root = Registry.CurrentUser)
        {
            Delete(root, AddinKey);
            Delete(root, @"Software\Classes\CLSID\" + Clsid);
            Delete(root, @"Software\Classes\" + ProgId);
        }
        return Query();
    }

    static void Delete(RegistryKey root, string path)
    {
        try { root.DeleteSubKeyTree(path, throwOnMissingSubKey: false); } catch { }
    }

    static string VersionOf(string path)
    {
        try { return AssemblyName.GetAssemblyName(path).Version?.ToString() ?? ""; }
        catch { return ""; }
    }
}
