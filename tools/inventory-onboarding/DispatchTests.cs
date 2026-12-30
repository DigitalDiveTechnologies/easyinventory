using System;
using System.Data.SqlClient;
using System.Threading;
using System.Threading.Tasks;
using InventoryNotices;

// Compiled separately on the disposable runner. Never loads an operator configuration.
public sealed class DispatchTests : ITransport
{
    const string B = @"Data Source=(localdb)\InventoryQATemp;Initial Catalog=InventoryLicenseQA02;Integrated Security=True";
    const string Tenant = "qa-license-02";
    static Guid pin;
    static int calls;
    static string keySeen;
    static Result mode = Result.Delivered;

    public Result Send(string key, string to, string subject, string body)
    {
        Interlocked.Increment(ref calls);
        if (to!="admin2@example.invalid" || !body.Contains(Tenant) || !key.StartsWith(pin.ToString("N")+"-"))
            throw new Exception();
        keySeen=key;
        if (mode==Result.Uncertain) throw new TimeoutException("simulated lost acknowledgment");
        return mode;
    }

    static object SQL(string text)
    {
        using (var db=new SqlConnection(B))
        using (var cmd=new SqlCommand(text,db))
        {
            db.Open();
            return cmd.ExecuteScalar();
        }
    }

    static Result Run() { return Dispatcher.Once(B,pin,Tenant,new DispatchTests()); }
    static void Check(bool ok) { if (!ok) throw new Exception("Unexpected dispatch state"); }
    static void Denied(Guid catalog,string tenant)
    {
        try { Dispatcher.Once(B,catalog,tenant,new DispatchTests()); }
        catch (InvalidOperationException) { return; }
        throw new Exception("Binding was not rejected");
    }

    public static int Main()
    {
        if (Environment.GetEnvironmentVariable("QA_HOST")!="github-hosted") return 2;
        try
        {
            Check(Dispatcher.Main(new string[0])==2); // no protected config means no dispatch
            pin=(Guid)SQL("SELECT service_broker_guid FROM sys.databases WHERE database_id=DB_ID()");
            Denied(pin,"qa-license-01");
            Denied(Guid.NewGuid(),Tenant);
            SQL("UPDATE dbo.InventoryDelivery SET PolicyDigest=0x01");
            Denied(pin,Tenant);
            SQL("UPDATE dbo.InventoryDelivery SET PolicyDigest=(SELECT HASHBYTES('SHA2_256',PolicyBytes) FROM dbo.InventoryEnrollment)");
            Check(calls==0);
            // Simulate a worker lost immediately after its claim commit.
            SQL("UPDATE dbo.InventoryNotice SET Status='Uncertain',Attempt=NEWID(),AttemptUtc=SYSUTCDATETIME() WHERE Kind='Activated'");
            Check(Run()==Result.Empty && calls==0);
            SQL("UPDATE dbo.InventoryNotice SET Status='Pending' WHERE Kind='Activated'");
            var a=Task.Factory.StartNew<Result>(Run);
            var b=Task.Factory.StartNew<Result>(Run);
            Task.WaitAll(a,b);
            Check(calls==1 && (a.Result==Result.Delivered || b.Result==Result.Delivered));
            Check(Run()==Result.Empty && calls==1);
            Check((string)SQL("SELECT Status FROM dbo.InventoryNotice WHERE Kind='Activated'")=="Delivered");
            Console.WriteLine("Dispatch PASS: opt-in, durable crash claim, concurrent activation, duplicate, future, catalog, digest and tenant checks");

            // Advance disposable schedule projections without modifying protected policies.
            SQL(@"UPDATE dbo.InventoryDelivery SET ExpiryUtc=DATEADD(day,5,SYSUTCDATETIME());
                UPDATE dbo.InventoryNotice SET DueUtc=SYSUTCDATETIME(),ExpiryUtc=(SELECT ExpiryUtc FROM dbo.InventoryDelivery)
                WHERE Kind='SevenDays'");
            mode=Result.Failed;
            Check(Run()==Result.Failed && Run()==Result.Empty && calls==2);
            var failedKey=keySeen;
            // Explicit operator reconciliation only after proven non-submission.
            SQL("UPDATE dbo.InventoryNotice SET Status='Pending' WHERE Status='Failed'");
            mode=Result.Uncertain;
            Check(Run()==Result.Uncertain && Run()==Result.Empty && keySeen==failedKey && calls==3);
            Check((string)SQL("SELECT Status FROM dbo.InventoryNotice WHERE Kind='SevenDays'")=="Uncertain");
            SQL(@"UPDATE dbo.InventoryDelivery SET ExpiryUtc=DATEADD(hour,10,SYSUTCDATETIME());
                UPDATE dbo.InventoryNotice SET DueUtc=SYSUTCDATETIME(),ExpiryUtc=(SELECT ExpiryUtc FROM dbo.InventoryDelivery)
                WHERE Kind='Tomorrow'");
            mode=Result.Accepted;
            Check(Run()==Result.Accepted && Run()==Result.Empty && calls==4);
            Console.WriteLine("Dispatch PASS: failure before send, stable key, ambiguous acceptance quarantine and relay acceptance");

            SQL(@"UPDATE dbo.InventoryNotice SET DueUtc=SYSUTCDATETIME(),Status='Pending' WHERE Kind='Activated';
                  UPDATE dbo.InventoryDelivery SET Suspended=1");
            Check(Run()==Result.Cancelled);
            SQL(@"UPDATE dbo.InventoryNotice SET Status='Pending',DueUtc=SYSUTCDATETIME() WHERE Kind='Tomorrow'");
            Check(Run()==Result.Cancelled && calls==4);
            SQL(@"UPDATE dbo.InventoryDelivery SET Suspended=0,ExpiryUtc=DATEADD(day,-1,SYSUTCDATETIME());
                  UPDATE dbo.InventoryNotice SET DueUtc=SYSUTCDATETIME(),ExpiryUtc=(SELECT ExpiryUtc FROM dbo.InventoryDelivery)
                  WHERE Kind='Expired';
                  UPDATE dbo.InventoryDelivery SET ScheduleRevision=ScheduleRevision+1");
            Check(Run()==Result.Cancelled);
            SQL(@"UPDATE dbo.InventoryDelivery SET ScheduleRevision=ScheduleRevision-1;
                UPDATE dbo.InventoryNotice SET Status='Pending',Recipient='wrong@example.invalid' WHERE Kind='Expired'");
            Check(Run()==Result.Cancelled && calls==4);
            SQL(@"UPDATE dbo.InventoryNotice SET Recipient=(SELECT Recipient FROM dbo.InventoryDelivery),Status='Pending'
                  WHERE Kind='Expired'");
            mode=Result.Delivered;
            Check(Run()==Result.Delivered && calls==5);
            SQL(@"UPDATE dbo.InventoryDelivery SET ExpiryUtc=DATEADD(day,-9,SYSUTCDATETIME());
                UPDATE dbo.InventoryNotice SET DueUtc=SYSUTCDATETIME(),ExpiryUtc=(SELECT ExpiryUtc FROM dbo.InventoryDelivery)
                WHERE Kind='ReadOnly'");
            Check(Run()==Result.Delivered && Run()==Result.Empty && calls==6);
            Console.WriteLine("Dispatch PASS: suspended activation, stale renewal and recipient suppressed, expiry and read-only delivered");
            return 0;
        }
        catch { Console.Error.WriteLine("Notification QA failed at call "+calls); return 1; }
    }
}
