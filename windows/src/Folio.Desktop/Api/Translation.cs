using System.Text.Json;
using Folio.Core;
using Folio.Core.Translate;
using Folio.Core.Translate.Services;

namespace Folio.App;

public static partial class Api
{
    static HashSet<string>? _installedAgents;
    static DateTime _agentsCheckedAt;
    static bool _checkingAgents;

    /// <summary>Looks for installed agents again (not more than every few seconds): one installed while Folio runs must not stay
    /// missing until a restart. Finding agents may ask each for its --help: off the interface thread, then the lists are sorted again.</summary>
    static void RefreshAgents()
    {
        if (!_checkingAgents && (_installedAgents == null || DateTime.UtcNow - _agentsCheckedAt > TimeSpan.FromSeconds(5)))
        {
            // Finding agents may ask each for its --help: off the interface thread, then the list is sorted again.
            _installedAgents ??= [];
            _checkingAgents = true;
            Task.Run(() => LocalAgents.Installed().Select(a => a.ServiceId()).ToHashSet()).ContinueWith(t => App.Ui.TryEnqueue(() =>
            {
                _checkingAgents = false;
                _agentsCheckedAt = DateTime.UtcNow;
                if (!t.IsCompletedSuccessfully || t.Result.SetEquals(_installedAgents)) return;
                _installedAgents = t.Result;
                App.Broadcast("translation.servicesChanged", null);
            })).Fire();
        }
    }

    static object JobsState() => M.Translations.ActiveItemIds.ToDictionary(id => id, id =>
    {
        var job = M.Translations.JobOf(id)!;
        return new { fileId = job.FileId, fraction = job.Fraction, stage = job.Stage, preview = job.Preview };
    });

    static HashSet<string> Configured(HashSet<string> agents)
    {
        var settings = M.Settings;
        var store = M.Translations.Secrets;
        var all = settings.TranslationFields;
        var profiles = settings.TranslationProfiles;
        var result = new HashSet<string>(agents);
        foreach (var service in TranslationServiceCatalog.All)
        {
            if (service.Backend is TranslationBackend.Agent) continue;
            var fields = all.GetValueOrDefault(service.Id) ?? [];
            bool hasFields = service.Fields.Any(f => !f.IsSecret && f.Kind != FieldKind.Toggle && !string.IsNullOrEmpty(fields.GetValueOrDefault(f.Option)));
            bool hasKey = service.SecretFields.Any(f => !string.IsNullOrEmpty(store.Get(service.Id, f.Option)));
            bool hasProfiles = profiles.Any(p => p.ServiceId == service.Id);
            if (hasKey || hasProfiles || (hasFields && service.Category != ServiceCategory.Free)) result.Add(service.Id);
        }
        return result;
    }

    /// <summary>The service menu, in the macOS app's groups.</summary>
    static object ServiceGroups()
    {
        var configured = Configured(_installedAgents ?? []);
        var profiles = M.Settings.TranslationProfiles;
        var all = TranslationServiceCatalog.All;
        var rest = all.Where(s => !configured.Contains(s.Id)).ToList();
        object Entry(TranslationService s)
        {
            var names = profiles.Where(p => p.ServiceId == s.Id).Select(p => p.Name).ToList();
            var label = configured.Contains(s.Id) && names.Count > 0 ? s.DisplayName + " · " + Loc.JoinList(names.Take(3)) + (names.Count > 3 ? "…" : "") : s.DisplayName;
            return new { id = s.Id, label };
        }
        return new (string Title, List<TranslationService> Services)[]
        {
            (Loc.S("我的服务"), all.Where(s => configured.Contains(s.Id)).ToList()),
            (Loc.S("免费"), rest.Where(s => s.Category == ServiceCategory.Free).ToList()),
            // Agents not found on this computer are left out; the one in use stays so the menu can show it.
            (Loc.S("本机"), rest.Where(s => s.Category == ServiceCategory.Local || (s.Category == ServiceCategory.Agent && s.Id == M.Settings.TranslationService)
                || (s.Id == LocalAgent.Codebuddy.ServiceId() && LocalAgents.WorkBuddyApp() != null)).ToList()),
            (Loc.S("大模型 API"), rest.Where(s => s.Category == ServiceCategory.Llm).ToList()),
            (Loc.S("机器翻译 API"), rest.Where(s => s.Category == ServiceCategory.Machine).ToList()),
        }.Where(g => g.Services.Count > 0).Select(g => new { title = g.Title, services = g.Services.Select(Entry) });
    }

