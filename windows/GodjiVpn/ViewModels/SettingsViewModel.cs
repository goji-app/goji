using System.Collections.ObjectModel;
using System.IO;
using System.Reflection;
using System.Windows;
using System.Windows.Documents;
using CommunityToolkit.Mvvm.ComponentModel;
using CommunityToolkit.Mvvm.Input;
using GodjiVpn.Services;
using GodjiVpn.Utils;
using GodjiVpn.Views;

namespace GodjiVpn.ViewModels;

public sealed partial class LogFileItem : ObservableObject
{
    public required string Label { get; init; }
    public required string FileName { get; init; }
    [ObservableProperty] private bool isSelected;
}

public sealed partial class PingMethodItem : ObservableObject
{
    public required string Label { get; init; }
    public required PingMethod Method { get; init; }
    [ObservableProperty] private bool isSelected;
}

public sealed partial class ThemeModeItem : ObservableObject
{
    public required string Label { get; init; }
    public required ThemeMode Mode { get; init; }
    [ObservableProperty] private bool isSelected;
}

public sealed class FontSizeItem
{
    public required string Label { get; init; }
    public required FontSizePreset Preset { get; init; }
}

public sealed class BypassDomainItem
{
    public required string Domain { get; init; }
    public required string Shown { get; init; }
}

/// <summary>Подэкраны Настроек — в Android это отдельные маршруты навигации
/// (PingSettingsScreen, LogViewerDialog); здесь — подмена содержимого вкладки.</summary>
public enum SettingsPage { Main, Appearance, Connection, Security, Updates, About, Ping, Log, Bypass, BypassApps, Wifi, Journal }

/// <summary>Аналог SettingsScreen.kt — версия/HWID (About), просмотр логов вместо отдельного
/// LogViewerDialog.kt (здесь один экран проще нескольких диалогов на маленьком приложении),
/// тёмная тема, выход из аккаунта. Переключение языка не перенесено — языковой слой (i18n) в
/// Windows-версии пока не заведён вообще, добавлять его только ради пары чипов в Settings — по
/// объёму отдельная большая задача, не часть этого прохода.</summary>
public sealed partial class SettingsViewModel : ObservableObject
{
    private readonly TokenStore _tokenStore;
    private readonly VpnEngine _vpnEngine;
    private readonly HwidProvider _hwid;
    private readonly PingSettings _pingSettings;
    private readonly ThemeService _theme;
    private readonly UpdateService _updateService;
    private readonly ApiClient _api;
    private readonly AppSettings _appSettings;
    private readonly NetworkRulesManager _networkRules;

