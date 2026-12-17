using System;
using System.Collections.Generic;
using System.IO;
using System.Security.Cryptography;
using System.Text;
using System.Web.Script.Serialization;

namespace MYBUSINESS.CustomClasses
{
    public sealed class OwnerPortalCredentials
    {
        public const int Iterations = 600000;
        public bool Enabled { get; set; }
        public string Username { get; set; }
        public string Salt { get; set; }
        public string PasswordHash { get; set; }
        public string RegistryPublicKey { get; set; }
        internal string Revision { get; private set; }

        public static OwnerPortalCredentials Load(string path)
        {
            try
            {
                using (var stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete))
                using (var reader = new StreamReader(stream, new UTF8Encoding(false, true)))
                {
                    var data = new char[16385];
                    int count = reader.ReadBlock(data, 0, data.Length);
                    if (count == data.Length) return null;
                    string json = new String(data, 0, count);
                    var config = new JavaScriptSerializer { MaxJsonLength = data.Length }.Deserialize<OwnerPortalCredentials>(json);
                    if (config == null || !config.Enabled || String.IsNullOrWhiteSpace(config.Username)
                        || config.Username.Length > 128 || String.IsNullOrWhiteSpace(config.RegistryPublicKey)
                        || Convert.FromBase64String(config.Salt ?? "").Length != 32
                        || Convert.FromBase64String(config.PasswordHash ?? "").Length != 32)
                        return null;
                    using (var sha = SHA256.Create())
                        config.Revision = Convert.ToBase64String(sha.ComputeHash(Encoding.UTF8.GetBytes(json)));
                    return config;
                }
            }
            catch (IOException) { return null; }
            catch (UnauthorizedAccessException) { return null; }
            catch (ArgumentException) { return null; }
            catch (FormatException) { return null; }
            catch (InvalidOperationException) { return null; }
        }

        public bool Verify(string username, string password)
        {
            if (username == null || username.Length > 128 || password == null || password.Length > 1024)
                return false;

            using (var sha = SHA256.Create())
            using (var kdf = new Rfc2898DeriveBytes(Encoding.UTF8.GetBytes(password),
                Convert.FromBase64String(Salt), Iterations, HashAlgorithmName.SHA256))
            {
                bool userOk = Equal(sha.ComputeHash(Encoding.UTF8.GetBytes(username)),
                    sha.ComputeHash(Encoding.UTF8.GetBytes(Username)));
                bool passwordOk = Equal(kdf.GetBytes(32), Convert.FromBase64String(PasswordHash));
                return userOk & passwordOk;
            }
        }

        private static bool Equal(byte[] left, byte[] right)
        {
            int result = 0;
            for (int i = 0; i < left.Length; i++) result |= left[i] ^ right[i];
            return result == 0;
        }
    }

    // Bounded per-worker fixed windows, including a global cap for rotating IPs.
    // Trust the server address only, not caller-supplied forwarding headers.
    internal static class OwnerPortalRateLimit
    {
        private static readonly object Gate = new object();
        private static readonly Dictionary<string, int> Attempts = new Dictionary<string, int>();
        private static DateTime windowStart;
        private static int total;

        internal static bool TryReserve(string address, DateTime now)
        {
            lock (Gate)
            {
                if (windowStart == default(DateTime) || now - windowStart >= TimeSpan.FromMinutes(5))
                {
                    Attempts.Clear();
                    total = 0;
                    windowStart = now;
                }
                if (total >= 30) return false;
                int attempts;
                address = address ?? "";
                Attempts.TryGetValue(address, out attempts);
                if (attempts >= 5) return false;
                Attempts[address] = attempts + 1;
                total++;
                return true;
            }
        }
    }
}
