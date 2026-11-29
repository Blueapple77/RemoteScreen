namespace RemoteScreen.Host;

/// <summary>Výsledek <see cref="AuthGuard.AllowConnect"/>.</summary>
internal enum ConnectVerdict
{
    /// <summary>Spojení odmítnout hned (moc nepřihlášených spojení) – nic se neregistruje.</summary>
    Reject,
    /// <summary>Přijmout a pokračovat přihlášením.</summary>
    Allow,
    /// <summary>IP je dočasně blokovaná po špatných heslech – klientovi jen sdělit, za jak dlouho to zkusit znovu.</summary>
    Blocked,
}

/// <summary>Ochrana přihlášení: po opakovaných špatných heslech blokuje danou IP na
/// exponenciálně rostoucí dobu a omezuje počet souběžných nepřihlášených spojení
/// (jedno IP i celkově), aby se heslo nedalo zkoušet davem paralelních spojení.</summary>
internal static class AuthGuard
{
    private const int FreeAttempts = 3;       // prvních X špatných hesel se jen hlásí
    private const int MaxBlockSeconds = 300;  // strop blokování
    private const int MaxPendingPerIp = 4;    // nepřihlášených spojení najednou z jedné IP
    private const int MaxPendingTotal = 24;   // nepřihlášených spojení celkem
    private static readonly TimeSpan ForgetAfter = TimeSpan.FromMinutes(15); // klid → počítadlo chyb od nuly

    private static readonly object Gate = new();
    private static readonly Dictionary<string, (int Fails, DateTime UntilUtc, DateTime LastUtc)> Fails = new();
    private static readonly Dictionary<string, int> Pending = new();
    private static int _pendingTotal;

    /// <summary>Rozhodne o novém spojení. Při <see cref="ConnectVerdict.Allow"/> i <see cref="ConnectVerdict.Blocked"/>
    /// zaregistruje „čekající na přihlášení“ – volající pak musí právě jednou zavolat <see cref="EndPending"/>.
    /// Limity souběžných spojení platí i pro blokované IP, aby nešlo zahltit server ani odmítáním.</summary>
    public static ConnectVerdict AllowConnect(string ip, out int blockedSeconds)
    {
        lock (Gate)
        {
            blockedSeconds = 0;
            if (_pendingTotal >= MaxPendingTotal) return ConnectVerdict.Reject;
            Pending.TryGetValue(ip, out var n);
            if (n >= MaxPendingPerIp) return ConnectVerdict.Reject;
            Pending[ip] = n + 1;
            _pendingTotal++;

            var now = DateTime.UtcNow;
            if (Fails.TryGetValue(ip, out var f) && f.UntilUtc > now)
            {
                blockedSeconds = (int)Math.Ceiling((f.UntilUtc - now).TotalSeconds);
                return ConnectVerdict.Blocked;
            }
            return ConnectVerdict.Allow;
        }
    }

    /// <summary>Odebere čekající spojení po dokončení/ukončení pokusu (volat právě jednou).</summary>
    public static void EndPending(string ip)
    {
        lock (Gate)
        {
            if (!Pending.TryGetValue(ip, out var n)) return;
            if (n <= 1) Pending.Remove(ip);
            else Pending[ip] = n - 1;
            _pendingTotal--;
        }
    }

    /// <summary>Zapíše špatné heslo; od (FreeAttempts+1)-ního pokusu blokuje IP na 2, 4, 8… s (max. 300 s).
    /// Po 15 minutách bez chyby se počítadlo zapomene – občasný překlep tak nikdy nevede k blokaci.</summary>
    public static void RecordFailure(string ip)
    {
        lock (Gate)
        {
            var now = DateTime.UtcNow;
            if (Fails.Count > 10_000) PruneStale(now);
            int n = 1;
            if (Fails.TryGetValue(ip, out var f) && now - f.LastUtc < ForgetAfter) n = f.Fails + 1;
            int seconds = 0;
            if (n > FreeAttempts)
                seconds = Math.Min(MaxBlockSeconds, 2 << Math.Min(n - FreeAttempts - 1, 16));
            Fails[ip] = (n, seconds > 0 ? now.AddSeconds(seconds) : now, now);
        }
    }

    public static void RecordSuccess(string ip)
    {
        lock (Gate) Fails.Remove(ip);
    }

    /// <summary>Do kolika sekund blokování skončí (null = neblokujeme) – pro logování.</summary>
    public static int? BlockedSeconds(string ip)
    {
        lock (Gate)
        {
            if (Fails.TryGetValue(ip, out var f) && f.UntilUtc > DateTime.UtcNow)
                return (int)Math.Ceiling((f.UntilUtc - DateTime.UtcNow).TotalSeconds);
            return null;
        }
    }

    /// <summary>Text pro klienta, jehož IP je dočasně blokovaná.</summary>
    public static string BlockedMessage(int seconds) =>
        $"Příliš mnoho pokusů se špatným heslem. Zkuste to znovu za {Math.Max(1, seconds)} s.";

    private static void PruneStale(DateTime now)
    {
        foreach (var (ip, f) in Fails.Where(kv => kv.Value.UntilUtc <= now && now - kv.Value.LastUtc >= ForgetAfter).ToList())
            Fails.Remove(ip);
    }
}