    private static string LogsDir => Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "GodjiVpn", "logs");

    /// <summary>Версия встроенного xray.exe (Assets/xray) — строка "Версия XRAY" в
    /// "О программе", как BUNDLED_XRAY_VERSION в Android.</summary>
    public const string BundledXrayVersion = "26.11.9";

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(UpdateIdleText))]
    private string appVersion = "—";
    [ObservableProperty] private string hwid = "—";
    /// <summary>ID подписки (UUID клиента) — нужен поддержке; раньше висел на экране «Подписка».</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(HasSubscriptionId))]
    private string? subscriptionId;
    public bool HasSubscriptionId => !string.IsNullOrEmpty(SubscriptionId);
    /// <summary>Откуда взять ID подписки — задаёт App (SubscriptionRepository.SelectedNode).</summary>
    public Func<string?>? SubscriptionIdSource { get; set; }
    [ObservableProperty] private string deviceInfo = "—";
    public string XrayVersion => BundledXrayVersion;
    [ObservableProperty] private LogFileItem selectedLogFile;
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(IsLogEmpty))]
    private string logContent = "";
    [ObservableProperty] private string pingTestUrl = "";
    [ObservableProperty] private string? copiedToast;

    // ── Безопасность: проверка утечек (NetworkDiagnostics, порт 72a382d) ──
    private readonly NetworkDiagnostics _diagnostics = new();
    [ObservableProperty] private bool leakChecking;
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(HasLeakReport), nameof(LeakOk), nameof(LeakTitle), nameof(LeakDesc),
        nameof(LeakSiteIp), nameof(LeakRealIp), nameof(LeakDns))]
    private NetworkDiagnostics.Report? leakReport;

    public bool HasLeakReport => LeakReport != null && !LeakChecking;
    public bool LeakOk => LeakReport?.Verdict == NetworkDiagnostics.Verdict.Safe;
    public string LeakTitle => LeakReport?.Verdict switch
    {
        NetworkDiagnostics.Verdict.Safe => Loc.T("В проверенных данных утечек нет"),
        NetworkDiagnostics.Verdict.Leak => Loc.T("Найдена утечка"),
        NetworkDiagnostics.Verdict.VpnOff => Loc.T("VPN выключен"),
        _ => Loc.T("Не удалось проверить")
    };
    public string LeakDesc
    {
        get
        {
            if (LeakReport is not { } r) return "";
            return r.Verdict switch
            {
                NetworkDiagnostics.Verdict.Safe => Loc.T("Проверены показанные IP-адреса и DNS. Другое семейство IP в этот замер не входит."),
                NetworkDiagnostics.Verdict.VpnOff => Loc.T("Сайты и провайдер видят твой настоящий IP. Включи VPN и проверь ещё раз."),
                NetworkDiagnostics.Verdict.Error => Loc.T("Не удалось завершить замеры IP и DNS. Проверь соединение и попробуй ещё раз."),
                _ => string.Join(" ", new[]
                {
                    r.IpLeak ? Loc.T("Сайты видят твой настоящий IP.") : null,
                    !r.DnsLeak ? null : r.DnsViaIsp
                        ? "DNS-запросы идут через твоего провайдера" + (r.Dns?.Isp is { } isp ? $" ({isp})" : "") + " — он видит, какие сайты ты открываешь."
                        : "DNS-запросы разрешает сервер в твоей стране" + (r.Dns?.Isp is { } res ? $" ({res})" : "") + ", а не на стороне VPN — по ним видно, какие сайты ты открываешь."
                }.Where(x => x != null))
            };
        }
    }
    public string? LeakSiteIp => LeakReport?.VpnIp is { } v ? Join(v.Ip, v.Country) : null;
    public string? LeakRealIp => LeakReport?.RealIp is { } v ? Join(v.Ip, v.Country) : null;
    public string? LeakDns => LeakReport?.Dns is { } d ? (Join(d.Isp, d.Country) is { Length: > 0 } s ? s : d.Ip) : null;

    private static string Join(params string?[] parts) => string.Join(" · ", parts.Where(p => !string.IsNullOrWhiteSpace(p)));

    partial void OnLeakCheckingChanged(bool value) => OnPropertyChanged(nameof(HasLeakReport));

    // AllowConcurrentExecutions: повтор отсекает LeakChecking, а кнопка во время проверки не
    // тускнеет как выключенная — в ней крутится спиннер "Проверяем…".
    [RelayCommand(AllowConcurrentExecutions = true)]
    private async Task CheckLeakAsync()
    {
        if (LeakChecking) return;
        LeakChecking = true;
        try
        {
            LeakReport = await _diagnostics.CheckAsync();
            if (LeakReport.Verdict == NetworkDiagnostics.Verdict.Safe) NetworkJournal.Log(NetworkJournal.Kind.LEAK_OK);
            else if (LeakReport.Verdict == NetworkDiagnostics.Verdict.Leak) NetworkJournal.Log(NetworkJournal.Kind.LEAK_FAIL);
        }
        catch { LeakReport = new NetworkDiagnostics.Report(NetworkDiagnostics.Verdict.Error, null, null, null, false, false, false); }
        finally { LeakChecking = false; }
    }

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(IsMainPage), nameof(IsPingPage), nameof(IsLogPage), nameof(IsBypassPage), nameof(IsBypassAppsPage), nameof(IsWifiPage),
        nameof(IsAppearancePage), nameof(IsConnectionPage), nameof(IsSecurityPage), nameof(IsUpdatesPage), nameof(IsAboutPage),
        nameof(IsJournalPage))]
    private SettingsPage page = SettingsPage.Main;

    public bool IsMainPage => Page == SettingsPage.Main;
    public bool IsPingPage => Page == SettingsPage.Ping;
    public bool IsLogPage => Page == SettingsPage.Log;
    public bool IsBypassPage => Page == SettingsPage.Bypass;
    public bool IsBypassAppsPage => Page == SettingsPage.BypassApps;
    public bool IsWifiPage => Page == SettingsPage.Wifi;
    public bool IsJournalPage => Page == SettingsPage.Journal;

    /// <summary>«Журнал сети» (Настройки → Подключение, и с «Главной»).</summary>
    public JournalViewModel Journal { get; } = new(
        () => VpnEngine.Current?.IsRunning == true,
        RunOnUi);

    private static void RunOnUi(Action action)
    {
        var d = System.Windows.Application.Current?.Dispatcher;
        if (d == null || d.CheckAccess()) action();
        else d.BeginInvoke(action);
    }

    [RelayCommand]
    public void OpenJournal()
    {
        Journal.Refresh();
        Page = SettingsPage.Journal;
    }
    public bool IsAppearancePage => Page == SettingsPage.Appearance;
    public bool IsConnectionPage => Page == SettingsPage.Connection;
    public bool IsSecurityPage => Page == SettingsPage.Security;
    public bool IsUpdatesPage => Page == SettingsPage.Updates;
    public bool IsAboutPage => Page == SettingsPage.About;
    public bool IsLogEmpty => string.IsNullOrWhiteSpace(LogContent);

    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(HasAvailableUpdate), nameof(ShowUpdateAvailable), nameof(ShowUpdateChecking),
        nameof(ShowUpdateIdle), nameof(HasUpdateChangelog))]
    private UpdateInfo? availableUpdate;
    [ObservableProperty] private FlowDocument updateChangelogDocument = new();
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(ShowUpdateChecking), nameof(ShowUpdateIdle))]
    private bool isCheckingUpdate;
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(ShowUpdateAvailable), nameof(ShowUpdateChecking), nameof(ShowUpdateIdle))]
    private bool isDownloadingUpdate;
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(DownloadPercentLabel))]
    private double downloadProgress;
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(UpdateIdleText))]
    private string? updateCheckMessage;

    public bool HasAvailableUpdate => AvailableUpdate != null;
    public bool HasUpdateChangelog => !string.IsNullOrWhiteSpace(AvailableUpdate?.Changelog);

    /// <summary>Состояния блока "Обновления" по эталону (UpdateSectionContent): загрузка →
    /// найдено → проверка → покой. В каждый момент видно ровно одно.</summary>
    public bool ShowUpdateAvailable => !IsDownloadingUpdate && HasAvailableUpdate;
    public bool ShowUpdateChecking => !IsDownloadingUpdate && !HasAvailableUpdate && IsCheckingUpdate;
    public bool ShowUpdateIdle => !IsDownloadingUpdate && !HasAvailableUpdate && !IsCheckingUpdate;
    public string UpdateIdleText => UpdateCheckMessage ?? $"Версия {AppVersion}";
    public string DownloadPercentLabel => $"{(int)Math.Round(DownloadProgress * 100)}%";

    /// <summary>Образцы палитр для «Внешний вид»: фон · акцент · тёплый акцент в текущей (светлой/тёмной) теме.</summary>
    public IReadOnlyList<PaletteItem> PaletteItems => Palettes.All.Select(p =>
    {
        var t = _theme.IsDark ? Palettes.Dark(p) : Palettes.Light(p);
        System.Windows.Media.Brush Br(System.Windows.Media.Color c) => new System.Windows.Media.SolidColorBrush(c);
        return new PaletteItem(p.Id, p.Name("ru"), Br(t.Surface), Br(t.Primary), Br(t.Tertiary), p.Id == _theme.PaletteId);
    }).ToList();

    [RelayCommand]
    private void SelectPalette(string? id)
    {
        if (string.IsNullOrEmpty(id)) return;
        _theme.SetPalette(id);
        OnPropertyChanged(nameof(PaletteItems));
    }

    /// <summary>Индекс для сегмент-контрола темы (Светлая/Тёмная/Системная).</summary>
    public int ThemeIndex
    {
        get
        {
            for (var i = 0; i < ThemeModes.Count; i++)
                if (ThemeModes[i].Mode == _theme.Mode) return i;
            return 0;
        }
        set
        {
            if (value < 0 || value >= ThemeModes.Count || ThemeModes[value].Mode == _theme.Mode) return;
            SelectThemeMode(ThemeModes[value]);
        }
    }

    /// <summary>Размер шрифта — как в Android: только текст, разметка не меняется.</summary>
    public ObservableCollection<FontSizeItem> FontSizes { get; } = new()
    {
        new FontSizeItem { Label = "Маленький", Preset = FontSizePreset.Small },
        new FontSizeItem { Label = "Нормальный", Preset = FontSizePreset.Normal },
        new FontSizeItem { Label = "Большой", Preset = FontSizePreset.Large },
    };

    public int FontSizeIndex
    {
        get => Math.Max(0, FontSizes.ToList().FindIndex(f => f.Preset == _appSettings.FontSize));
        set
        {
            if (value < 0 || value >= FontSizes.Count || FontSizes[value].Preset == _appSettings.FontSize) return;
            _appSettings.FontSize = FontSizes[value].Preset;
            FontScale.Instance.Apply(_appSettings.FontSize);
            OnPropertyChanged();
        }
    }

    /// <summary>Переключатель «Новогоднее оформление»; виден только в сезон (с 1 декабря по 31 января).</summary>
    public bool WinterDecor
    {
        get => _appSettings.WinterDecor;
        set
        {
            _appSettings.WinterDecor = value;
            GodjiVpn.Controls.WinterOverlay.SetEnabled(value);
            OnPropertyChanged();
        }
    }

    public bool WinterSeason => GodjiVpn.Controls.WinterOverlay.InSeason();

    public ObservableCollection<LogFileItem> LogFiles { get; } = new()
    {
        new LogFileItem { Label = "Приложение", FileName = "engine.log" },
        new LogFileItem { Label = "VPN-ядро (xray)", FileName = "xray.log" },
        new LogFileItem { Label = "VPN-туннель (sing-box)", FileName = "sing-box.log" },
        new LogFileItem { Label = "Сбои", FileName = "crash.log" },
    };

    /// <summary>Аналог PingSettingsScreen.kt — способ проверки серверов на вкладке "Серверы"
    /// (см. PingService/PingSettings).</summary>
    public ObservableCollection<PingMethodItem> PingMethods { get; } = new()
    {
        new PingMethodItem { Label = "Через прокси · GET", Method = PingMethod.ProxyGet },
        new PingMethodItem { Label = "Через прокси · HEAD", Method = PingMethod.ProxyHead },
        new PingMethodItem { Label = "TCP", Method = PingMethod.Tcp },
        new PingMethodItem { Label = "ICMP", Method = PingMethod.Icmp },
    };

    /// <summary>Аналог ThemeMode (Android) — "Системная" следует теме Windows живьём, пока
    /// приложение открыто (см. ThemeService.OnUserPreferenceChanged), а не только в момент
    /// выбора.</summary>
    public ObservableCollection<ThemeModeItem> ThemeModes { get; } = new()
    {
        new ThemeModeItem { Label = "Светлая", Mode = ThemeMode.Light },
        new ThemeModeItem { Label = "Тёмная", Mode = ThemeMode.Dark },
        new ThemeModeItem { Label = "Системная", Mode = ThemeMode.System },
    };

    public event Action? RequestLogout;

    public SettingsViewModel(TokenStore tokenStore, VpnEngine vpnEngine, HwidProvider hwid, PingSettings pingSettings,
        ThemeService theme, UpdateService updateService, ApiClient api, AppSettings appSettings, NetworkRulesManager networkRules)
    {
        _appSettings = appSettings;
        _networkRules = networkRules;
        networkRules.Changed += () => Application.Current?.Dispatcher.BeginInvoke(RefreshWifi);
        // Вернувшись из системных настроек геолокации, пользователь сразу видит имя сети.
        if (Application.Current != null)
            Application.Current.Activated += (_, _) => { if (IsWifiPage) _networkRules.Refresh(); };
        _tokenStore = tokenStore;
        _vpnEngine = vpnEngine;
        _hwid = hwid;
        _pingSettings = pingSettings;
        _theme = theme;
        _updateService = updateService;
        _api = api;
        selectedLogFile = LogFiles[0];
        selectedLogFile.IsSelected = true;
        // Превью-экземпляр: сразу нужный раздел (GODJI_UI_PREVIEW_SETTINGS=Journal и т. п.).
        if (Environment.GetEnvironmentVariable("GODJI_UI_PREVIEW") == "1" &&
            Enum.TryParse<SettingsPage>(Environment.GetEnvironmentVariable("GODJI_UI_PREVIEW_SETTINGS"), true, out var previewPage))
            page = previewPage;
        foreach (var m in PingMethods) m.IsSelected = m.Method == _pingSettings.Method;
        pingTestUrl = _pingSettings.TestUrl;
        foreach (var m in ThemeModes) m.IsSelected = m.Mode == _theme.Mode;
    }

    [RelayCommand]
    private void SelectThemeMode(ThemeModeItem item)
    {
        foreach (var m in ThemeModes) m.IsSelected = m == item;
        _theme.SetMode(item.Mode);
        OnPropertyChanged(nameof(ThemeIndex));
    }

    public void Load()
    {
        var version = Assembly.GetExecutingAssembly().GetName().Version;
        AppVersion = version != null ? $"{version.Major}.{version.Minor}.{version.Build}" : "—";
        Hwid = _hwid.Get();
        DeviceInfo = BuildDeviceInfo();
        RefreshLog();
    }

    /// <summary>"Об устройстве" — аналог "MANUFACTURER MODEL, Android RELEASE": имя
    /// компьютера и версия Windows. Environment.OSVersion у Windows 11 по-прежнему 10.0,
    /// поэтому 11 определяем по номеру сборки (от 22000).</summary>
    private static string BuildDeviceInfo()
    {
        var v = Environment.OSVersion.Version;
        var name = v.Major == 10 && v.Build >= 22000 ? "Windows 11" : $"Windows {v.Major}.{v.Minor}";
        return $"{Environment.MachineName}, {name} ({v.Build})";
    }

    [RelayCommand]
    private void SelectPingMethod(PingMethodItem item)
    {
        foreach (var m in PingMethods) m.IsSelected = m == item;
        _pingSettings.Method = item.Method;
    }

    [RelayCommand]
    private void OpenPingSettings() => Page = SettingsPage.Ping;

    [RelayCommand]
    private void OpenLog(LogFileItem item)
    {
        SelectLogFile(item);
        Page = SettingsPage.Log;
    }

    [RelayCommand]
    private void Back() => Page = Page switch
    {
        // Без прокрутки настройки разложены по разделам: «назад» — на уровень выше.
        SettingsPage.Ping or SettingsPage.Bypass or SettingsPage.BypassApps or SettingsPage.Wifi or SettingsPage.Journal => SettingsPage.Connection,
        SettingsPage.Log => SettingsPage.About,
        _ => SettingsPage.Main
    };

    [RelayCommand]
    private void OpenAppearance() => Page = SettingsPage.Appearance;

    [RelayCommand]
    private void OpenConnection() => Page = SettingsPage.Connection;

    [RelayCommand]
    private void OpenSecurity() => Page = SettingsPage.Security;

    [RelayCommand]
    private void OpenUpdates() => Page = SettingsPage.Updates;

    [RelayCommand]
    private void OpenAbout()
    {
        SubscriptionId = SubscriptionIdSource?.Invoke();
        Page = SettingsPage.About;
    }

    // ── Правила Wi-Fi (порт ee03f58, см. NetworkRulesManager) ──
    public ObservableCollection<string> TrustedSsids { get; } = new();
    public bool TrustedEmpty => TrustedSsids.Count == 0;

    public bool WifiAutoConnect
    {
        get => _appSettings.WifiAutoConnect;
        set { _appSettings.WifiAutoConnect = value; OnPropertyChanged(); }
    }

    public bool WifiDisconnectTrusted
    {
        get => _appSettings.WifiDisconnectTrusted;
        set { _appSettings.WifiDisconnectTrusted = value; OnPropertyChanged(); }
    }

    private string? Ssid => _networkRules.CurrentSsid;
    private bool SsidTrusted => !string.IsNullOrEmpty(Ssid) && _appSettings.TrustedSsids.Contains(Ssid);
    public string CurrentSsidTitle => Ssid switch { null => Loc.T("Сейчас не Wi-Fi"), "" => "Имя сети скрыто", _ => Ssid };
    public string? CurrentSsidSubtitle => Ssid switch
    {
        null => null,
        "" => "Windows показывает имя Wi-Fi только с доступом приложений к геолокации",
        _ => SsidTrusted ? Loc.T("Доверенная сеть") : Loc.T("Чужая сеть")
    };
    public bool ShowTrustButton => !string.IsNullOrEmpty(Ssid) && !SsidTrusted;
    public bool ShowAllowButton => Ssid == "";

    [RelayCommand]
    private void OpenWifiRules()
    {
        RefreshWifi();
        _networkRules.Refresh();
        Page = SettingsPage.Wifi;
    }

    [RelayCommand]
    private void TrustCurrent()
    {
        if (string.IsNullOrEmpty(Ssid)) return;
        _appSettings.AddTrustedSsid(Ssid);
        RefreshWifi();
    }

    [RelayCommand]
    private void RemoveTrusted(string ssid)
    {
        _appSettings.RemoveTrustedSsid(ssid);
        RefreshWifi();
    }

    [RelayCommand]
    private void AllowLocation()
    {
        // Системная страница "Конфиденциальность → Расположение" (фиксированный URI, не с бэкенда).
        try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo("ms-settings:privacy-location") { UseShellExecute = true }); }
        catch { /* нет обработчика ms-settings — редкая урезанная сборка Windows */ }
    }

    private void RefreshWifi()
    {
        TrustedSsids.Clear();
        foreach (var s in _appSettings.TrustedSsids) TrustedSsids.Add(s);
        OnPropertyChanged(nameof(TrustedEmpty));
        OnPropertyChanged(nameof(CurrentSsidTitle));
        OnPropertyChanged(nameof(CurrentSsidSubtitle));
        OnPropertyChanged(nameof(ShowTrustButton));
        OnPropertyChanged(nameof(ShowAllowButton));
    }

    /// <summary>Kill switch (порт Android): при сбое ядра туннель не снимается — без защиты
    /// трафик не уходит. Читается движком при каждом сбое, переподключение не нужно.</summary>
    public bool KillSwitch
    {
        get => _appSettings.KillSwitch;
        set { _appSettings.KillSwitch = value; OnPropertyChanged(); }
    }

    // ── Автозапуск, автоподключение, блокировка рекламы, прокси-режим (Настройки → Подключение) ──
    /// <summary>Запускать при входе в Windows: задача планировщика с наивысшими правами
    /// (AutoStartService) — приложению нужны права администратора, чтобы поднять TUN.</summary>
    public bool StartWithSystem
    {
        get => _appSettings.StartWithSystem;
        set { _appSettings.StartWithSystem = value; AutoStartService.SetEnabled(value); OnPropertyChanged(); }
    }

    /// <summary>Подключаться к последнему узлу при запуске приложения. Узел уже известен
    /// без сети — список кэшируется на диске (SubscriptionRepository), VPN поднимается сразу.</summary>
    public bool AutoConnectOnLaunch
    {
        get => _appSettings.AutoConnectOnLaunch;
        set { _appSettings.AutoConnectOnLaunch = value; OnPropertyChanged(); }
    }

    /// <summary>Блокировка рекламы: geosite:category-ads-all → blackhole в правиле xray.
    /// Конфиг ядра читается при подключении — при живом туннеле нужен reconnect (баннер ниже).</summary>
    public bool BlockAds
    {
        get => _appSettings.BlockAds;
        set
        {
            if (_appSettings.BlockAds == value) return;
            _appSettings.BlockAds = value;
            CoreDirty = true;
            OnPropertyChanged();
        }
    }

    /// <summary>Режим прокси без туннеля: системный прокси на локальный SOCKS xray, Wintun
    /// не поднимается. Через VPN идут только приложения, уважающие системный прокси.</summary>
    public bool ProxyOnly
    {
        get => _appSettings.ProxyOnly;
        set
        {
            if (_appSettings.ProxyOnly == value) return;
            _appSettings.ProxyOnly = value;
            CoreDirty = true;
            OnPropertyChanged();
        }
    }

    /// <summary>Правила xray (реклама) и режим прокси применяются при подключении — баннер
    /// с кнопкой «Применить» (ReconnectAsync), пока туннель поднят. BypassDirty уже работал
    /// так для списков — единый флаг для всего, что требует переподключения.</summary>
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(ShowBypassApply))]
    private bool coreDirty;

    // ── Гео-базы (обновляются сами раз в неделю; кнопка — немедленно) ──
    [ObservableProperty] private bool geoUpdating;
    [ObservableProperty] private string? geoResult;

    public string GeoStatus
    {
        get
        {
            if (GeoUpdating) return Loc.T("Обновляю гео-базы…");
            if (GeoResult != null) return GeoResult;
            return _appSettings.GeoUpdatedUtc is { Length: > 0 } iso &&
                   DateTime.TryParse(iso, null, System.Globalization.DateTimeStyles.RoundtripKind, out var t)
                ? Loc.T("Обновлены") + ": " + t.ToLocalTime().ToString("d MMM yyy", System.Globalization.CultureInfo.CurrentCulture)
                : Loc.T("Свои базы ещё не загружались");
        }
    }

    [RelayCommand]
    private async Task UpdateGeoAsync()
    {
        if (GeoUpdating) return;
        GeoUpdating = true;
        GeoResult = null;
        OnPropertyChanged(nameof(GeoStatus));
        var ok = await Task.Run(() => GeoStore.UpdateAsync()).ConfigureAwait(true);
        GeoUpdating = false;
        if (ok)
        {
            _appSettings.GeoUpdatedUtc = DateTime.UtcNow.ToString("O");
            CoreDirty = true; // новые базы читает ядро при следующем подключении
            GeoResult = Loc.T("Гео-базы обновлены");
        }
        else
        {
            GeoResult = Loc.T("Не удалось обновить — проверьте интернет");
        }
        OnPropertyChanged(nameof(GeoStatus));
    }

    // ── Per-app Proxy (порт Android AppTunnelingScreen): ВЫКЛ — всем одинаково через VPN,
    // ВКЛ — только выбранные через VPN, Обход — выбранные напрямую. Список один и тот же. ──
    public ObservableCollection<string> BypassApps { get; } = new();
    public string BypassAppsListLabel => $"ПРИЛОЖЕНИЯ · {BypassApps.Count}";
    public bool BypassAppsEmpty => BypassApps.Count == 0;

    public IReadOnlyList<string> PerAppModeOptions { get; } = new[] { "Выкл", "Вкл", "Обход" };

    public int PerAppModeIndex
    {
        get => (int)_appSettings.PerAppMode;
        set
        {
            if (_appSettings.PerAppMode == (PerAppProxyMode)value) return;
            _appSettings.PerAppMode = (PerAppProxyMode)value;
            // Режим читается движком при подключении — как список, требует переподключения.
            BypassDirty = true;
            OnPropertyChanged(nameof(PerAppModeDescription));
            OnPropertyChanged(nameof(BypassAppsEmptyText));
        }
    }

    /// <summary>Пояснение под переключателем режима — строки Android appTunnelingMode*Desc.</summary>
    public string PerAppModeDescription => Loc.T(_appSettings.PerAppMode switch
    {
        PerAppProxyMode.Allow => "Функция Per-app Proxy управляет тем, какие приложения используют прокси. ВКЛ — только выбранные приложения используют прокси, а все остальные подключаются напрямую.",
        PerAppProxyMode.Bypass => "Функция Per-app Proxy управляет тем, какие приложения используют прокси. Обход — выбранные приложения обходят прокси и подключаются напрямую, в то время как все остальные приложения используют прокси.",
        _ => "Функция Per-app Proxy управляет тем, какие приложения используют прокси. ВЫКЛ — прокси применяется ко всем приложениям без исключений."
    });

    public string BypassAppsEmptyText => Loc.T(_appSettings.PerAppMode == PerAppProxyMode.Allow
        ? "Список пуст — все программы работают напрямую."
        : "Список пуст — все программы работают через VPN.");

    [RelayCommand]
    private void OpenBypassApps()
    {
        RefreshBypassApps();
        BypassDirty = false;
        OnPropertyChanged(nameof(PerAppModeIndex));
        OnPropertyChanged(nameof(PerAppModeDescription));
        OnPropertyChanged(nameof(BypassAppsEmptyText));
        Page = SettingsPage.BypassApps;
    }

    /// <summary>Выбор программы (.exe): sing-box узнаёт её соединения по имени процесса.</summary>
    [RelayCommand]
    private void AddBypassApp()
    {
        var dialog = new Microsoft.Win32.OpenFileDialog
        {
            Title = "Приложение мимо VPN",
            Filter = "Программы (*.exe)|*.exe",
            InitialDirectory = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles)
        };
        if (dialog.ShowDialog() != true) return;
        _appSettings.AddBypassApp(Path.GetFileName(dialog.FileName));
        BypassDirty = true;
        RefreshBypassApps();
    }

    [RelayCommand]
    private void RemoveBypassApp(string processName)
    {
        _appSettings.RemoveBypassApp(processName);
        BypassDirty = true;
        RefreshBypassApps();
    }

    private void RefreshBypassApps()
    {
        BypassApps.Clear();
        foreach (var app in _appSettings.BypassApps) BypassApps.Add(app);
        OnPropertyChanged(nameof(BypassAppsListLabel));
        OnPropertyChanged(nameof(BypassAppsEmpty));
    }

    // ── Тест скорости (через поднятый туннель) ──
    [ObservableProperty] private bool speedTesting;
    [ObservableProperty] private string? speedResult;

    [RelayCommand]
    private async Task RunSpeedTestAsync()
    {
        if (SpeedTesting || !_vpnEngine.IsRunning) return;
        SpeedTesting = true;
        SpeedResult = Loc.T("Замеряю скорость…");
        try
        {
            var (down, up) = await SpeedTestService.RunAsync(VpnEngine.SocksPort).ConfigureAwait(true);
            SpeedResult = Loc.T("Загрузка") + $" {down:0} " + Loc.T("Мбит/с") + " · " + Loc.T("Отдача") + $" {up:0} " + Loc.T("Мбит/с");
        }
        catch (Exception)
        {
            SpeedResult = Loc.T("Не удалось замерить — узел не отвечает");
        }
        SpeedTesting = false;
    }

    // ── Сайты мимо VPN (порт 6803326) ──
    public ObservableCollection<BypassDomainItem> BypassDomains { get; } = new();
    [ObservableProperty] private string bypassInput = "";
    [ObservableProperty] private bool bypassError;
    [ObservableProperty]
    [NotifyPropertyChangedFor(nameof(ShowBypassApply))]
    private bool bypassDirty;
    /// <summary>Баннер «применится после переподключения»: списки, реклама, прокси-режим,
    /// свежие гео-базы — всё, что ядро читает только при подключении.</summary>
    public bool ShowBypassApply => (BypassDirty || CoreDirty) && _vpnEngine.IsRunning;
    public string BypassListLabel => $"САЙТЫ · {BypassDomains.Count}";
    public bool BypassEmpty => BypassDomains.Count == 0;

    partial void OnBypassInputChanged(string value) => BypassError = false;

    [RelayCommand]
    private void OpenBypass()
    {
        RefreshBypass();
        BypassDirty = false;
        Page = SettingsPage.Bypass;
    }

    [RelayCommand]
    private void AddBypass()
    {
        if (string.IsNullOrWhiteSpace(BypassInput)) return;
        var domain = AppSettings.NormalizeDomain(BypassInput);
        if (domain == null) { BypassError = true; return; }
        _appSettings.AddBypassDomain(domain);
        BypassInput = "";
        BypassDirty = true;
        RefreshBypass();
    }

    [RelayCommand]
    private void RemoveBypass(BypassDomainItem item)
    {
        _appSettings.RemoveBypassDomain(item.Domain);
        BypassDirty = true;
        RefreshBypass();
    }

    /// <summary>Правила xray читаются только при подключении — переподключаемся к тому же узлу.</summary>
    [RelayCommand]
    private async Task ApplyBypassAsync()
    {
        BypassDirty = false;
        Services.VpnEngine.Log("настройки: применены «Сайты мимо VPN» — переподключение");
        await _vpnEngine.ReconnectAsync();
    }

    private void RefreshBypass()
    {
        BypassDomains.Clear();
        foreach (var d in _appSettings.BypassDomains)
            BypassDomains.Add(new BypassDomainItem { Domain = d, Shown = AppSettings.ToDisplay(d) });
        // Только для превью-экземпляра (GODJI_UI_PREVIEW_DEMO=1): сверка постраничного списка,
        // в настройки не сохраняется.
        if (BypassDomains.Count == 0 && Environment.GetEnvironmentVariable("GODJI_UI_PREVIEW_DEMO") == "1")
            foreach (var d in new[] { "sberbank.ru", "gosuslugi.ru", "nalog.gov.ru", "tbank.ru", "vk.com", "ozon.ru", "wildberries.ru",
                                      "yandex.ru", "mos.ru", "avito.ru", "kinopoisk.ru", "rzd.ru", "pochta.ru", "hh.ru" })
                BypassDomains.Add(new BypassDomainItem { Domain = d, Shown = d });
        OnPropertyChanged(nameof(BypassListLabel));
        OnPropertyChanged(nameof(BypassEmpty));
    }

    /// <summary>Строки "О программе" копируются по нажатию (AboutRow в Android).</summary>
    [RelayCommand]
    private async Task CopyAboutAsync(string? value)
    {
        if (string.IsNullOrEmpty(value) || value == "—") return;
        try { Clipboard.SetText(value); } catch { return; }
        CopiedToast = "Скопировано";
        await Task.Delay(1600);
        CopiedToast = null;
    }

    partial void OnPingTestUrlChanged(string value) => _pingSettings.TestUrl = value;

    [RelayCommand]
    private void SelectLogFile(LogFileItem item)
    {
        SelectedLogFile = item;
        foreach (var f in LogFiles) f.IsSelected = f == item;
        RefreshLog();
    }

    [RelayCommand]
    private void RefreshLog()
    {
        var path = Path.Combine(LogsDir, SelectedLogFile.FileName);
        try
        {
            if (!File.Exists(path)) { LogContent = ""; return; }
            using var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            const int maxChars = 20000;
            var truncated = stream.Length > maxChars;
            var length = (int)Math.Min(stream.Length, maxChars);
            stream.Seek(-length, SeekOrigin.End);
            using var reader = new StreamReader(stream);
            var tail = reader.ReadToEnd();
            // Хвост читается с произвольного БАЙТОВОГО смещения: первый фрагмент может быть
            // разрезан посреди многобайтового UTF-8-символа (битый символ в начале вывода) и
            // посреди строки — первую неполную строку отбрасываем до первого перевода строки.
            if (truncated)
            {
                var firstLineEnd = tail.IndexOf('\n');
                if (firstLineEnd >= 0) tail = tail[(firstLineEnd + 1)..];
            }
            LogContent = tail;
        }
        catch (Exception ex)
        {
            LogContent = $"Не удалось прочитать лог: {ex.Message}";
        }
    }

    [RelayCommand]
    private void CopyLog()
    {
        if (string.IsNullOrEmpty(LogContent)) return;
        try { Clipboard.SetText(LogContent); } catch { /* буфер занят другим процессом */ }
    }

    [RelayCommand]
    private void CopyHwid() => Clipboard.SetText(Hwid);

    [RelayCommand]
    private void OpenLogsFolder()
    {
        Directory.CreateDirectory(LogsDir);
        ShellLauncher.OpenFolder(LogsDir);
    }

    /// <summary>Новая секция "Поддержка" — тот же нативный чат, что и на вкладке "Подписка"
    /// (см. PlansViewModel.OpenSupport). Порт из Android (720f5ff): там тоже добавлена
    /// отдельная точка входа в SettingsScreen.</summary>
    [RelayCommand]
    private void OpenSupport() => new SupportWindow(_api) { Owner = Application.Current.MainWindow }.ShowDialog();

    [RelayCommand]
    private async Task LogoutAsync()
    {
        var confirm = new PromptDialog
        {
            Owner = Application.Current.MainWindow,
            PromptTitle = "Выйти из аккаунта?",
            Message = "VPN отключится. Чтобы войти снова, понадобится код из письма.",
            ShowInput = false,
            PrimaryText = "Выйти",
            IsPrimaryDanger = true
        };
        if (confirm.ShowDialog() != true) return;

        if (_vpnEngine.IsRunning) await _vpnEngine.DisconnectAsync();
        _tokenStore.Clear();
        RequestLogout?.Invoke();
    }

    /// <summary>Вызывается из App.xaml.cs после фоновой проверки при старте — чтобы не делать
    /// два одинаковых сетевых запроса подряд (фоновый + ручной при первом открытии Настроек),
    /// просто подхватываем уже готовый результат, если он есть.</summary>
    public void ApplyBackgroundUpdateCheck(UpdateInfo? update)
    {
        AvailableUpdate = update;
        UpdateChangelogDocument = update != null ? RichContent.Build(update.Changelog) : new FlowDocument();
    }

    [RelayCommand]
    private async Task CheckForUpdateAsync()
    {
        IsCheckingUpdate = true;
        UpdateCheckMessage = null;
        try
        {
            var update = await _updateService.CheckForUpdateAsync();
            ApplyBackgroundUpdateCheck(update);
            UpdateCheckMessage = update == null ? "У вас установлена последняя версия" : null;
        }
        catch
        {
            UpdateCheckMessage = "Не удалось проверить обновления — проверьте подключение к интернету";
        }
        finally
        {
            IsCheckingUpdate = false;
        }
    }

    [RelayCommand]
    private async Task DownloadAndInstallUpdateAsync()
    {
        if (AvailableUpdate is not { } update) return;
        IsDownloadingUpdate = true;
        DownloadProgress = 0;
        try
        {
            var progress = new Progress<double>(p => DownloadProgress = p);
            var installerPath = await _updateService.DownloadAsync(update, progress);
            // Туннель разрывается ДО запуска установщика — по образцу App.ExitApplication
            // (см. App.InstallUpdateAndExitAsync): иначе живые xray.exe/sing-box.exe держат
            // заменяемые установщиком файлы. RunInstallerAndExit — запасной путь вне приложения.
            if (Application.Current is App app) await app.InstallUpdateAndExitAsync(installerPath);
            else UpdateService.RunInstallerAndExit(installerPath);
        }
        catch
        {
            UpdateCheckMessage = "Не удалось скачать обновление — попробуйте ещё раз позже";
            IsDownloadingUpdate = false;
        }
    }
}


/// <summary>Образец палитры для сетки выбора.</summary>
public sealed record PaletteItem(string Id, string Name, System.Windows.Media.Brush Surface, System.Windows.Media.Brush Primary,
    System.Windows.Media.Brush Tertiary, bool IsSelected);
