// Offline operator tool, intentionally outside the MVC project. One pinned catalog per invocation.
using System;
using System.Configuration;
using System.Data;
using System.Data.SqlClient;
using System.Globalization;
using System.Net.Mail;

namespace InventoryNotices
{
    public enum Result { Empty, Cancelled, Failed, Uncertain, Accepted, Delivered }

    public interface ITransport
    {
        // Failed means definitely not submitted. Throws and ambiguous acknowledgments are Uncertain.
        Result Send(string key, string recipient, string subject, string body);
    }

    sealed class Relay : ITransport
    {
        readonly string host, sender;
        readonly int port;

        internal Relay(string server, int number, string from)
        {
            if (Uri.CheckHostName(server) != UriHostNameType.Dns || number < 1 || number > 65535)
                throw new ConfigurationErrorsException();
            sender = new MailAddress(from).Address;
            host = server;
            port = number;
        }

        public Result Send(string key, string recipient, string subject, string body)
        {
            bool started = false;
            try
            {
                using (var smtp = new SmtpClient(host,port))
                using (var mail = new MailMessage(sender,recipient,subject,body))
                {
                    smtp.DeliveryMethod = SmtpDeliveryMethod.Network;
                    smtp.EnableSsl = true;
                    smtp.UseDefaultCredentials = false; // dedicated IP-authorized relay only
                    smtp.Timeout = 10000;
                    mail.Headers.Add("X-Inventory-Notice",key); // correlation, not SMTP deduplication
                    started = true;
                    smtp.Send(mail);
                    return Result.Accepted;
                }
            }
            catch { return started ? Result.Uncertain : Result.Failed; }
        }
    }

    public static class Dispatcher
    {
        static string Subject(string kind, DateTime now, DateTime expiry, int grace)
        {
            var remaining = expiry - now;
            switch (kind)
            {
                case "Activated": if (remaining.TotalSeconds > 0) return "Inventory access activated"; break;
                case "SevenDays": if (remaining.TotalDays > 1 && remaining.TotalDays <= 7) return "Inventory expires within seven days"; break;
                case "Tomorrow": if (remaining.TotalSeconds > 0 && remaining.TotalDays <= 1) return "Inventory expires within one day"; break;
                case "Expired": if (now >= expiry && now < expiry.AddDays(grace)) return "Inventory grace period started"; break;
                case "ReadOnly": if (now >= expiry.AddDays(grace)) return "Inventory is now read-only"; break;
            }
            return null;
        }

        // SQL Server UTC and serializable shared locks fence policy changes until provider return.
        static void RequireBinding(SqlCommand cmd)
        {
            cmd.CommandText = @"SELECT 1 FROM dbo.InventoryDispatchState
              WHERE Tenant COLLATE Latin1_General_100_BIN2=@tenant AND Catalog=@pin
              AND Catalog=(SELECT service_broker_guid FROM sys.databases WHERE database_id=DB_ID() AND database_id>4)";
            if (cmd.ExecuteScalar()==null) throw new InvalidOperationException("Unverified catalog or policy.");
        }

