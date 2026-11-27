using System.Diagnostics;
using System.IO;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Net.Http.Json;
using System.Reflection;
using System.Security.Cryptography;
using System.Windows;
using GodjiVpn.Models;

namespace GodjiVpn.Services;

/// <summary>Одна доступная версия, готовая к скачиванию. Changelog — сырой Markdown из тела
/// релиза (release.Body), рендерится через Utils/RichContent.cs на стороне ViewModel — тот же
/// рендерер, что и у новостей, GitHub-флейвор Markdown он покрывает разумно (заголовки, списки,
/// жирный/курсив, ссылки — то немногое, чем обычно пишут release notes). Sha256 приходит из
/// манифеста сайта или метаданных GitHub Releases.</summary>
public sealed record UpdateInfo(Version Version, string VersionLabel, string Changelog, string DownloadUrl, string FileName, long? SizeBytes, string Sha256 = "");

/// <summary>
/// Проверка новых версий: сначала манифест latest.json на сайте загрузки (открывается
/// в РФ без VPN), при его недоступности — GitHub Releases API (публичный, авторизация не нужна) и скачивание/запуск установщика прямо из приложения.
/// Устанавливать "тихо" в фоне не пытаемся — просто передаём эстафету установщику
/// GodjiSetup (installer/Setup, тот же .exe, что и ручная установка/обновление): он сам
/// останавливает недозакрытые процессы приложения и ядер и опционально перезапускает
/// после установки. Это надёжнее самодельного patch-in-place, особенно когда TUN-туннель может
/// быть поднят в момент обновления.
/// </summary>
public sealed class UpdateService
{
    /// <summary>Зеркала сайта загрузки (исходники — «10. Сайт загрузки»): на каждом одни и те же
    /// latest.json и сборки. Пробуем по порядку, GitHub — запасной путь. Новое зеркало = новая строка.</summary>
    private static readonly string[] MirrorSites = { GojiHosts.DownloadUrl };
    private const string ReleasesApiUrl = "https://api.github.com/repos/goji-app/goji-vpn/releases/latest";
    private const long MaxInstallerBytes = 512L * 1024 * 1024;

    private readonly HttpClient _http;

    public static Version CurrentVersion => Assembly.GetExecutingAssembly().GetName().Version ?? new Version(0, 0, 0);

    public UpdateService()
    {
        var handler = new SocketsHttpHandler { Proxy = new TunnelAwareProxy(), UseProxy = true };
        _http = new HttpClient(handler);
        var v = CurrentVersion;
        _http.DefaultRequestHeaders.UserAgent.Add(new ProductInfoHeaderValue("GodjiVPN-Windows", $"{v.Major}.{v.Minor}.{v.Build}"));
        _http.DefaultRequestHeaders.Accept.Add(new MediaTypeWithQualityHeaderValue("application/vnd.github+json"));
    }

    /// <returns>Последнее обновление или null, если доступные источники подтвердили текущую версию.</returns>
    public async Task<UpdateInfo?> CheckForUpdateAsync(CancellationToken ct = default)
    {
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromSeconds(12));
        var results = await Task.WhenAll(
            MirrorSites.Select(site => FetchFromSiteAsync(site, timeout.Token))
                .Append(FetchFromGitHubAsync(timeout.Token))).ConfigureAwait(false);
        ct.ThrowIfCancellationRequested();

