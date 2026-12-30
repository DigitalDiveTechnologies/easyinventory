using System;
using System.Configuration;
using System.Data;
using System.Data.Entity.Core.EntityClient;
using System.Data.SqlClient;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using System.Web.Security;

namespace MYBUSINESS.CustomClasses
{
    // One operator-reserved login per fresh catalog. No browser connection strings.
    public static partial class TenantEnrollment
    {
        const string Prefix = "Inventory.Enrollment.";
        const string Purpose = "Inventory.Enrollment.1";
        internal const string Marker = "!managed-v1";

        public static bool Enabled(string id)
        {
            return ManagedInventory.Enabled && (ConfigurationManager.AppSettings[Prefix + id] != null || CustomerJob.Ready(id)!=null);
        }

        public static string ReservedLogin(string id)
        {
            return Enabled(id) ? ManagedInventory.DirectoryMap().Single(x => x.Value == id).Key : null;
        }

        internal static Guid CatalogId(string id)
        {
            var job=CustomerJob.Ready(id);
            if (job!=null) return job.Pin;
            Guid guid;
            if (!Guid.TryParseExact(ConfigurationManager.AppSettings[Prefix + id], "D", out guid) || guid == Guid.Empty)
                throw new ConfigurationErrorsException("Invalid enrollment binding.");
            return guid;
        }

        static SqlConnection Open(string id)
        {
            var entity = new EntityConnectionStringBuilder(CustomerJob.Ready(id)==null ?
                ConfigurationManager.ConnectionStrings["Inventory." + id].ConnectionString : CustomerJob.Connection(id));
            var sql = new SqlConnectionStringBuilder(entity.ProviderConnectionString);
            var connection = new SqlConnection(sql.ConnectionString);
            try
            {
                connection.Open();
                using (var cmd = connection.CreateCommand())
                {
                    cmd.CommandText = "SELECT service_broker_guid FROM sys.databases WHERE database_id=DB_ID() AND database_id>4";
                    if (!String.Equals(connection.Database, sql.InitialCatalog, StringComparison.Ordinal) ||
                        !CatalogId(id).Equals(cmd.ExecuteScalar())) throw new InvalidOperationException("Catalog mismatch.");
                }
                return connection;
            }
            catch { connection.Dispose(); throw; }
        }

        static SqlCommand Command(SqlConnection db, string id, string text, SqlTransaction transaction = null)
        {
            var cmd = new SqlCommand(text, db, transaction);
            cmd.Parameters.Add("@id", SqlDbType.VarChar, 64).Value = id;
            cmd.Parameters.Add("@login", SqlDbType.VarChar, 50).Value = ReservedLogin(id);
            return cmd;
        }

        const string Match = "Slot=1 AND TenantId COLLATE Latin1_General_100_BIN2=@id AND AdminLogin COLLATE Latin1_General_100_BIN2=@login";

        internal static byte[] Read(string id, out int revision)
        {
            using (var db = Open(id))
            using (var cmd = Command(db, id, "SELECT PolicyBytes,Revision FROM dbo.InventoryEnrollment WHERE " + Match))
            using (var row = cmd.ExecuteReader())
            {
                if (!row.Read()) throw new InvalidOperationException("Enrollment not prepared.");
                revision = (int)row[1];
                if (row.IsDBNull(0)) return null;
                return MachineKey.Unprotect((byte[])row[0], Purpose, id, CatalogId(id).ToString());
            }
        }

