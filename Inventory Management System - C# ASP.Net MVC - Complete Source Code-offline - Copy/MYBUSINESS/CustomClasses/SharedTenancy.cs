using System;
using System.Collections.Generic;
using System.Configuration;
using System.Data;
using System.Data.Common;
using System.Data.Entity.Core.EntityClient;
using System.Data.Entity.Infrastructure.Interception;
using System.Data.SqlClient;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Web;
using System.Web.Script.Serialization;

namespace MYBUSINESS.CustomClasses
{
    // Shared-database tenancy. Off unless Inventory.LicensingMode=Shared.
    // Tenant comes only from the authenticated session. SQL Server RLS is the
    // central leak barrier; a missed controller filter cannot return another org.
    public static class SharedTenancy
    {
        public const string SessionKey = "Inventory.Customer";
        const string ContextKey = "InventoryTenant";
        const string PolicyItem = "Inventory.Policy";
        static readonly Regex TenantId = new Regex(@"\A[a-z][a-z0-9_-]{1,39}\z", RegexOptions.CultureInvariant);
        static readonly Regex LoginName = new Regex(@"\A[A-Za-z0-9][A-Za-z0-9._-]{2,49}\z", RegexOptions.CultureInvariant);

        public static bool Enabled
        {
            get { return ConfigurationManager.AppSettings["Inventory.LicensingMode"] == "Shared"; }
        }

        public static void Register()
        {
            DbInterception.Add(new TenantInterceptor());
        }

        public static string CurrentTenant()
        {
            if (!Enabled) return null;
            var context = HttpContext.Current;
            if (context == null || context.Session == null) return null;
            var employee = context.Session["CurrentUser"] as MYBUSINESS.Models.Employee;
            var id = context.Session[SessionKey] as string;
            if (employee == null || employee.IsActive != 1 || String.IsNullOrEmpty(employee.Login) || String.IsNullOrEmpty(id))
                return null;
            string mapped;
            return DirectoryMap().TryGetValue(employee.Login, out mapped) && mapped == id ? id : null;
        }

        public static IDictionary<string, string> DirectoryMap()
        {
            var users = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            using (var db = Open())
            using (var cmd = new SqlCommand(@"SELECT Login, TenantId FROM dbo.InventoryDirectory WHERE Login IS NOT NULL", db))
            using (var row = cmd.ExecuteReader())
            {
                while (row.Read())
                {
                    var login = row.GetString(0).Trim();
                    var tenant = row.GetString(1);
                    if (users.ContainsKey(login)) throw new ConfigurationErrorsException("Ambiguous employee mapping.");
                    users.Add(login, tenant);
                }
            }
            return users;
        }