    static object ServiceDetail(string serviceId)
    {
        var service = TranslationServiceCatalog.Resolve(serviceId);
        var values = M.Settings.FieldsOf(service.Id);
        var store = M.Translations.Secrets;
        var settings = M.Settings;
        object? reasoning = ReasoningEffort.GetSupport(service.Id, values) switch
        {
            ReasoningEffort.Support.Choices c => new
            {
                kind = "choices", title = service.Backend is TranslationBackend.Agent ? Loc.S("思考强度") : Loc.S("推理强度"), current = ReasoningEffort.Current(service.Id, values) ?? c.Default,
                choices = c.List.Select(x => new { value = x.Value, title = x.Value == c.Default && x.Value.Length > 0 ? Loc.S("%@（推荐）", x.Title) : x.Title }),
            },
            ReasoningEffort.Support.DecidedByModel d => new { kind = "decided", note = Loc.S("思考强度：%@（由所选模型决定）", d.Title) },
            _ => null,
        };
        object Field(TranslationServiceField f) => new
        {
            option = f.Option, title = f.IsRequired ? f.Title : Loc.S("%@（选填）", f.Title), kind = f.Kind.ToString().ToLowerInvariant(), placeholder = f.Placeholder ?? f.DefaultValue ?? (f.IsSecret ? Loc.S("未填写") : ""),
            value = f.IsSecret ? store.Get(service.Id, f.Option) ?? "" : values.GetValueOrDefault(f.Option) ?? "",
            models = ModelListFetcher.Supports(service.Id, f.Option), remembered = ModelListFetcher.Supports(service.Id, f.Option) ? ModelListFetcher.RememberedModels(service.Id, values) : null,
            // A saved model the service no longer offers (as on the Mac): said under the field, with what is used instead.
            check = f.Title == TranslationServiceCatalog.ModelFieldTitle && ModelCheck.Check(service.Id, values) is { } found
                ? new { saved = found.Saved, replacement = found.Replacement } : null,
        };
        var profiles = settings.TranslationProfiles.Where(p => p.ServiceId == service.Id).Select(p => new { id = p.Id, name = p.Name }).ToList();
        return new
        {
            id = service.Id, name = service.DisplayName, note = service.Note, category = service.Category.ToString().ToLowerInvariant(), isAgent = service.Backend is TranslationBackend.Agent,
            supportsProfiles = TranslationProfiles.SupportsProfiles(service), profiles, selectedProfile = settings.SelectedTranslationProfiles.GetValueOrDefault(service.Id),
            fields = service.Fields.Where(f => !f.IsAdvanced).Select(Field),
            advanced = service.Fields.Where(f => f.IsAdvanced && !ReasoningEffort.ManagedOptions.Contains(f.Option)).Select(Field),
            reasoning,
        };
    }

    /// <summary>Stores a field and keeps the configuration in use in step.</summary>
    static void SetField(string serviceId, string option, string value)
    {
        var fields = M.Settings.FieldsOf(serviceId);
        if (value.Length == 0) fields.Remove(option); else fields[option] = value;
        M.Settings.SetFields(serviceId, fields);
        if (M.Settings.SelectedTranslationProfiles.GetValueOrDefault(serviceId) is { } id)
        {
            var profiles = M.Settings.TranslationProfiles;
            if (profiles.FirstOrDefault(p => p.Id == id) is { } profile)
            {
                profile.Fields = fields.Where(kv => kv.Value.Length > 0).ToDictionary(kv => kv.Key, kv => kv.Value);
                M.Settings.TranslationProfiles = profiles;
            }
        }
    }

    /// <summary>Services 划词翻译 can use without further setup: set up, free, or agents found on this computer.</summary>
    static List<TranslationService> ReadyServices()
    {
        var configured = Configured(_installedAgents ?? []);
        return TranslationServiceCatalog.All.Where(s => s.Category == ServiceCategory.Free || configured.Contains(s.Id)).ToList();
    }

    static string LanguageName(string code) =>
        TranslationOptions.CommonLanguages.FirstOrDefault(l => string.Equals(l.Code, code, StringComparison.OrdinalIgnoreCase)).Name ?? code;

