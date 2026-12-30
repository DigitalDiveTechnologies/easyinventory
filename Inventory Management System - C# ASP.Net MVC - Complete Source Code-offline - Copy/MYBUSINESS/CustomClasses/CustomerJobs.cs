using System;
using System.Collections.Generic;
using System.Configuration;
using System.Data.Entity.Core.EntityClient;
using System.Data.SqlClient;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.RegularExpressions;
using System.Web;

namespace MYBUSINESS.CustomClasses
{
    public sealed class CustomerJob
    {
        public Guid Job;
        public string Tenant, Admin, Business, Contact, Package, Unit, State;
        public int Version, Duration;
        public DateTime Changed;
        internal Guid Pin;
        internal string Catalog, Server, SqlLogin;
        internal byte[] Wrapped;
        internal static readonly string Cache = "Inventory.Provisioning.Request";
        public static bool Enabled
        {
            get { return ManagedInventory.Enabled && ConfigurationManager.AppSettings["Inventory.Provisioning"] == "Enabled"; }
        }

        static SqlConnection Control()
        {
            if (!Enabled) throw new InvalidOperationException();
            var db = new SqlConnection(ConfigurationManager.ConnectionStrings["InventoryControl"].ConnectionString);
            db.Open();
            return db;
        }

        internal static List<CustomerJob> All()
        {
            if (!Enabled) return new List<CustomerJob>();
            var items = HttpContext.Current.Items;
            var jobs = items[Cache] as List<CustomerJob>;
            if (jobs != null) return jobs;
            jobs = new List<CustomerJob>();
            using (var db = Control())
            using (var cmd = new SqlCommand(@"SELECT Job,Tenant,AdminLogin,Business,Contact,Package,TemplateRevision,
                Duration,Unit,State,Changed,Catalog,Pin,ServerName,SqlLogin,Wrapped
                FROM dbo.InventoryJob ORDER BY Created DESC", db))
            using (var r = cmd.ExecuteReader())
            {
                while (r.Read())
                {
                    var j = new CustomerJob { Job=r.GetGuid(0), Tenant=r.GetString(1), Admin=r.GetString(2),
                        Business=r.GetString(3), Contact=r.GetString(4), Package=r.GetString(5),
                        Version=r.GetInt32(6), Duration=r.GetInt32(7), Unit=r.GetString(8), State=r.GetString(9),
                        Changed=r.GetDateTime(10) };
                    if (j.State=="Ready")
                    {
                        j.Catalog=r.GetString(11);
                        j.Pin=r.GetGuid(12);
                        j.Server=r.GetString(13);
                        j.SqlLogin=r[14] as string;
                        j.Wrapped=r[15] as byte[];
                        if (!ValidNames(j.Tenant,j.Admin) || j.Pin==Guid.Empty ||
                            j.Server!=ConfigurationManager.AppSettings["Inventory.ProvisioningServer"] ||
                            j.Catalog!="inv"+j.Job.ToString("N").Substring(0,20))
                            throw new InvalidOperationException("Directory binding rejected.");
                    }
                    jobs.Add(j);
                }
            }
            items[Cache]=jobs;
            return jobs;
        }

        internal static CustomerJob Ready(string id)
        {
            return All().SingleOrDefault(j=>j.State=="Ready" && j.Tenant==id);
        }

        static bool ValidNames(string id,string admin)
        {
            return Regex.IsMatch(id??"", @"\A[a-z][a-z0-9_-]{1,39}\z") &&
                Regex.IsMatch(admin??"", @"\A[A-Za-z0-9][A-Za-z0-9._-]{2,49}\z");
        }

        internal static string Connection(string id)
        {
            var job=Ready(id);
            if (job==null) return "name=Inventory."+id;
            var sql=new SqlConnectionStringBuilder { DataSource=job.Server, InitialCatalog=job.Catalog,
                Encrypt=true, TrustServerCertificate=false, PersistSecurityInfo=false, MultipleActiveResultSets=true };
            if (job.Server==@"(localdb)\InventoryQATemp" && job.Wrapped==null &&
                Environment.GetEnvironmentVariable("QA_HOST")=="github-hosted" &&
                Environment.GetEnvironmentVariable("GITHUB_ACTIONS")=="true")
            {
                sql.IntegratedSecurity=true;
                sql.Encrypt=false;
            }
            else
            {
                if (job.Wrapped==null || String.IsNullOrWhiteSpace(job.SqlLogin)) throw new InvalidOperationException();
                using (var store=new X509Store(StoreName.My,StoreLocation.CurrentUser))
                {
                    store.Open(OpenFlags.ReadOnly);
                    var cert=store.Certificates.Find(X509FindType.FindByThumbprint,
                        ConfigurationManager.AppSettings["Inventory.DirectoryThumbprint"],true).Cast<X509Certificate2>().Single();
                    using (var rsa=cert.GetRSAPrivateKey())
                    {
                        if (rsa.KeySize<2048) throw new InvalidOperationException();
                        var value=Encoding.UTF8.GetString(rsa.Decrypt(job.Wrapped,RSAEncryptionPadding.OaepSHA256));
                        if (!value.StartsWith(job.Job.ToString("N")+":",StringComparison.Ordinal))
                            throw new InvalidOperationException();
                        sql.UserID=job.SqlLogin;
                        sql.Password=value.Substring(33);
                    }
                }
            }
            return new EntityConnectionStringBuilder {
                Metadata="res://*/Models.BusinessDataModel.csdl|res://*/Models.BusinessDataModel.ssdl|res://*/Models.BusinessDataModel.msl",
                Provider="System.Data.SqlClient",ProviderConnectionString=sql.ConnectionString }.ConnectionString;
        }

        internal static bool Queue(CustomerJob j,string actor)
        {
            var users=ManagedInventory.DirectoryMap();
            if (!ValidNames(j.Tenant,j.Admin) || users.Values.Contains(j.Tenant) || users.ContainsKey(j.Admin) ||
                String.Equals(j.Admin,actor,StringComparison.OrdinalIgnoreCase) ||
                ConfigurationManager.ConnectionStrings["Inventory."+j.Tenant]!=null ||
                ConfigurationManager.AppSettings["Inventory.Enrollment."+j.Tenant]!=null ||
                !PackageRevision.Names.Contains(j.Package) || j.Version<1 ||
                PackageRevision.History(j.Package).Count!=j.Version ||
                !new Invitation { Business=j.Business,Contact=j.Contact,Grace=7 }.Valid() ||
                j.Duration<1 || !(j.Unit=="days" && j.Duration<=3650 || j.Unit=="months" && j.Duration<=120 ||
                j.Unit=="years" && j.Duration<=10)) return false;
            var folder=HttpContext.Current.Server.MapPath("~/App_Data/ManagedInventory");
            if (Directory.GetFiles(folder,"policy-"+j.Tenant+".bin*").Length!=0) return false;
            using (var db=Control())
            using (var cmd=new SqlCommand(@"INSERT dbo.InventoryJob
                (Job,Tenant,AdminLogin,Business,Contact,Package,TemplateRevision,Duration,Unit,Actor)
                VALUES(@job,@tenant,@login,@business,@contact,@package,@version,@duration,@unit,@actor)",db))
            {
                cmd.Parameters.AddWithValue("@job",j.Job);
                cmd.Parameters.AddWithValue("@tenant",j.Tenant);
                cmd.Parameters.AddWithValue("@login",j.Admin);
                cmd.Parameters.AddWithValue("@business",j.Business);
                cmd.Parameters.AddWithValue("@contact",j.Contact);
                cmd.Parameters.AddWithValue("@package",j.Package);
                cmd.Parameters.AddWithValue("@version",j.Version);
                cmd.Parameters.AddWithValue("@duration",j.Duration);
                cmd.Parameters.AddWithValue("@unit",j.Unit);
                cmd.Parameters.AddWithValue("@actor",actor);
                return cmd.ExecuteNonQuery()==1;
            }
        }

        internal static void Retry(Guid job)
        {
            using (var db=Control())
            using (var cmd=new SqlCommand("EXEC dbo.RetryInventoryJob @job",db))
            {
                cmd.Parameters.AddWithValue("@job",job);
                if (cmd.ExecuteNonQuery()!=1) throw new InvalidOperationException();
            }
        }
    }
}