        public static List<Policy> History(string id)
        {
            var rows = new List<Policy>();
            using (var db = Open())
            using (var cmd = new SqlCommand(@"SELECT Revision, Grants, Package, Blocked, Expiry, GraceDays, Business, Contact, Actor, Event, Changed
                FROM dbo.InventoryPolicy WHERE TenantId=@id ORDER BY Revision", db))
            {
                cmd.Parameters.Add("@id", SqlDbType.VarChar, 40).Value = id;
                using (var row = cmd.ExecuteReader())
                {
                    while (row.Read())
                    {
                        rows.Add(new Policy
                        {
                            Schema = 1,
                            Customer = id,
                            Revision = row.GetInt32(0),
                            Grants = row.GetString(1),
                            Package = row.IsDBNull(2) ? null : row.GetString(2),
                            Blocked = row.GetBoolean(3),
                            Expiry = row.GetInt64(4),
                            GraceDays = row.IsDBNull(5) ? (int?)null : row.GetInt32(5),
                            Business = row.IsDBNull(6) ? null : row.GetString(6),
                            Contact = row.IsDBNull(7) ? null : row.GetString(7),
                            Actor = row.GetString(8),
                            Event = row.GetString(9),
                            Changed = row.GetInt64(10)
                        });
                    }
                }
            }
            return rows;
        }

        public static List<OrgRow> Organizations()
        {
            var list = new List<OrgRow>();
            using (var db = Open())
            using (var cmd = new SqlCommand(@"SELECT o.TenantId, o.Name, o.AdminLogin, o.Contact, o.SetupDeadline,
                    CASE WHEN o.Verifier IS NULL THEN 0 ELSE 1 END
                FROM dbo.InventoryOrg o ORDER BY o.Name, o.TenantId", db))
            using (var row = cmd.ExecuteReader())
            {
                while (row.Read())
                {
                    list.Add(new OrgRow
                    {
                        TenantId = row.GetString(0),
                        Name = row.GetString(1),
                        AdminLogin = row.GetString(2),
                        Contact = row.GetString(3),
                        SetupDeadline = row.IsDBNull(4) ? (DateTime?)null : row.GetDateTime(4),
                        SetupComplete = row.GetInt32(5) == 1,
                        Policy = History(row.GetString(0)).LastOrDefault()
                    });
                }
            }
            return list;
        }

        public static string Create(string name, string tenant, string login, string contact, string[] grants,
            int amount, string unit, string actor)
        {
            name = (name ?? "").Trim();
            tenant = (tenant ?? "").Trim().ToLowerInvariant();
            login = (login ?? "").Trim();
            contact = (contact ?? "").Trim();
            var csv = String.Join(",", grants ?? new string[0]);
            if (name.Length < 1 || name.Length > 120) return "Enter an organization name.";
            if (!TenantId.IsMatch(tenant)) return "Use a short customer ID: lowercase letters, numbers, hyphen or underscore.";
            if (!LoginName.IsMatch(login)) return "Use an admin login of 3–50 letters, numbers, dots, underscores or hyphens.";
            if (contact.Length < 3 || contact.Length > 254) return "Enter a contact email or phone.";
            if (!Feature.Valid(csv)) return "Select View before other actions. Payments need Sales. Combined reports need Sales and Purchases. Dashboard also needs Products, Customers and Suppliers.";
            long expiry;
            if (!TryExpiry(DateTimeOffset.UtcNow, amount, unit, out expiry)) return "Choose up to 3650 days, 120 months or 10 years.";

            var token = NewToken();
            using (var db = Open())
            using (var tx = db.BeginTransaction())
            {
                if (Exists(db, tx, "SELECT 1 FROM dbo.InventoryOrg WHERE TenantId=@id OR AdminLogin=@login", tenant, login) ||
                    Exists(db, tx, "SELECT 1 FROM dbo.InventoryDirectory WHERE Login=@login", tenant, login))
                    return "That customer ID or admin login is already used.";

                using (var cmd = new SqlCommand(@"INSERT dbo.InventoryOrg(TenantId,Name,AdminLogin,Contact,SetupDigest,SetupDeadline,Created)
                    VALUES(@id,@name,@login,@contact,@digest,DATEADD(minute,30,SYSUTCDATETIME()),SYSUTCDATETIME())", db, tx))
                {
                    cmd.Parameters.Add("@id", SqlDbType.VarChar, 40).Value = tenant;
                    cmd.Parameters.Add("@name", SqlDbType.NVarChar, 120).Value = name;
                    cmd.Parameters.Add("@login", SqlDbType.VarChar, 50).Value = login;
                    cmd.Parameters.Add("@contact", SqlDbType.VarChar, 254).Value = contact;
                    cmd.Parameters.Add("@digest", SqlDbType.Binary, 32).Value = Digest(token);
                    cmd.ExecuteNonQuery();
                }

                SetTenant(db, tx, tenant);
                Exec(db, tx, "INSERT dbo.Department(Id,Name,TenantId) VALUES(1,'Administration',@id)", tenant);
                Exec(db, tx, "INSERT dbo.Location(Id,Name,TenantId) VALUES(1,'Main',@id)", tenant);
                Exec(db, tx, "INSERT dbo.MyBusinessInfo(Id,BizName,TenantId) VALUES(1,@name,@id)", tenant, name);
                ClearTenant(db, tx);

                using (var cmd = new SqlCommand(@"INSERT dbo.InventoryPolicy(TenantId,Revision,Grants,Blocked,Expiry,GraceDays,Business,Contact,Actor,Event,Changed)
                    VALUES(@id,1,@grants,0,@expiry,7,@name,@contact,@actor,'Issue',@changed)", db, tx))
                {
                    cmd.Parameters.Add("@id", SqlDbType.VarChar, 40).Value = tenant;
                    cmd.Parameters.Add("@grants", SqlDbType.VarChar, 2048).Value = csv;
                    cmd.Parameters.Add("@expiry", SqlDbType.BigInt).Value = expiry;
                    cmd.Parameters.Add("@name", SqlDbType.NVarChar, 120).Value = name;
                    cmd.Parameters.Add("@contact", SqlDbType.VarChar, 254).Value = contact;
                    cmd.Parameters.Add("@actor", SqlDbType.NVarChar, 128).Value = actor;
                    cmd.Parameters.Add("@changed", SqlDbType.BigInt).Value = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                    cmd.ExecuteNonQuery();
                }
                tx.Commit();
            }
            return "CREATED:" + tenant + "." + token;
        }

        public static string Apply(string id, string operation, string[] grants, int amount, string unit, string actor)
        {
            var history = History(id);
            var old = history.LastOrDefault();
            if (old == null) return "Unknown customer.";
            var nextGrants = old.Grants;
            var blocked = old.Blocked;
            var expiry = old.Expiry;
            var ev = operation;
            if (operation == "Permissions")
            {
                nextGrants = String.Join(",", grants ?? new string[0]);
                if (!Feature.Valid(nextGrants)) return "Select View before other actions.";
                if (nextGrants == old.Grants) return "Permissions unchanged.";
            }
            else if (operation == "Renew")
            {
                var start = old.End > DateTimeOffset.UtcNow ? old.End : DateTimeOffset.UtcNow;
                long next;
                if (!TryExpiry(start, amount, unit, out next)) return "Choose a valid renewal length.";
                expiry = next;
                ev = "Renew " + amount + " " + unit;
            }
            else if (operation == "Block" && !old.Blocked) blocked = true;
            else if (operation == "Unblock" && old.Blocked) blocked = false;
            else return "Invalid operation.";

            using (var db = Open())
            using (var cmd = new SqlCommand(@"INSERT dbo.InventoryPolicy(TenantId,Revision,Grants,Package,Blocked,Expiry,GraceDays,Business,Contact,Actor,Event,Changed)
                VALUES(@id,@rev,@grants,@package,@blocked,@expiry,@grace,@business,@contact,@actor,@event,@changed)", db))
            {
                cmd.Parameters.Add("@id", SqlDbType.VarChar, 40).Value = id;
                cmd.Parameters.Add("@rev", SqlDbType.Int).Value = old.Revision + 1;
                cmd.Parameters.Add("@grants", SqlDbType.VarChar, 2048).Value = nextGrants;
                cmd.Parameters.Add("@package", SqlDbType.VarChar, 40).Value = (object)old.Package ?? DBNull.Value;
                cmd.Parameters.Add("@blocked", SqlDbType.Bit).Value = blocked;
                cmd.Parameters.Add("@expiry", SqlDbType.BigInt).Value = expiry;
                cmd.Parameters.Add("@grace", SqlDbType.Int).Value = (object)old.GraceDays ?? DBNull.Value;
                cmd.Parameters.Add("@business", SqlDbType.NVarChar, 120).Value = (object)old.Business ?? DBNull.Value;
                cmd.Parameters.Add("@contact", SqlDbType.VarChar, 254).Value = (object)old.Contact ?? DBNull.Value;
                cmd.Parameters.Add("@actor", SqlDbType.NVarChar, 128).Value = actor;
                cmd.Parameters.Add("@event", SqlDbType.NVarChar, 80).Value = ev;
                cmd.Parameters.Add("@changed", SqlDbType.BigInt).Value = DateTimeOffset.UtcNow.ToUnixTimeSeconds();
                cmd.ExecuteNonQuery();
            }
            return id + " · " + ev + " saved.";
        }

        public static bool Activate(string tenant, string token, string password, string confirmation)
        {
            if (!TenantId.IsMatch(tenant ?? "") || String.IsNullOrEmpty(token) || password == null ||
                password != confirmation || password.Length < 14 || password.Length > 128) return false;
            var salt = new byte[32];
            using (var random = RandomNumberGenerator.Create()) random.GetBytes(salt);
            var verifier = Derive(password, salt);
            using (var db = Open())
            using (var tx = db.BeginTransaction())
            {
                string login, name;
                using (var cmd = new SqlCommand(@"SELECT AdminLogin, Name FROM dbo.InventoryOrg WITH (UPDLOCK,HOLDLOCK)
                    WHERE TenantId=@id AND Verifier IS NULL AND SetupDeadline>SYSUTCDATETIME() AND SetupDigest=@digest", db, tx))
                {
                    cmd.Parameters.Add("@id", SqlDbType.VarChar, 40).Value = tenant;
                    cmd.Parameters.Add("@digest", SqlDbType.Binary, 32).Value = Digest(token);
                    using (var row = cmd.ExecuteReader())
                    {
                        if (!row.Read()) return false;
                        login = row.GetString(0);
                        name = row.GetString(1);
                    }
                }
                SetTenant(db, tx, tenant);
                using (var cmd = new SqlCommand(@"IF NOT EXISTS (SELECT 1 FROM dbo.Employee WHERE Login=@login)
                    INSERT dbo.Employee(Id,FirstName,LastName,Login,Password,EmployeeTypeId,RightId,DepartmentId,IsActive,CreateDate,TenantId,bizId)
                    VALUES(1,'Inventory','Admin',@login,@marker,1,1,1,1,SYSUTCDATETIME(),@id,@id)", db, tx))
                {
                    cmd.Parameters.Add("@login", SqlDbType.VarChar, 50).Value = login;
                    cmd.Parameters.Add("@marker", SqlDbType.VarChar, 50).Value = TenantEnrollment.Marker;
                    cmd.Parameters.Add("@id", SqlDbType.VarChar, 40).Value = tenant;
                    cmd.ExecuteNonQuery();
                }
                ClearTenant(db, tx);
                using (var cmd = new SqlCommand(@"UPDATE dbo.InventoryOrg SET Salt=@salt, Verifier=@hash, SetupDigest=NULL, SetupDeadline=NULL
                    WHERE TenantId=@id AND Verifier IS NULL", db, tx))
                {
                    cmd.Parameters.Add("@salt", SqlDbType.Binary, 32).Value = salt;
                    cmd.Parameters.Add("@hash", SqlDbType.Binary, 32).Value = verifier;
                    cmd.Parameters.Add("@id", SqlDbType.VarChar, 40).Value = tenant;
                    if (cmd.ExecuteNonQuery() != 1) return false;
                }
                tx.Commit();
            }
            return true;
        }

        public static bool ChangePassword(string login, string oldPassword, string newPassword, string confirmation)
        {
            if (String.IsNullOrWhiteSpace(login) || oldPassword == null || newPassword == null ||
                newPassword != confirmation || newPassword.Length < 1 || newPassword.Length > 128)
                return false;
            using (var db = Open())
            {
                string tenant;
                using (var cmd = new SqlCommand("SELECT TenantId FROM dbo.InventoryDirectory WHERE Login=@login", db))
                {
                    cmd.Parameters.Add("@login", SqlDbType.VarChar, 50).Value = login.Trim();
                    tenant = cmd.ExecuteScalar() as string;
                }
                if (tenant == null) return false;

                bool adminVerifier = false;
                byte[] salt = null, verifier = null;
                using (var cmd = new SqlCommand("SELECT AdminLogin, Salt, Verifier FROM dbo.InventoryOrg WHERE TenantId=@id", db))
                {
                    cmd.Parameters.Add("@id", SqlDbType.VarChar, 40).Value = tenant;
                    using (var row = cmd.ExecuteReader())
                    {
                        if (row.Read() && String.Equals(row.GetString(0), login.Trim(), StringComparison.OrdinalIgnoreCase)
                            && !row.IsDBNull(1) && !row.IsDBNull(2))
                        {
                            adminVerifier = true;
                            salt = (byte[])row[1];
                            verifier = (byte[])row[2];
                        }
                    }
                }

                if (adminVerifier)
                {
                    if (newPassword.Length < 14 || !FixedEquals(Derive(oldPassword, salt), verifier)) return false;
                    var nextSalt = new byte[32];
                    using (var random = RandomNumberGenerator.Create()) random.GetBytes(nextSalt);
                    var nextVerifier = Derive(newPassword, nextSalt);
                    using (var cmd = new SqlCommand(@"UPDATE dbo.InventoryOrg SET Salt=@salt, Verifier=@hash
                        WHERE TenantId=@id AND AdminLogin=@login", db))
                    {
                        cmd.Parameters.Add("@salt", SqlDbType.Binary, 32).Value = nextSalt;
                        cmd.Parameters.Add("@hash", SqlDbType.Binary, 32).Value = nextVerifier;
                        cmd.Parameters.Add("@id", SqlDbType.VarChar, 40).Value = tenant;
                        cmd.Parameters.Add("@login", SqlDbType.VarChar, 50).Value = login.Trim();
                        return cmd.ExecuteNonQuery() == 1;
                    }
                }

                SetTenant(db, null, tenant);
                using (var cmd = new SqlCommand("SELECT Password FROM dbo.Employee WHERE Login=@login AND TenantId=@id AND IsActive=1", db))
                {
                    cmd.Parameters.Add("@login", SqlDbType.VarChar, 50).Value = login.Trim();
                    cmd.Parameters.Add("@id", SqlDbType.VarChar, 40).Value = tenant;
                    var stored = cmd.ExecuteScalar() as string;
                    if (stored == null || stored != MYBUSINESS.Models.Encryption.Encrypt(oldPassword, "d3A#")) return false;
                }
                var encoded = MYBUSINESS.Models.Encryption.Encrypt(newPassword, "d3A#");
                if (encoded == null || encoded.Length > 50) return false;
                using (var cmd = new SqlCommand("UPDATE dbo.Employee SET Password=@password WHERE Login=@login AND TenantId=@id AND IsActive=1", db))
                {
                    cmd.Parameters.Add("@password", SqlDbType.VarChar, 50).Value = encoded;
                    cmd.Parameters.Add("@login", SqlDbType.VarChar, 50).Value = login.Trim();
                    cmd.Parameters.Add("@id", SqlDbType.VarChar, 40).Value = tenant;
                    return cmd.ExecuteNonQuery() == 1;
                }
            }
        }

        public static bool TryLogin(string login, string password, out MYBUSINESS.Models.Employee employee, out string tenant)
        {
            employee = null;
            tenant = null;
            if (String.IsNullOrWhiteSpace(login) || password == null || password.Length > 128) return false;
            using (var db = Open())
            {
                using (var cmd = new SqlCommand("SELECT TenantId FROM dbo.InventoryDirectory WHERE Login=@login", db))
                {
                    cmd.Parameters.Add("@login", SqlDbType.VarChar, 50).Value = login.Trim();
                    tenant = cmd.ExecuteScalar() as string;
                }
                if (tenant == null) return false;

                bool adminVerified = false;
                using (var cmd = new SqlCommand("SELECT AdminLogin, Salt, Verifier FROM dbo.InventoryOrg WHERE TenantId=@id", db))
                {
                    cmd.Parameters.Add("@id", SqlDbType.VarChar, 40).Value = tenant;
                    using (var row = cmd.ExecuteReader())
                    {
                        if (row.Read() && String.Equals(row.GetString(0), login.Trim(), StringComparison.OrdinalIgnoreCase)
                            && !row.IsDBNull(1) && !row.IsDBNull(2))
                        {
                            if (!FixedEquals(Derive(password, (byte[])row[1]), (byte[])row[2])) return false;
                            adminVerified = true;
                        }
                    }
                }
                SetTenant(db, null, tenant);
                if (!adminVerified)
                {
                    using (var cmd = new SqlCommand("SELECT Password FROM dbo.Employee WHERE Login=@login AND TenantId=@id AND IsActive=1", db))
                    {
                        cmd.Parameters.Add("@login", SqlDbType.VarChar, 50).Value = login.Trim();
                        cmd.Parameters.Add("@id", SqlDbType.VarChar, 40).Value = tenant;
                        var stored = cmd.ExecuteScalar() as string;
                        if (stored == null || stored != MYBUSINESS.Models.Encryption.Encrypt(password, "d3A#")) return false;
                    }
                }
                var policy = History(tenant).LastOrDefault();
                if (policy == null || !policy.Access) return false;
                SetTenant(db, null, tenant);
                using (var cmd = new SqlCommand(@"SELECT Id, FirstName, LastName, Login, EmployeeTypeId, RightId, DepartmentId, IsActive
                    FROM dbo.Employee WHERE Login=@login AND TenantId=@id AND IsActive=1", db))
                {
                    cmd.Parameters.Add("@login", SqlDbType.VarChar, 50).Value = login.Trim();
                    cmd.Parameters.Add("@id", SqlDbType.VarChar, 40).Value = tenant;
                    using (var row = cmd.ExecuteReader())
                    {
                        if (!row.Read()) return false;
                        employee = new MYBUSINESS.Models.Employee
                        {
                            Id = row.GetInt32(0),
                            FirstName = row.IsDBNull(1) ? null : row.GetString(1),
                            LastName = row.IsDBNull(2) ? null : row.GetString(2),
                            Login = row.GetString(3),
                            EmployeeTypeId = row.GetDecimal(4),
                            RightId = row.IsDBNull(5) ? (decimal?)null : row.GetDecimal(5),
                            DepartmentId = row.GetInt32(6),
                            IsActive = row.IsDBNull(7) ? (decimal?)null : row.GetDecimal(7)
                        };
                    }
                }
            }
            return employee != null;
        }

        public static bool Can(string grant)
        {
            var policy = HttpContext.Current.Items[PolicyItem] as Policy;
            return policy != null && policy.Has(grant);
        }

        public static bool Authorize(string controller, string action)
        {
            var context = HttpContext.Current;
            if (!context.Request.IsSecureConnection) return false;
            if (controller == "UserManagement" && (action == "Login" || action == "Logout")) return true;
            var id = CurrentTenant();
            if (id == null) return false;
            var policy = History(id).LastOrDefault();
            if (policy == null || !policy.AllowsMethod(context.Request.HttpMethod)) return false;
            context.Items[PolicyItem] = policy;
            if (controller == "UserManagement" && action == "Workspace") return true;
            if (controller == "Employees" && action == "Edit") return true;
            if (controller == "InventoryMobile")
            {
                switch (action)
                {
                    case "SessionInfo": return true;
                    case "Products": return policy.Has("products.View");
                    case "Stock": return policy.Has("stock.View");
                    case "Sales": return policy.Has("sales.View");
                    default: return false;
                }
            }
            var feature = Feature.Catalog.SingleOrDefault(f => f.Controller == controller);
            if (feature == null) return false;
            string grant;
            switch (action)
            {
                case "Index": case "Details": case "SearchData": case "SearchProduct":
                case "Summary": case "FilterIndex": case "GetPreviousBalance":
                case "PerMonthSale": case "PerMonthPurchase": case "CustomerWiseSale":
                case "FilterCustomerWiseSale": case "ProductWiseSale": case "FilterProductWiseSale":
                    grant = "View"; break;
                case "Create": grant = "Add"; break;
                case "Edit": grant = "Edit"; break;
                case "Delete": case "DeleteConfirmed": grant = "Delete"; break;
                case "PrintSO2": grant = "Export"; break;
                case "PrintSO3": grant = "Print"; break;
                default: return false;
            }
            return policy.Has(feature.Id + "." + grant);
        }

        internal static SqlConnection Open()
        {
            var raw = ConfigurationManager.ConnectionStrings["BusinessContext"].ConnectionString;
            string provider = raw;
            if (raw.IndexOf("metadata=", StringComparison.OrdinalIgnoreCase) >= 0)
                provider = new EntityConnectionStringBuilder(raw).ProviderConnectionString;
            var db = new SqlConnection(provider);
            db.Open();
            ClearTenant(db, null);
            return db;
        }

        static void SetTenant(SqlConnection db, SqlTransaction tx, string tenant)
        {
            using (var cmd = new SqlCommand("EXEC sys.sp_set_session_context @key=N'InventoryTenant', @value=@v, @read_only=0", db, tx))
            {
                cmd.Parameters.Add("@v", SqlDbType.NVarChar, 50).Value = (object)tenant ?? DBNull.Value;
                cmd.ExecuteNonQuery();
            }
        }

        static void ClearTenant(SqlConnection db, SqlTransaction tx)
        {
            SetTenant(db, tx, null);
        }

        static bool Exists(SqlConnection db, SqlTransaction tx, string sql, string tenant, string login)
        {
            using (var cmd = new SqlCommand(sql, db, tx))
            {
                cmd.Parameters.Add("@id", SqlDbType.VarChar, 40).Value = tenant;
                cmd.Parameters.Add("@login", SqlDbType.VarChar, 50).Value = login;
                return cmd.ExecuteScalar() != null;
            }
        }

        static void Exec(SqlConnection db, SqlTransaction tx, string sql, string tenant, string name = null)
        {
            using (var cmd = new SqlCommand(sql, db, tx))
            {
                cmd.Parameters.Add("@id", SqlDbType.VarChar, 40).Value = tenant;
                if (name != null) cmd.Parameters.Add("@name", SqlDbType.NVarChar, 500).Value = name;
                cmd.ExecuteNonQuery();
            }
        }

        static bool TryExpiry(DateTimeOffset start, int amount, string unit, out long expiry)
        {
            expiry = 0;
            DateTimeOffset end;
            if (amount < 1) return false;
            if (unit == "days" && amount <= 3650) end = start.AddDays(amount);
            else if (unit == "months" && amount <= 120) end = start.AddMonths(amount);
            else if (unit == "years" && amount <= 10) end = start.AddYears(amount);
            else return false;
            if (end > DateTimeOffset.UtcNow.AddYears(20)) return false;
            expiry = end.ToUnixTimeSeconds();
            return true;
        }

        static string NewToken()
        {
            var bytes = new byte[33];
            using (var random = RandomNumberGenerator.Create()) random.GetBytes(bytes);
            return Convert.ToBase64String(bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_');
        }

        static byte[] Digest(string token)
        {
            using (var sha = SHA256.Create()) return sha.ComputeHash(Encoding.UTF8.GetBytes(token ?? ""));
        }

        static byte[] Derive(string password, byte[] salt)
        {
            using (var kdf = new Rfc2898DeriveBytes(Encoding.UTF8.GetBytes(password), salt, 600000, HashAlgorithmName.SHA256))
                return kdf.GetBytes(32);
        }

        static bool FixedEquals(byte[] a, byte[] b)
        {
            if (a == null || b == null || a.Length != b.Length) return false;
            int d = 0;
            for (int i = 0; i < a.Length; i++) d |= a[i] ^ b[i];
            return d == 0;
        }

        public sealed class OrgRow
        {
            public string TenantId, Name, AdminLogin, Contact;
            public DateTime? SetupDeadline;
            public bool SetupComplete;
            public Policy Policy;
        }

        sealed class TenantInterceptor : IDbConnectionInterceptor
        {
            public void Opened(DbConnection connection, DbConnectionInterceptionContext interceptionContext)
            {
                if (!Enabled) return;
                Apply(connection);
            }
            public void BeginningTransaction(DbConnection connection, BeginTransactionInterceptionContext interceptionContext) { }
            public void BeganTransaction(DbConnection connection, BeginTransactionInterceptionContext interceptionContext) { }
            public void Closing(DbConnection connection, DbConnectionInterceptionContext interceptionContext)
            {
                if (!Enabled || connection.State != ConnectionState.Open) return;
                Apply(connection, true);
            }
            public void Closed(DbConnection connection, DbConnectionInterceptionContext interceptionContext) { }
            public void ConnectionStringGetting(DbConnection connection, DbConnectionInterceptionContext<string> interceptionContext) { }
            public void ConnectionStringGot(DbConnection connection, DbConnectionInterceptionContext<string> interceptionContext) { }
            public void ConnectionStringSetting(DbConnection connection, DbConnectionPropertyInterceptionContext<string> interceptionContext) { }
            public void ConnectionStringSet(DbConnection connection, DbConnectionPropertyInterceptionContext<string> interceptionContext) { }
            public void ConnectionTimeoutGetting(DbConnection connection, DbConnectionInterceptionContext<int> interceptionContext) { }
            public void ConnectionTimeoutGot(DbConnection connection, DbConnectionInterceptionContext<int> interceptionContext) { }
            public void DatabaseGetting(DbConnection connection, DbConnectionInterceptionContext<string> interceptionContext) { }
            public void DatabaseGot(DbConnection connection, DbConnectionInterceptionContext<string> interceptionContext) { }
            public void DataSourceGetting(DbConnection connection, DbConnectionInterceptionContext<string> interceptionContext) { }
            public void DataSourceGot(DbConnection connection, DbConnectionInterceptionContext<string> interceptionContext) { }
            public void Disposing(DbConnection connection, DbConnectionInterceptionContext interceptionContext) { }
            public void Disposed(DbConnection connection, DbConnectionInterceptionContext interceptionContext) { }
            public void EnlistingTransaction(DbConnection connection, EnlistTransactionInterceptionContext interceptionContext) { }
            public void EnlistedTransaction(DbConnection connection, EnlistTransactionInterceptionContext interceptionContext) { }
            public void Opening(DbConnection connection, DbConnectionInterceptionContext interceptionContext) { }
            public void ServerVersionGetting(DbConnection connection, DbConnectionInterceptionContext<string> interceptionContext) { }
            public void ServerVersionGot(DbConnection connection, DbConnectionInterceptionContext<string> interceptionContext) { }
            public void StateGetting(DbConnection connection, DbConnectionInterceptionContext<ConnectionState> interceptionContext) { }
            public void StateGot(DbConnection connection, DbConnectionInterceptionContext<ConnectionState> interceptionContext) { }

            static void Apply(DbConnection connection, bool clear = false)
            {
                var sql = connection as SqlConnection;
                if (sql == null) return;
                SetContext(sql, null);
                if (clear) return;
                var tenant = CurrentTenant();
                if (tenant != null) SetContext(sql, tenant);
            }

            static void SetContext(SqlConnection sql, string tenant)
            {
                using (var cmd = sql.CreateCommand())
                {
                    cmd.CommandText = "EXEC sys.sp_set_session_context @key=N'InventoryTenant', @value=@v, @read_only=0";
                    cmd.Parameters.Add("@v", SqlDbType.NVarChar, 50).Value = (object)tenant ?? DBNull.Value;
                    cmd.ExecuteNonQuery();
                }
            }
        }
    }
}