    static void InstallTranslation()
    {
        Bridge.On("translation.selectionServices", _ =>
        {
            RefreshAgents();
            var current = M.Settings.SelectionTranslationService is { Length: > 0 } chosen ? TranslationServiceCatalog.Resolve(chosen).Id : M.Settings.TranslationService;
            // The one in use is listed even while agents are still being looked for.
            var ready = ReadyServices();
            if (!ready.Any(s => s.Id == current)) ready.Insert(0, TranslationServiceCatalog.Resolve(current));
            return new
            {
                current, fullText = M.Settings.TranslationService,
                services = ready.Select(s => new { id = s.Id, name = s.DisplayName }),
                from = LanguageName(M.Settings.TranslationOptions.LangIn), to = LanguageName(M.Settings.TranslationOptions.LangOut),
            };
        });
        Bridge.OnAsync("translation.selection", async a =>
        {
            var chosen = a.OptStr("service") is { Length: > 0 } explicitly ? explicitly
                : M.Settings.SelectionTranslationService is { Length: > 0 } stored ? stored : M.Settings.TranslationService;
            var service = TranslationServiceCatalog.Resolve(chosen);
            var options = M.Settings.TranslationOptions;
            var outcome = await SelectionTranslator.Translate(a.Str("text"), service.Id, M.Settings.FieldsOf(service.Id), M.Translations.Secrets.Secrets(service),
                                                              options.LangIn, options.LangOut, M.Settings.SelectionTranslationFallback, id => M.Settings.FieldsOf(id),
                                                              useCache: !a.Bool("fresh"));
            string Name(string id) => TranslationServiceCatalog.Service(id)?.DisplayName ?? id;
            return (object?)new
            {
                ok = outcome.Succeeded, text = outcome.Text, service = outcome.ServiceId, serviceName = Name(outcome.ServiceId),
                notice = outcome.FellBackFrom is { } limited ? Loc.S("%@ 暂时限流，已改用 %@", Name(limited), Name(outcome.ServiceId)) : null,
            };
        });
        // The reader's mouse went down (or it opened): the 划词 service's connection is opened and its token fetched (SEL-20).
        Bridge.On("translation.prewarm", _ =>
        {
            if (!M.Settings.SelectionTranslationEnabled) return null;
            var service = TranslationServiceCatalog.Resolve(M.Settings.SelectionTranslationService is { Length: > 0 } stored ? stored : M.Settings.TranslationService);
            try { SelectionTranslator.Prewarm(service.Id, M.Settings.FieldsOf(service.Id), M.Translations.Secrets.Secrets(service), M.Settings.SelectionTranslationFallback); }
            catch { }
            return null;
        });
        Bridge.On("translation.setSelectionService", a =>
        {
            var id = a.Str("id");
            M.Settings.SelectionTranslationService = id == M.Settings.TranslationService ? "" : id;
            return null;
        });
        Bridge.On("translation.services", _ =>
        {
            RefreshAgents();
            return new { groups = ServiceGroups(), current = M.Settings.TranslationService, options = M.Settings.TranslationOptions, languages = TranslationOptions.CommonLanguages.Select(l => new { code = l.Code, name = l.Name }), detail = ServiceDetail(M.Settings.TranslationService) };
        });
        Bridge.On("translation.setService", a => { M.Settings.TranslationService = a.Str("id"); EstimateChanged(); return ServiceDetail(a.Str("id")); });
        Bridge.On("translation.setField", a => { SetField(a.Str("service"), a.Str("option"), a.Str("value").Trim()); EstimateChanged(); return ServiceDetail(a.Str("service")); });
        Bridge.On("translation.setSecret", a =>
        {
            var service = a.Str("service");
            var option = a.Str("option");
            var value = a.Str("value");
            var store = M.Translations.Secrets;
            store.Set(value, service, option);
            // The configuration in use keeps the same key.
            if (M.Settings.SelectedTranslationProfiles.GetValueOrDefault(service) is { } id && M.Settings.TranslationProfiles.FirstOrDefault(p => p.Id == id) is { } profile)
                TranslationProfiles.RecordSecret(value, option, profile, store);
            return null;
        });
        Bridge.On("translation.setReasoning", a =>
        {
            var service = a.Str("service");
            var fields = M.Settings.FieldsOf(service);
            ReasoningEffort.Set(a.Str("value"), service, fields);
            M.Settings.SetFields(service, fields);
            EstimateChanged();
            return ServiceDetail(service);
        });
        Bridge.OnAsync("translation.fetchModels", async a =>
        {
            var service = TranslationServiceCatalog.Resolve(a.Str("service"));
            return (object?)await ModelListFetcher.Fetch(service.Id, M.Settings.FieldsOf(service.Id), M.Translations.Secrets.Secrets(service));
        });
        Bridge.OnAsync("translation.status", async a =>
        {
            var service = TranslationServiceCatalog.Resolve(a.Str("service"));
            if (service.Backend is not TranslationBackend.Agent agent) return (object?)null;
            var pathOption = service.Fields.FirstOrDefault(f => f.Option.EndsWith("-path"))?.Option;
            var path = pathOption != null ? M.Settings.FieldsOf(service.Id).GetValueOrDefault(pathOption) : null;
            var which = agent.Which;
            return await Task.Run<object?>(() =>
            {
                var found = which.Locate(path);
                var version = found != null ? which.Version(found) : null;
                // CodeBuddy: WorkBuddy is here, its command line is not (offered to be installed), or it is (one sign-in in a terminal).
                bool codeBuddy = which == LocalAgent.Codebuddy;
                if (found == null && codeBuddy && LocalAgents.WorkBuddyApp() != null)
                    return new { ok = false, info = true, action = "installCodeBuddy",
                                 message = Loc.S("检测到 WorkBuddy 桌面版，但它的登录只能在应用内使用。安装 CodeBuddy 命令行后，用同一个腾讯账号登录一次即可用于翻译。") };
                return found == null
                    ? new { ok = false, info = false, action = (string?)null, message = Loc.S("没有在这台电脑上找到 %@，请先安装并登录", which.Command()) }
                    : codeBuddy && !CodeBuddyAccount.IsSignedIn
                        // Installed, not signed in yet: one sign-in in a console window, with WorkBuddy's account.
                        ? new { ok = false, info = false, action = (string?)"loginCodeBuddy", message = Loc.S("已找到 CodeBuddy 命令行，但还没有登录：点“在终端登录”，用 WorkBuddy 的腾讯账号登录一次") }
                        : new { ok = true, info = false, action = (string?)null,
                                message = version != null ? Loc.S("已找到 %@（%@）", found, version) : Loc.S("已找到 %@", found) };
            });
        });
        // Words in pictures are read by Windows' own OCR: the paper's language may need installing.
        Bridge.On("translation.ocrStatus", _ =>
        {
            var language = M.Settings.TranslationOptions.LangIn;
            var name = TranslationOptions.CommonLanguages.FirstOrDefault(l => l.Code == language).Name ?? language;
            return new { missing = ImageTextServices.MissingOcr(language) != null, language = name };
        });
        Bridge.OnAsync("translation.installOcr", async _ =>
        {
            if (ImageTextServices.MissingOcr(M.Settings.TranslationOptions.LangIn) is not { } capability) return (object?)new { ok = true };
            try
            {
                bool done = await ImageTextServices.InstallOcr(capability);
                return new { ok = done && ImageTextServices.MissingOcr(M.Settings.TranslationOptions.LangIn) == null,
                             message = done ? Loc.S("已安装，重新启动 Folio 后生效") : Loc.S("没有安装成功，可以在 Windows 设置 ▸ 时间和语言 ▸ 语言 中添加该语言并勾选“光学字符识别”") };
            }
            catch (System.ComponentModel.Win32Exception)
            {
                // Approval declined.
                return new { ok = false, message = "" };
            }
        });
        Bridge.OnAsync("translation.installCodeBuddy", async _ =>
        {
            try
            {
                await LocalAgents.InstallCodeBuddy();
                if (!CodeBuddyAccount.IsSignedIn) OpenAgentLogin(LocalAgent.Codebuddy);
                _agentsCheckedAt = default;
                RefreshAgents();
                return (object?)new { ok = true };
            }
            catch (Exception e)
            {
                var detail = e is ProviderError p ? p.Detail : e.Message;
                return new { ok = false, message = Loc.S("安装没有完成：%@。也可以在终端运行 npm install -g @tencent-ai/codebuddy-code", detail.Length > 300 ? detail[..300] : detail) };
            }
        });
        Bridge.On("translation.loginCodeBuddy", _ => { OpenAgentLogin(LocalAgent.Codebuddy); return null; });
        Bridge.OnAsync("translation.test", async a =>
        {
            var service = TranslationServiceCatalog.Resolve(a.Str("service"));
            var outcome = await TranslationServiceTest.Run(service.Id, M.Settings.FieldsOf(service.Id), M.Translations.Secrets.Secrets(service), M.Settings.TranslationOptions.LangOut);
            return (object?)new { ok = outcome.Succeeded, message = outcome.Message };
        });
        Bridge.On("translation.setOptions", a =>
        {
            // Pages are chosen for each run in the 翻译全文 sheet, never kept for every later paper.
            M.Settings.TranslationOptions = TranslationCoordinator.OptionsFor(a.Raw("options").Deserialize<TranslationOptions>() ?? new TranslationOptions(), null);
            EstimateChanged();
            return null;
        });
        Bridge.On("translation.pickGlossary", _ =>
        {
            if (Pickers.OpenFiles("CSV|*.csv", false).FirstOrDefault() is not { } path) return null;
            var options = M.Settings.TranslationOptions;
            options.GlossaryFile = path;
            M.Settings.TranslationOptions = options;
            return path;
        });
        // Folio's glossary (设置 ▸ 翻译 ▸ 术语表): terms the user wrote and terms models found, by language.
        Bridge.On("glossary.list", a => GlossaryState(a.Str("language")));
        Bridge.On("glossary.save", a =>
        {
            var language = a.Str("language");
            var term = a.OptStr("id") is { } id && Guid.TryParse(id, out var guid) ? GlossaryStore.Shared.Terms().FirstOrDefault(t => t.Id == guid) : null;
            term ??= new GlossaryTerm { Language = language };
            // What the user changes is theirs from then on: a model's later find never replaces it.
            if (a.OptStr("source") is { } source) { term.Source = source; term.Origin = GlossaryTerm.User; }
            if (a.OptStr("target") is { } target) { term.Target = target; term.Origin = GlossaryTerm.User; }
            if (a.Has("enabled")) term.IsEnabled = a.Bool("enabled");
            GlossaryStore.Shared.Save(term);
            return GlossaryState(language);
        });
        Bridge.On("glossary.remove", a =>
        {
            GlossaryStore.Shared.Remove(a.Strs("ids").Select(id => Guid.TryParse(id, out var guid) ? guid : Guid.Empty));
            return GlossaryState(a.Str("language"));
        });
        Bridge.On("glossary.import", a =>
        {
            var language = a.Str("language");
            if (Pickers.OpenFiles("CSV|*.csv", false).FirstOrDefault() is { } path) GlossaryStore.Shared.ImportCsv(path, language);
            return GlossaryState(language);
        });
        Bridge.On("glossary.export", a =>
        {
            var language = a.Str("language");
            if (Pickers.SaveFile(Loc.S("术语表") + $"-{language}.csv", "CSV|*.csv") is not { } path) return false;
            // With a byte order mark: Excel reads the Chinese in it as what it is.
            File.WriteAllText(path, GlossaryStore.Shared.ExportCsv(language), new System.Text.UTF8Encoding(true));
            return true;
        });
        Bridge.On("translation.revealLogs", _ =>
        {
            Directory.CreateDirectory(TranslationCoordinator.LogsDirectory);
            Shell.OpenPath(TranslationCoordinator.LogsDirectory);
            return null;
        });

        // Configurations.
        Bridge.On("translation.selectProfile", a =>
        {
            var serviceId = a.Str("service");
            var service = TranslationServiceCatalog.Resolve(serviceId);
            var selected = M.Settings.SelectedTranslationProfiles;
            if (a.OptStr("profile") is { Length: > 0 } id && M.Settings.TranslationProfiles.FirstOrDefault(p => p.Id == id) is { } profile)
            {
                M.Settings.SetFields(serviceId, TranslationProfiles.Apply(profile, service, M.Translations.Secrets));
                selected[serviceId] = profile.Id;
            }
            else selected.Remove(serviceId);
            M.Settings.SelectedTranslationProfiles = selected;
            return ServiceDetail(serviceId);
        });
        Bridge.On("translation.suggestProfileName", a =>
        {
            var service = TranslationServiceCatalog.Resolve(a.Str("service"));
            return TranslationProfiles.SuggestedName(service, M.Settings.FieldsOf(service.Id), M.Settings.TranslationProfiles);
        });
        Bridge.On("translation.saveProfile", a =>
        {
            var service = TranslationServiceCatalog.Resolve(a.Str("service"));
            var profile = TranslationProfiles.Capture(a.Str("name").Trim(), service, M.Settings.FieldsOf(service.Id), M.Translations.Secrets);
            var all = M.Settings.TranslationProfiles;
            all.Add(profile);
            M.Settings.TranslationProfiles = all;
            var selected = M.Settings.SelectedTranslationProfiles;
            selected[service.Id] = profile.Id;
            M.Settings.SelectedTranslationProfiles = selected;
            return ServiceDetail(service.Id);
        });
        Bridge.On("translation.deleteProfile", a =>
        {
            var service = TranslationServiceCatalog.Resolve(a.Str("service"));
            if (M.Settings.TranslationProfiles.FirstOrDefault(p => p.Id == a.Str("profile")) is { } profile)
            {
                TranslationProfiles.DeleteSecrets(profile, service, M.Translations.Secrets);
                M.Settings.TranslationProfiles = M.Settings.TranslationProfiles.Where(p => p.Id != profile.Id).ToList();
                var selected = M.Settings.SelectedTranslationProfiles;
                selected.Remove(service.Id);
                M.Settings.SelectedTranslationProfiles = selected;
            }
            return ServiceDetail(service.Id);
        });

        // What the run is expected to take (tokens, and the cost where the model's public price is known), in a line;
        // null for services that cost nothing. The pages are analysed for it, off the interface thread.
        Bridge.OnAsync("translation.estimate", async a =>
        {
            var serviceId = M.Settings.TranslationService;
            var fields = M.Settings.FieldsOf(serviceId);
            var options = TranslationCoordinator.OptionsFor(M.Settings.TranslationOptions, a.OptStr("pages"));
            var inputs = a.Strs("files").Select(id => M.Snapshot.Files.GetValueOrDefault(id)).OfType<FileRecord>().Select(M.Library.FilePath).ToList();
            return (object?)await Task.Run(() =>
            {
                TranslationEstimate? sum = null;
                foreach (var input in inputs)
                {
                    if (TranslationEstimator.Estimate(new TranslationRequest { Input = input, ServiceId = serviceId, FieldValues = fields, Options = options }) is not { } one) return null;
                    sum = sum == null ? one : sum + one;
                }
                return sum == null ? null : TranslationEstimator.Text(sum);
            });
        });

        // Jobs.
        Bridge.OnAsync("translation.start", a => M.Translations.Start(a.Strs("files"), a.OptStr("pages")));
        Bridge.On("translation.notificationsBlocked", _ => M.Settings.TranslationCompletionNotifications && TranslationNotifications.IsBlocked());
        Bridge.On("translation.openNotificationSettings", _ => { Shell.OpenNotificationSettings(); return null; });
        // What is wrong with the pages typed in the 翻译全文 sheet, said under the field; null when they can be used.
        Bridge.On("translation.checkPages", a => PageSelection.Problem(a.OptStr("pages")));
        Bridge.On("translation.cancel", a => { M.Translations.Cancel(a.Str("item")); return null; });
    }

