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
                    using (var reader = new StreamReader(file))
                    {
                        var buffer = new char[8193];
                        int size = reader.ReadBlock(buffer, 0, buffer.Length);
                        var term = License.ReadVerifiedTerm(new String(buffer, 0, size), id, publicKey);
                        if (term == null || !seen.Add(id)) { skipped++; continue; }
                        terms.Add(term);
                    }
                }
                catch (IOException) { skipped++; }
                catch (UnauthorizedAccessException) { skipped++; }
            }
            return new SubscriptionRegistry(now, terms, skipped);
        }
    }
}
