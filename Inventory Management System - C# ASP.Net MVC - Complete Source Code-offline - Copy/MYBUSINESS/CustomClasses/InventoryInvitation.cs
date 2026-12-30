using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using System.IO;
using System.Linq;
using System.Net.Mail;
using System.Security.Cryptography;
using System.Text;
using System.Web;
using System.Web.Script.Serialization;
using System.Web.Security;

namespace MYBUSINESS.CustomClasses
{
    // Operator-controlled opt-in. An enrolled owner cannot remove the second factor by POST.
    public static class OwnerFactor
    {
        static string Secret { get { return ConfigurationManager.AppSettings["Inventory.OwnerTotp"]; } }
        public static bool Enabled { get { return Secret != null; } }
        internal static string Binding
        {
            get
            {
                if (!Enabled) return "password";
                using (var sha = SHA256.Create())
                    return Convert.ToBase64String(sha.ComputeHash(Encoding.UTF8.GetBytes(Secret)));
            }
        }

        internal static bool Accept(string value)
        {
            if (!Enabled) return true;
            if (value == null || value.Length != 6) return false;
            try
            {
                var key = Convert.FromBase64String(Secret);
                if (key.Length < 20) return false;
                var now = DateTimeOffset.UtcNow.ToUnixTimeSeconds()/30;
                var path = HttpContext.Current.Server.MapPath("~/App_Data/InventoryOwner.counter");
                using (var file = new FileStream(path,FileMode.Open,FileAccess.ReadWrite,FileShare.None))
                using (var mac = new HMACSHA1(key))
                {
                    var buffer = new byte[8];
                    if (file.Length != 8 || file.Read(buffer,0,8) != 8) return false;
                    var last = BitConverter.ToInt64(buffer,0);
                    for (long counter = now-1; counter <= now+1; counter++)
                    {
                        var hash = mac.ComputeHash(BitConverter.GetBytes(System.Net.IPAddress.HostToNetworkOrder(counter)));
                        int start = hash[hash.Length-1] & 15;
                        int code = ((hash[start]&127)<<24) | (hash[start+1]<<16) | (hash[start+2]<<8) | hash[start+3];
                        if (counter <= last || (code%1000000).ToString("D6",System.Globalization.CultureInfo.InvariantCulture) != value) continue;
                        file.Position = 0;
                        file.Write(BitConverter.GetBytes(counter),0,8);
                        file.Flush(true);
                        return true;
                    }
                }
            }
            catch (Exception) { }
            return false;
        }
    }

    public sealed class Invitation
    {
        public string Business { get; set; }
        public string Contact { get; set; }
        public int Grace { get; set; }
        public Policy Plan { get; set; }
        public int Amount { get; set; }
        public string Unit { get; set; }
        public int Generation { get; set; }
        public Guid Number { get; set; }
        public DateTime Deadline { get; set; }
        [ScriptIgnore] public string Token { get; set; }

        public bool Valid()
        {
            if (String.IsNullOrWhiteSpace(Business) || Business.Length > 120 || Business.Any(Char.IsControl)
                || String.IsNullOrWhiteSpace(Contact) || Contact.Length > 254 || Contact.Any(c => c > 127 || Char.IsControl(c))
                || Grace < 0 || Grace > 30) return false;
            try { return new MailAddress(Contact).Address == Contact; }
            catch (FormatException) { return false; }
        }
    }

    public static partial class TenantEnrollment
    {
        const string InvitePurpose = "Inventory.Invitation.v1";
        static byte[] Digest(string token)
        {
            using (var hash = SHA256.Create()) return hash.ComputeHash(Encoding.UTF8.GetBytes(token));
        }