        public static Result Once(string connection, Guid pin, string tenant, ITransport transport)
        {
            if (pin==Guid.Empty || String.IsNullOrEmpty(tenant) || tenant.Length>64 || transport==null)
                throw new ArgumentException();
            using (var db = new SqlConnection(connection))
            using (var cmd = db.CreateCommand())
            {
                db.Open();
                cmd.CommandTimeout = 15;
                cmd.Parameters.AddWithValue("@tenant",tenant);
                cmd.Parameters.AddWithValue("@pin",pin);
                cmd.Parameters.AddWithValue("@attempt",Guid.NewGuid());
                using (var claim = db.BeginTransaction(IsolationLevel.Serializable))
                {
                    cmd.Transaction = claim;
                    RequireBinding(cmd);
                    // A durable non-retryable state BEFORE contacting any external system.
                    // A crash at any later point cannot cause another automatic send.
                    cmd.CommandText = @";WITH nextItem AS (
                        SELECT TOP (1) * FROM dbo.InventoryNotice WITH (UPDLOCK)
                        WHERE Status='Pending' AND DueUtc<=SYSUTCDATETIME()
                        ORDER BY DueUtc,Revision,Kind)
                        UPDATE nextItem SET Status='Uncertain',Attempt=@attempt,
                            AttemptUtc=SYSUTCDATETIME(),FinishedUtc=NULL";
                    var count = cmd.ExecuteNonQuery();
                    claim.Commit();
                    if (count==0) return Result.Empty;
                    if (count!=1) throw new InvalidOperationException();
                }

                using (var delivery = db.BeginTransaction(IsolationLevel.Serializable))
                {
                    cmd.Transaction = delivery;
                    RequireBinding(cmd);
                    cmd.CommandText = @"SELECT n.Revision,n.Kind,n.Recipient,n.ExpiryUtc,d.GraceDays,SYSUTCDATETIME(),
                        d.Suspended,d.ScheduleRevision,d.Recipient,d.ExpiryUtc,n.DueUtc
                        FROM dbo.InventoryNotice n WITH (UPDLOCK)
                        CROSS JOIN dbo.InventoryDispatchState d
                        WHERE n.Attempt=@attempt AND n.Status='Uncertain'
                          AND d.Catalog=@pin AND d.Tenant COLLATE Latin1_General_100_BIN2=@tenant";
                    string subject = null, key, recipient, body;
                    using (var row=cmd.ExecuteReader())
                    {
                        if (!row.Read()) throw new InvalidOperationException();
                        int revision = row.GetInt32(0);
                        var kind=row.GetString(1);
                        recipient=row.GetString(2);
                        var expiry=row.GetDateTime(3);
                        var grace=row.GetInt32(4);
                        var now=row.GetDateTime(5);
                        if (!row.GetBoolean(6) && revision==row.GetInt32(7) && recipient==row.GetString(8)
                            && expiry==row.GetDateTime(9) && row.GetDateTime(10)<=now)
                        {
                            subject=Subject(kind,now,expiry,grace);
                            if (subject!=null && new MailAddress(recipient).Address!=recipient) subject=null;
                        }
                        key=pin.ToString("N")+"-"+revision.ToString(CultureInfo.InvariantCulture)+"-"+kind;
                        body=subject+". Customer "+tenant+". License expiry "+expiry.ToString("u",CultureInfo.InvariantCulture)
                            +". Read-only from "+expiry.AddDays(grace).ToString("u",CultureInfo.InvariantCulture)
                            +". Open your usual Inventory site for current access. Contact your administrator for assistance.";
                    }
                    Result result=Result.Cancelled;
                    if (subject!=null)
                    {
                        try { result=transport.Send(key,recipient,subject,body); }
                        catch { result=Result.Uncertain; }
                        if (result!=Result.Accepted && result!=Result.Delivered && result!=Result.Failed)
                            result=Result.Uncertain;
                    }
                    cmd.CommandText=@"UPDATE dbo.InventoryNotice SET Status=@status,FinishedUtc=SYSUTCDATETIME()
                        WHERE Attempt=@attempt AND Status='Uncertain'";
                    cmd.Parameters.AddWithValue("@status",result.ToString());
                    if (cmd.ExecuteNonQuery()!=1) throw new InvalidOperationException();
                    delivery.Commit();
                    return result;
                }
            }
        }

        public static int Main(string[] args)
        {
            try
            {
                if (args.Length!=0) return 2;
                var config=ConfigurationManager.OpenExeConfiguration(ConfigurationUserLevel.None);
                if (!config.ConnectionStrings.SectionInformation.IsProtected ||
                    !config.AppSettings.SectionInformation.IsProtected) return 2;
                var settings=config.AppSettings.Settings;
                if (settings["Enabled"].Value!="true") return 2;
                var sql=new SqlConnectionStringBuilder(config.ConnectionStrings.ConnectionStrings["ApprovedTenant"].ConnectionString);
                if (!sql.IntegratedSecurity || !sql.Encrypt || sql.TrustServerCertificate || sql.InitialCatalog==""
                    || sql.AttachDBFilename!="" || sql.UserID!="" || sql.Password!="") return 2;
                var relay=new Relay(settings["RelayHost"].Value,Int32.Parse(settings["RelayPort"].Value),
                    settings["Sender"].Value);
                for (int i=0;i<20;i++)
                {
                    var status=Once(sql.ConnectionString,Guid.Parse(settings["CatalogGuid"].Value),
                        settings["TenantId"].Value,relay);
                    Console.WriteLine(status);
                    if (status==Result.Empty) break;
                    if (status==Result.Failed || status==Result.Uncertain) return 1;
                }
                return 0;
            }
            catch { Console.Error.WriteLine("Dispatch stopped. Inspect notice state before recovery."); return 2; }
        }
    }
}
