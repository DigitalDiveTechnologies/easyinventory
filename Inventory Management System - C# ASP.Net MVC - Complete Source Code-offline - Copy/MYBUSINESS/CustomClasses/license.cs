using System;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;

namespace MYBUSINESS.CustomClasses
{
    public sealed class LicenseTerm
    {
        public LicenseTerm(string customerId, DateTimeOffset startsUtc, DateTimeOffset expiresUtc)
        {
            CustomerId = customerId;
            StartsUtc = startsUtc;
            ExpiresUtc = expiresUtc;
        }
        public string CustomerId { get; private set; }
        public DateTimeOffset StartsUtc { get; private set; }
        public DateTimeOffset ExpiresUtc { get; private set; }
        public bool IsActive(DateTimeOffset instant) { return StartsUtc <= instant && instant < ExpiresUtc; }
    }

    // Two base64 fields: UTF-8 claims and their RSA/SHA-256 signature.
    public static class License
    {
        public static bool IsActive(string token, string customerId, string publicKeyXml, DateTimeOffset now)
        {
            var term = ReadVerifiedTerm(token, customerId, publicKeyXml);
            return term != null && term.IsActive(now);
        }

        public static LicenseTerm ReadVerifiedTerm(string token, string customerId, string publicKeyXml)
        {
            if (String.IsNullOrWhiteSpace(token) || token.Length > 8192
                || String.IsNullOrWhiteSpace(customerId) || String.IsNullOrWhiteSpace(publicKeyXml))
                return null;

            try
            {
                string[] parts = token.Trim().Split('.');
                if (parts.Length != 2) return null;
                byte[] claims = Convert.FromBase64String(parts[0]);
                byte[] signature = Convert.FromBase64String(parts[1]);

                using (var rsa = new RSACryptoServiceProvider(new CspParameters(24)))
                {
                    rsa.PersistKeyInCsp = false;
                    rsa.FromXmlString(publicKeyXml);
                    if (!rsa.PublicOnly || rsa.KeySize < 2048
                        || !rsa.VerifyData(claims, CryptoConfig.MapNameToOID("SHA256"), signature))
                        return null;
                }

                string[] fields = new UTF8Encoding(false, true).GetString(claims).Split('|');
                long starts, expires;
                if (fields.Length != 4 || fields[0] != "inventory-license-v1"
                    || !String.Equals(fields[1], customerId, StringComparison.Ordinal)
                    || !Int64.TryParse(fields[2], NumberStyles.None, CultureInfo.InvariantCulture, out starts)
                    || !Int64.TryParse(fields[3], NumberStyles.None, CultureInfo.InvariantCulture, out expires))
                    return null;

                if (expires <= starts) return null;
                return new LicenseTerm(customerId, DateTimeOffset.FromUnixTimeSeconds(starts),
                    DateTimeOffset.FromUnixTimeSeconds(expires));
            }
            catch (FormatException) { return null; }
            catch (ArgumentException) { return null; }
            catch (CryptographicException) { return null; }
            catch (System.Xml.XmlException) { return null; }
        }
    }
}