        internal static void Invite(string id, Invitation draft)
        {
            if (draft.Generation < 0) throw new InvalidOperationException();
            var secret = new byte[32];
            using (var rng = RandomNumberGenerator.Create()) rng.GetBytes(secret);
            draft.Token = HttpServerUtility.UrlTokenEncode(secret);
            draft.Number = Guid.NewGuid();
            draft.Deadline = DateTime.UtcNow.AddMinutes(30);
            var digest = Digest(draft.Token);
            var bytes = Encoding.UTF8.GetBytes(new JavaScriptSerializer().Serialize(draft));
            var data = MachineKey.Protect(bytes, InvitePurpose, id, CatalogId(id).ToString(),
                ReservedLogin(id), Convert.ToBase64String(digest));
            using (var db = Open(id))
            using (var tx = db.BeginTransaction(IsolationLevel.Serializable))
            using (var cmd = Command(db,id,@"IF EXISTS (SELECT 1 FROM dbo.Employee WITH (TABLOCKX,HOLDLOCK))
                    THROW 51000,'Occupied tenant',1;
                IF (SELECT COUNT(*) FROM dbo.InventoryInvite WITH (UPDLOCK,HOLDLOCK))<>@generation
                    THROW 51000,'Stale invitation',1;
                INSERT dbo.InventoryInvite (Invitation,Digest,Draft,Deadline,IssuedBy,State,ChangedBy)
                SELECT @number,@digest,@draft,@deadline,@actor,'Pending',@actor FROM dbo.InventoryEnrollment
                WITH (UPDLOCK,HOLDLOCK) WHERE Revision=0 AND " + Match,tx))
            {
                cmd.Parameters.AddWithValue("@generation",draft.Generation);
                cmd.Parameters.AddWithValue("@number",draft.Number);
                cmd.Parameters.AddWithValue("@digest",digest);
                cmd.Parameters.Add("@draft",SqlDbType.VarBinary,-1).Value=data;
                cmd.Parameters.AddWithValue("@deadline",draft.Deadline);
                cmd.Parameters.AddWithValue("@actor",draft.Plan.Actor);
                if (cmd.ExecuteNonQuery()!=1) throw new InvalidOperationException();
                tx.Commit();
            }
        }

        internal static int Generation(string id)
        {
            using (var db = Open(id))
            using (var cmd = Command(db,id,"SELECT COUNT(*) FROM dbo.InventoryInvite"))
                return (int)cmd.ExecuteScalar();
        }

        internal static Invitation Pending(string id, string token = null)
        {
            using (var db = Open(id))
            using (var cmd = Command(db,id,@"SELECT Draft,Digest FROM dbo.InventoryInvite WHERE State='Pending'"))
            using (var row = cmd.ExecuteReader())
            {
                if (!row.Read()) return null;
                if (token != null)
                {
                    var expected = (byte[])row[1];
                    var actual = Digest(token);
                    int difference = 0;
                    for (int i=0; i<actual.Length; i++) difference |= expected[i] ^ actual[i];
                    if (difference != 0) return null;
                }
                var data = MachineKey.Unprotect((byte[])row[0], InvitePurpose, id, CatalogId(id).ToString(),
                    ReservedLogin(id),Convert.ToBase64String((byte[])row[1]));
                return new JavaScriptSerializer().Deserialize<Invitation>(Encoding.UTF8.GetString(data));
            }
        }

        internal static void Revoke(string id, Guid number, string actor)
        {
            using (var db = Open(id))
            using (var cmd = Command(db,id,@"UPDATE dbo.InventoryInvite SET State='Revoked',Digest=NULL,
                Changed=SYSUTCDATETIME(),ChangedBy=@actor WHERE State='Pending' AND Invitation=@number"))
            {
                cmd.Parameters.AddWithValue("@number",number);
                cmd.Parameters.AddWithValue("@actor",actor);
                if (cmd.ExecuteNonQuery()!=1) throw new InvalidOperationException();
            }
        }

        internal static bool Activate(string id, string token, string password, string confirmation)
        {
            if (String.IsNullOrEmpty(id) || token == null || token.Length != 44 ||
                String.IsNullOrWhiteSpace(password) || password.Length < 14 || password.Length > 128 ||
                password != confirmation || !ManagedInventory.DirectoryMap().Values.Contains(id) ||
                !Enabled(id) || String.Equals(password,ReservedLogin(id),StringComparison.OrdinalIgnoreCase)) return false;
            var path = HttpContext.Current.Server.MapPath("~/App_Data/ManagedInventory/policy-" + id + ".bin.lock");
            using (new FileStream(path,FileMode.OpenOrCreate,FileAccess.Write,FileShare.None))
            {
                if (ManagedInventory.History(id).Count != 0) return false;
                var draft = Pending(id,token);
                if (draft == null || !draft.Valid() || draft.Deadline.ToUniversalTime() <= DateTime.UtcNow) return false;
                var policy = draft.Plan;
                if (policy.Customer != id || policy.Revision != 1 || policy.Blocked ||
                    !Feature.Valid(policy.Grants)) return false;
                var now = DateTimeOffset.UtcNow;
                policy.Changed = now.ToUnixTimeSeconds();
                policy.Expiry = (draft.Unit == "days" ? now.AddDays(draft.Amount) :
                    draft.Unit == "months" ? now.AddMonths(draft.Amount) : now.AddYears(draft.Amount)).ToUnixTimeSeconds();
                policy.Event += " · accepted by " + ReservedLogin(id);
                Store(id,0,null,password,token,policy);
                return true;
            }
        }

        // The worker reads a projection constrained by the exact committed policy blob.
        // Permission-only changes keep the original reminder schedule.
        static void Schedule(SqlCommand cmd, Policy policy)
        {
            bool reschedule = policy.Revision == 1 || policy.Event.StartsWith("Renew",StringComparison.Ordinal)
                || policy.Event == "Block" || policy.Event == "Unblock";
            cmd.Parameters.AddWithValue("@expiry",policy.End.UtcDateTime);
            cmd.Parameters.AddWithValue("@recipient",policy.Contact);
            cmd.Parameters.AddWithValue("@grace",policy.GraceDays.Value);
            cmd.Parameters.AddWithValue("@pin",CatalogId(policy.Customer));
            cmd.Parameters.AddWithValue("@suspended",policy.Blocked);
            cmd.Parameters.AddWithValue("@reset",reschedule);
            cmd.CommandText = policy.Revision == 1 ?
                @"INSERT dbo.InventoryDelivery
                  (Slot,Catalog,Tenant,PolicyRevision,ScheduleRevision,PolicyDigest,Recipient,ExpiryUtc,GraceDays,Suspended)
                  VALUES(1,@pin,@id,1,1,HASHBYTES('SHA2_256',@bytes),@recipient,@expiry,@grace,@suspended)" :
                @"UPDATE dbo.InventoryDelivery SET PolicyRevision=@revision+1,
                  ScheduleRevision=CASE WHEN @reset=1 THEN @revision+1 ELSE ScheduleRevision END,
                  PolicyDigest=HASHBYTES('SHA2_256',@bytes), Recipient=@recipient,
                  ExpiryUtc=@expiry, GraceDays=@grace, Suspended=@suspended
                  WHERE Slot=1 AND Catalog=@pin AND Tenant=@id AND PolicyRevision=@revision";
            if (cmd.ExecuteNonQuery()!=1) throw new InvalidOperationException("Delivery projection conflict.");
            if (!reschedule) return;
            cmd.CommandText = "UPDATE dbo.InventoryNotice SET Status='Cancelled' WHERE Status='Pending'";
            cmd.ExecuteNonQuery();
            if (policy.Blocked) return;
            cmd.CommandText = @"INSERT dbo.InventoryNotice(Revision,Kind,Recipient,DueUtc,ExpiryUtc)
                SELECT @revision+1,kind,@recipient,due,@expiry FROM (VALUES
                ('Activated',SYSUTCDATETIME()),('SevenDays',DATEADD(day,-7,@expiry)),
                ('Tomorrow',DATEADD(day,-1,@expiry)),('Expired',@expiry),
                ('ReadOnly',DATEADD(day,@grace,@expiry))) n(kind,due)
                WHERE (kind='Activated' AND @revision=0) OR
                    (kind<>'Activated' AND due>SYSUTCDATETIME() AND (kind<>'Expired' OR @grace>0))";
            cmd.ExecuteNonQuery();
        }
    }
}
