namespace RemoteScreen.Host;

/// <summary>Ochrana přihlášení: po opakovaných špatných heslech blokuje danou IP na
/// exponenciálně rostoucí dobu a omezuje počet souběžných nepřihlášených spojení
/// (jedno IP i celkově), aby se heslo nedalo zkoušet davem paralelních spojení.</summary>
internal static class AuthGuard
{
    private const int FreeAttempts = 3;       // prvních X špatných hesel se jen hlásí
    private const int MaxBlockSeconds = 300;  // strop blokování
    private const int MaxPendingPerIp = 4;    // nepřihlášených spojení najednou z jedné IP
    private const int MaxPendingTotal = 24;   // nepřihlášených spojení celkem

    private static readonly object Gate = new();
    private static readonly Dictionary<string, (int Fails, DateTime UntilUtc)> Fails = new();
    private static readonly Dictionary<string, int> Pending = new();
    private static int _pendingTotal;

    /// <summary>Vrátí true, pokud lze spojení přijmout; současně registruje „čekající na přihlášení“.
    /// Volající musí po skončení pokusu o přihlášení (úspěšném i ne) jednou zavolat <see cref="EndPending"/>.</summary>
    public static bool AllowConnect(string ip)
    {
        lock (Gate)
        {
            if (Fails.TryGetValue(ip, out var f) && f.UntilUtc > DateTime.UtcNow) return false;
            if (_pendingTotal >= MaxPendingTotal) return false;
            if (Pending.TryGetValue(ip, out var n))
            {
                if (n >= MaxPendingPerIp) return false;
                Pending[ip] = n + 1;
            }
            else Pending[ip] = 1;
            _pendingTotal++;
            return true;
        }
    }

    /// <summary>Odebere čekající spojení po dokončení/ukončení relace (volat právě jednou).</summary>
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

    /// <summary>Zapíše špatné heslo; od (FreeAttempts+1)-ního pokusu blokuje IP na 2, 4, 8… s (max. 300 s).</summary>
    public static void RecordFailure(string ip)
    {
        lock (Gate)
        {
            if (Fails.Count > 10_000) PruneExpired();
            int n = (Fails.TryGetValue(ip, out var f) ? f.Fails : 0) + 1;
            int seconds = 0;
            if (n > FreeAttempts)
                seconds = Math.Min(MaxBlockSeconds, 2 << Math.Min(n - FreeAttempts - 1, 16));
            Fails[ip] = (n, seconds > 0 ? DateTime.UtcNow.AddSeconds(seconds) : DateTime.UtcNow);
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

    private static void PruneExpired()
    {
        var now = DateTime.UtcNow;
        foreach (var (ip, f) in Fails.Where(kv => kv.Value.UntilUtc <= now).ToList())
            Fails.Remove(ip);
    }
}
