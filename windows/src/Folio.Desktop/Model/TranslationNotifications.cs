using Folio.Core;
using Folio.Core.Translate;
using Microsoft.Toolkit.Uwp.Notifications;
using Windows.UI.Notifications;

namespace Folio.App;

static class TranslationNotifications
{
    public static bool IsBlocked()
    {
        try { return ToastNotificationManagerCompat.CreateToastNotifier().Setting != NotificationSetting.Enabled; }
        catch (Exception e) { CrashLog.Write(e); return true; }
    }

    public static void Post(TranslationCompletion.Summary summary)
    {
        try
        {
            if (IsBlocked()) return;
            var target = "folio://translation-complete?item=" + Uri.EscapeDataString(summary.First.ItemId);
            if (!summary.IsBatch) target += "&file=" + Uri.EscapeDataString(summary.First.FileId);
            var toast = new ToastContentBuilder()
                .SetProtocolActivation(new Uri(target))
                .AddText(Loc.S("PDF 翻译完成"));
            if (summary.IsBatch) toast.AddText(Loc.S("已保存 %lld/%lld 份译文", summary.Saved, summary.Total));
            toast.Show();
        }
        catch (Exception e) { CrashLog.Write(e); }
    }

    public static void Activate(AppModel model, string? itemId, string? fileId)
    {
        if (fileId != null && model.Snapshot.Files.TryGetValue(fileId, out var file) &&
            file.IsPdf && file.TranslationKind != null && model.Snapshot.Items.GetValueOrDefault(file.ItemId)?.IsTrashed == false &&
            File.Exists(model.Library.FilePath(file)))
            model.OpenFile(file);
        else if (itemId != null && model.Snapshot.Items.ContainsKey(itemId))
            model.RevealInLibrary(itemId);
        else
            App.Main.Bridge.Emit("library.activate", null);
    }

    public static void Unregister()
    {
        try { ToastNotificationManagerCompat.Uninstall(); }
        catch (Exception e) { CrashLog.Write(e); }
    }
}
