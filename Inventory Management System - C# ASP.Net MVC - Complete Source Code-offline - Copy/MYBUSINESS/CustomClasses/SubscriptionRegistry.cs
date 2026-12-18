using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;

namespace MYBUSINESS.CustomClasses
{
    public static class OwnerPortalAccess
    {
        public static bool Allows(bool https, string enabled, bool customerInstallation,
            string configuredEmployee, int? signedInEmployee)
        {
            int ownerId;
            return https && String.Equals(enabled, "true", StringComparison.Ordinal) && !customerInstallation
                && Int32.TryParse(configuredEmployee, NumberStyles.None, CultureInfo.InvariantCulture, out ownerId)
                && ownerId > 0 && signedInEmployee == ownerId;
        }
    }

    public sealed class SubscriptionRegistry
    {
        private static readonly Regex CustomerId = new Regex(@"\A[A-Za-z0-9][A-Za-z0-9_-]{0,63}\z", RegexOptions.CultureInvariant);

        private SubscriptionRegistry(DateTimeOffset now, List<LicenseTerm> terms, int skipped)
        {
            CheckedUtc = now;
            Terms = terms.OrderBy(t => t.ExpiresUtc).ThenBy(t => t.CustomerId, StringComparer.Ordinal).ToList().AsReadOnly();
            SkippedCount = skipped;
            ActiveCount = Terms.Count(t => t.IsActive(now));
            UpcomingCount = Terms.Count(t => t.StartsUtc > now);
            ExpiredCount = Terms.Count - ActiveCount - UpcomingCount;
        }

        public DateTimeOffset CheckedUtc { get; private set; }
        public IList<LicenseTerm> Terms { get; private set; }
        public int SkippedCount { get; private set; }
        public int ActiveCount { get; private set; }
        public int UpcomingCount { get; private set; }
        public int ExpiredCount { get; private set; }

        public static string Record(string folder, string publicKey, string id, string token,
            int months, string operation, DateTimeOffset now)
        {
            if (!CustomerId.IsMatch(id ?? "") || Regex.IsMatch(id, @"\A(CON|PRN|AUX|NUL|COM[0-9]|LPT[0-9])\z",
                RegexOptions.IgnoreCase | RegexOptions.CultureInvariant))
                return "Enter a valid non-reserved customer ID.";
            if (operation != "add" && operation != "renew") return "Choose Add or Renew.";
            if (months != 1 && months != 2 && months != 3 && months != 6 && months != 12)
                return "Choose a supported calendar term.";
            var next = License.ReadVerifiedTerm(token, id, publicKey);
            if (next == null) return "Check the signed file, issuer and exact customer ID.";

            string target = Path.Combine(folder, id + ".license");
            // Serialize the comparison and replacement across IIS workers.
            using (new FileStream(Path.Combine(folder, "registry.lock"), FileMode.OpenOrCreate,
                FileAccess.Write, FileShare.None))
            {
                var basis = next.StartsUtc;
                if (operation == "renew")
                {
                    if (!File.Exists(target)) return "No matching record to renew.";
                    var old = ReadFile(target, id, publicKey);
                    if (old == null) return "Existing record cannot be verified. Check the registry.";
                    if (next.ExpiresUtc <= now || next.ExpiresUtc <= old.ExpiresUtc)
                        return "Renewal must extend coverage beyond the current expiry and today.";
                    if (next.StartsUtc == old.StartsUtc) basis = old.ExpiresUtc;
                    else if (old.ExpiresUtc > now || next.StartsUtc < old.ExpiresUtc || next.StartsUtc > now)
                        return "Check the renewal start against the current record.";
                }
                else if (File.Exists(target)) return "Already recorded. Choose Renew for an extension.";

                if (basis.Year > 9998 || basis.AddMonths(months) != next.ExpiresUtc)
                    return "Signed dates do not match the selected calendar term.";

                string temp = Path.Combine(folder, Guid.NewGuid().ToString("N") + ".tmp");
                try
                {
                    File.WriteAllText(temp, token.Trim());
                    if (operation == "renew") File.Replace(temp, target, null);
                    else File.Move(temp, target);
                }
                finally { File.Delete(temp); }
                return "Recorded " + id + " in the registry only. Customer installation unchanged.";
            }
        }

        private static LicenseTerm ReadFile(string path, string id, string publicKey)
        {
            using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete))
            using (var reader = new StreamReader(stream))
            {
                var buffer = new char[8193];
                int size = reader.ReadBlock(buffer, 0, buffer.Length);
                return License.ReadVerifiedTerm(new String(buffer, 0, size), id, publicKey);
            }
        }

        public static SubscriptionRegistry Load(string folder, string publicKey, DateTimeOffset now)
        {
            var terms = new List<LicenseTerm>();
            var seen = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            int skipped = 0;
            foreach (var file in Directory.EnumerateFiles(folder, "*.license", SearchOption.TopDirectoryOnly))
            {
                string id = Path.GetFileNameWithoutExtension(file);
                if (!CustomerId.IsMatch(id)) { skipped++; continue; }
                try
                {
                    var term = ReadFile(file, id, publicKey);
                    if (term == null || !seen.Add(id)) { skipped++; continue; }
                    terms.Add(term);
                }
                catch (IOException) { skipped++; }
                catch (UnauthorizedAccessException) { skipped++; }
            }
            return new SubscriptionRegistry(now, terms, skipped);
        }
    }
}