        var latest = results.OfType<UpdateInfo>().OrderByDescending(update => update.Version).FirstOrDefault();
        if (latest == null)
            throw new HttpRequestException("Ни один источник обновлений не ответил корректным манифестом.");
        return latest.Version.CompareTo(CurrentVersion) > 0 ? latest : null;
    }

    private async Task<UpdateInfo?> FetchFromSiteAsync(string site, CancellationToken ct)
    {
        try
        {
            var manifest = await _http.GetFromJsonAsync<SiteManifest>($"{site}/latest.json", ct).ConfigureAwait(false);
            var platform = manifest?.Windows;
            if (platform == null || !Version.TryParse(platform.Version, out var version)) return null;

            var file = platform.Files.FirstOrDefault(f => f.Kind == "exe");
            if (file == null || string.IsNullOrWhiteSpace(file.Path) || file.Path.Contains("..") || !IsSha256(file.Sha256)) return null;

            return new UpdateInfo(version, platform.Version, platform.Notes, $"{site}/{file.Path.TrimStart('/')}", file.Name, file.Size, file.Sha256);
        }
        catch { return null; }
    }

    private async Task<UpdateInfo?> FetchFromGitHubAsync(CancellationToken ct)
    {
        try
        {
            var release = await _http.GetFromJsonAsync<GitHubRelease>(ReleasesApiUrl, ct).ConfigureAwait(false);
            if (release == null) return null;

            var tag = release.TagName.TrimStart('v', 'V');
            if (!Version.TryParse(tag, out var version)) return null;

            // Только наш установщик: в релизе может появиться второй .exe (portable и т.п.).
            var asset = release.Assets.FirstOrDefault(a => a.Name.StartsWith("GodjiVpn-Setup-", StringComparison.OrdinalIgnoreCase)
                                                           && a.Name.EndsWith(".exe", StringComparison.OrdinalIgnoreCase));
            const string prefix = "sha256:";
            if (asset?.Digest is not { } digest || !digest.StartsWith(prefix, StringComparison.OrdinalIgnoreCase) ||
                !asset.BrowserDownloadUrl.StartsWith("https://github.com/goji-app/goji-vpn/releases/download/", StringComparison.Ordinal))
                return null;
            var sha256 = digest[prefix.Length..];
            if (!IsSha256(sha256)) return null;

            return new UpdateInfo(version, tag, release.Body, asset.BrowserDownloadUrl, asset.Name, asset.Size, sha256);
        }
        catch { return null; }
    }

    /// <returns>Путь к скачанному установщику в каталоге обновлений
    /// под Program Files. Установщик публикуется в этом каталоге после проверки SHA-256.</returns>
    public async Task<string> DownloadAsync(UpdateInfo update, IProgress<double>? progress, CancellationToken ct = default)
    {
        if (!IsSha256(update.Sha256))
            throw new InvalidDataException("Источник не предоставил SHA-256 обновления.");
        if (!Uri.TryCreate(update.DownloadUrl, UriKind.Absolute, out var uri) || uri.Scheme != Uri.UriSchemeHttps)
            throw new InvalidDataException("Для загрузки обновления требуется HTTPS.");
        using var timeout = CancellationTokenSource.CreateLinkedTokenSource(ct);
        timeout.CancelAfter(TimeSpan.FromMinutes(15));
        ct = timeout.Token;

        var filePath = Path.Combine(PrepareUpdatesDir(), $"Goji-Setup-{update.Version}.exe");
        var partialPath = filePath + "." + Guid.NewGuid().ToString("N") + ".part";
        try
        {
            using var response = await _http.GetAsync(uri, HttpCompletionOption.ResponseHeadersRead, ct).ConfigureAwait(false);
            response.EnsureSuccessStatusCode();
            var total = response.Content.Headers.ContentLength ?? update.SizeBytes ?? -1L;
            if (total > MaxInstallerBytes) throw new InvalidDataException("Слишком большой установщик.");
            await using var stream = await response.Content.ReadAsStreamAsync(ct).ConfigureAwait(false);
            using var hash = IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
            await using (var file = new FileStream(partialPath, FileMode.CreateNew, FileAccess.Write, FileShare.None))
            {
                var buffer = new byte[81920];
                long downloaded = 0;
                int read;
                while ((read = await stream.ReadAsync(buffer, ct).ConfigureAwait(false)) > 0)
                {
                    downloaded += read;
                    if (downloaded > MaxInstallerBytes) throw new InvalidDataException("Слишком большой установщик.");
                    await file.WriteAsync(buffer.AsMemory(0, read), ct).ConfigureAwait(false);
                    hash.AppendData(buffer, 0, read);
                    if (total > 0) progress?.Report((double)downloaded / total);
                }
            }
            if (!string.Equals(Convert.ToHexString(hash.GetHashAndReset()), update.Sha256, StringComparison.OrdinalIgnoreCase))
                throw new InvalidDataException("Контрольная сумма скачанного обновления не совпала.");
            ct.ThrowIfCancellationRequested();
            File.Move(partialPath, filePath, overwrite: true);
            return filePath;
        }
        finally
        {
            try { File.Delete(partialPath); } catch (IOException) { } catch (UnauthorizedAccessException) { }
        }
    }

    private static bool IsSha256(string? value) => value is { Length: 64 } && value.All(Uri.IsHexDigit);

    private static string PrepareUpdatesDir()
    {
        var programFiles = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
        if (string.IsNullOrEmpty(programFiles)) throw new DirectoryNotFoundException("Program Files");
        // Каталог внутри Program Files наследует системные ACL без записи обычным пользователям.
        var dir = Directory.CreateDirectory(Path.Combine(programFiles, "Goji VPN Updates"));
        if ((dir.Attributes & FileAttributes.ReparsePoint) != 0)
            throw new IOException("Некорректный каталог обновлений.");
        return dir.FullName;
    }

    /// <summary>Запускает скачанный установщик и сразу завершает приложение — установщик сам
    /// закрыл бы ещё оставшийся процесс через AppMutex/CloseApplications=yes, но самостоятельное
    /// завершение чище и без гонки за файлы.</summary>
    public static void RunInstallerAndExit(string installerPath)
    {
        Process.Start(new ProcessStartInfo(installerPath) { UseShellExecute = true });
        Application.Current.Shutdown();
    }
}
