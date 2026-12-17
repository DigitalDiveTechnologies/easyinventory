using System;
using System.Globalization;
using System.Security.Cryptography;
using System.Text;

namespace MYBUSINESS.CustomClasses
{
    // Two base64 fields: UTF-8 claims and their RSA/SHA-256 signature.
    public static class License
    {
        public static bool IsActive(string token, string customerId, string publicKeyXml, DateTimeOffset now)
        {
            if (String.IsNullOrWhiteSpace(token) || token.Length > 8192
                || String.IsNullOrWhiteSpace(customerId) || String.IsNullOrWhiteSpace(publicKeyXml))
                return false;

            try
            {
                string[] parts = token.Trim().Split('.');
                if (parts.Length != 2) return false;
                byte[] claims = Convert.FromBase64String(parts[0]);
                byte[] signature = Convert.FromBase64String(parts[1]);

                using (var rsa = new RSACryptoServiceProvider(new CspParameters(24)))
                {
                    rsa.PersistKeyInCsp = false;
                    rsa.FromXmlString(publicKeyXml);
                    if (!rsa.PublicOnly || rsa.KeySize < 2048
                        || !rsa.VerifyData(claims, CryptoConfig.MapNameToOID("SHA256"), signature))
                        return false;
                }

                string[] fields = new UTF8Encoding(false, true).GetString(claims).Split('|');
                long starts, expires;
                if (fields.Length != 4 || fields[0] != "inventory-license-v1"
                    || !String.Equals(fields[1], customerId, StringComparison.Ordinal)
                    || !Int64.TryParse(fields[2], NumberStyles.None, CultureInfo.InvariantCulture, out starts)
                    || !Int64.TryParse(fields[3], NumberStyles.None, CultureInfo.InvariantCulture, out expires))
                    return false;

                long instant = now.ToUnixTimeSeconds();
                return starts <= instant && instant < expires;
            }
            catch (FormatException) { return false; }
            catch (ArgumentException) { return false; }
            catch (CryptographicException) { return false; }
            catch (System.Xml.XmlException) { return false; }
        }
    }
}