        // Require the exact approved Employee on login and every enrolled customer request.
        internal static bool CurrentAdmin(string id)
        {
            using (var db = Open(id))
            using (var cmd = Command(db,id,@"SELECT 1 FROM dbo.InventoryEnrollment r WHERE Revision>0 AND " + Match +
                @" AND EXISTS (SELECT 1 FROM dbo.Employee e WHERE e.Id=1 AND e.IsActive=1
                    AND e.Login COLLATE Latin1_General_100_BIN2=r.AdminLogin
                    AND e.Password COLLATE Latin1_General_100_BIN2=@marker
                    AND e.EmployeeTypeId=r.AdminType AND e.RightId=r.AdminRight AND e.DepartmentId=r.DepartmentId)"))
            {
                cmd.Parameters.AddWithValue("@marker",Marker);
                return cmd.ExecuteScalar()!=null;
            }
        }

        // This digest is inside the tenant-bound authenticated policy, never returned in a view.
        static string Binding(string login, byte[] salt, byte[] verifier)
        {
            using (var sha = SHA256.Create())
                return Convert.ToBase64String(sha.ComputeHash(Encoding.UTF8.GetBytes(login).Concat(salt).Concat(verifier).ToArray()));
        }

        static byte[] Derive(string password, byte[] salt)
        {
            using (var kdf = new Rfc2898DeriveBytes(Encoding.UTF8.GetBytes(password), salt, 600000, HashAlgorithmName.SHA256))
                return kdf.GetBytes(32);
        }

        internal static bool Verify(string id, string login, string password, Policy policy)
        {
            if (policy == null || !policy.Access || login != ReservedLogin(id) || password.Length > 128 || !CurrentAdmin(id)) return false;
            using (var db = Open(id))
            using (var cmd = Command(db, id, "SELECT Salt, Verifier FROM dbo.InventoryEnrollment WHERE Revision>0 AND " + Match))
            using (var row = cmd.ExecuteReader())
            {
                if (!row.Read()) return false;
                if (policy.GraceDays.HasValue && policy.CredentialBinding != Binding(login,(byte[])row[0],(byte[])row[1])) return false;
                var actual = Derive(password, (byte[])row[0]);
                var expected = (byte[])row[1];
                int difference = 0;
                if (expected.Length != actual.Length) return false;
                for (int i = 0; i < actual.Length; i++) difference |= actual[i] ^ expected[i];
                return difference == 0;
            }
        }

        // The Employee, verifier and first protected policy become visible at one commit.
        // A lost commit response is resolved by reloading, never by replacing an existing login.
        internal static void Store(string id, int revision, byte[] history, string password, string token, Policy policy)
        {
            byte[] salt = null, verifier = null;
            if (revision == 0)
            {
                salt = new byte[32];
                using (var random = RandomNumberGenerator.Create()) random.GetBytes(salt);
                verifier = Derive(password,salt);
                policy.CredentialBinding = Binding(ReservedLogin(id),salt,verifier);
                history = Encoding.UTF8.GetBytes(new System.Web.Script.Serialization.JavaScriptSerializer().Serialize(new[] {policy}));
            }
            var payload = MachineKey.Protect(history, Purpose, id, CatalogId(id).ToString());
            using (var db = Open(id))
            using (var tx = db.BeginTransaction(IsolationLevel.Serializable))
            using (var cmd = Command(db, id, "", tx))
            {
                cmd.Parameters.Add("@revision", SqlDbType.Int).Value = revision;
                cmd.Parameters.Add("@bytes", SqlDbType.VarBinary, -1).Value = payload;
                string extra = "";
                if (revision == 0)
                {
                    cmd.Parameters.Add("@digest", SqlDbType.Binary, 32).Value = Digest(token);
                    cmd.CommandText = @"UPDATE dbo.InventoryInvite SET State='Consumed',Digest=NULL,
                        Changed=SYSUTCDATETIME(),ChangedBy=@login
                        WHERE State='Pending' AND Deadline>SYSUTCDATETIME() AND Digest=@digest";
                    if (cmd.ExecuteNonQuery() != 1) throw new InvalidOperationException("Invitation unavailable.");
                    cmd.Parameters.Add("@salt", SqlDbType.Binary, 32).Value = salt;
                    cmd.Parameters.Add("@hash", SqlDbType.Binary, 32).Value = verifier;
                    cmd.Parameters.Add("@marker", SqlDbType.VarChar, 50).Value = Marker;
                    cmd.CommandText = @"IF EXISTS (SELECT 1 FROM dbo.Employee WITH (TABLOCKX,HOLDLOCK))
                            THROW 51000, 'Employee directory is not empty.', 1;
                        INSERT dbo.Employee (Id,FirstName,LastName,Login,Password,EmployeeTypeId,RightId,DepartmentId,IsActive,CreateDate)
                        SELECT 1,'Inventory','Admin',AdminLogin,@marker,AdminType,AdminRight,DepartmentId,1,SYSUTCDATETIME()
                        FROM dbo.InventoryEnrollment WITH (UPDLOCK,HOLDLOCK) WHERE Revision=0 AND " + Match;
                    if (cmd.ExecuteNonQuery() != 1) throw new InvalidOperationException("Enrollment conflict.");
                    extra = ", Salt=@salt, Verifier=@hash";
                }
                cmd.CommandText = "UPDATE dbo.InventoryEnrollment SET PolicyBytes=@bytes,Revision=Revision+1" +
                    extra + " WHERE Revision=@revision AND " + Match;
                if (cmd.ExecuteNonQuery() != 1) throw new InvalidOperationException("Enrollment conflict.");
                if (policy.GraceDays.HasValue) Schedule(cmd, policy);
                tx.Commit();
            }
        }
    }
}