    /// <summary>A console window running the agent, to sign in (CodeBuddy: the China site, WorkBuddy's Tencent account).</summary>
    static void OpenAgentLogin(LocalAgent agent)
    {
        var path = agent.Locate() ?? agent.Command();
        var info = new System.Diagnostics.ProcessStartInfo(LocalProcess.CommandShell)
        {
            UseShellExecute = false,
            CreateNoWindow = false,
            WorkingDirectory = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
        };
        // Raw, not ArgumentList: cmd reads the rest of its command line as it is, quotes and all (no \" escapes).
        info.Arguments = $"/k chcp 65001 >nul & title Folio & echo {Loc.S("Folio：在下面选择中国站，用 WorkBuddy 的腾讯账号登录；登录完成后可关闭这个窗口。")} & echo. & \"{path}\"";
        foreach (var (k, v) in ShellEnvironment.Environment_()) info.Environment[k] = v;
        try { System.Diagnostics.Process.Start(info)?.Dispose(); } catch { }
    }

    /// <summary>The glossary of a language, as the page lists it.</summary>
    static object GlossaryState(string language) => new
    {
        language,
        terms = GlossaryStore.Shared.Terms(language).Select(t => new
        {
            id = t.Id.ToString(), source = t.Source, target = t.Target, enabled = t.IsEnabled, extracted = t.Origin == GlossaryTerm.Extracted, paper = t.Paper,
        }),
    };

    /// <summary>The service, its model or what is translated changed: an estimate on show is worked out again.</summary>
    static void EstimateChanged() => App.Broadcast("translation.estimateChanged", null);
}
