using System;
using System.Collections.Generic;
using System.Configuration;
using System.Data.Entity.Core.EntityClient;
using System.Data.SqlClient;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Web;
using System.Web.Script.Serialization;
using System.Web.Security;
using MYBUSINESS.Models;

namespace MYBUSINESS.CustomClasses
{
    // Canonical managed policy schema 1.
    public sealed class Feature
    {
        public readonly string Id, Label, Controller, Page;
        public readonly string[] Actions;
        private Feature(string id, string label, string controller, string actions, string page = "Index")
        {
            Id = id;
            Label = label;
            Controller = controller;
            Page = page;
            Actions = actions.Split(' ');
        }

        public static readonly Feature[] Catalog = {
            new Feature("sales", "Sales", "SOSR", "View Add Edit Print Export"),
            new Feature("purchases", "Purchases", "POPR", "View Add Edit Print Export"),
            new Feature("products", "Products", "Products", "View Add Edit"),
            new Feature("stock", "Stock Summary", "StockTransections", "View Print", "Summary"),
            new Feature("customers", "Customers", "Customers", "View Add Edit"),
            new Feature("suppliers", "Suppliers", "Suppliers", "View Add Edit"),
            new Feature("payments", "Sales payments", "Payments", "View Add Edit Delete", null),
            new Feature("summary", "Summary", "Home", "View Print"),
            new Feature("dashboard", "Dashboard", "Dashboard", "View"),
            new Feature("business", "My Business Info", "MyBusinessInfoes", "Edit", "Edit"),
            new Feature("departments", "Departments", "Departments", "View Add Edit Delete"),
            new Feature("stores", "Stores", "Locations", "View Add Edit Delete"),

        };

        public static bool Valid(string csv)
        {
            if (String.IsNullOrEmpty(csv) || csv.Length > 2048) return false;
            string[] grants = csv.Split(',');
            int index = 0;
            foreach (var module in Catalog)
                foreach (var action in module.Actions)
                    if (index < grants.Length && grants[index] == module.Id + "." + action)
                    {
                        if (module.Actions[0] == "View" && Array.IndexOf(grants, module.Id + ".View") < 0)
                            return false;
                        index++;
                    }
            // A single canonical order also rejects repeated and unknown values.
            if (index != grants.Length) return false;
            bool sales = Array.IndexOf(grants, "sales.View") >= 0;
            bool purchases = Array.IndexOf(grants, "purchases.View") >= 0;
            if (!sales && Array.IndexOf(grants, "payments.View") >= 0) return false;
            if ((!sales || !purchases) && (Array.IndexOf(grants, "stock.View") >= 0 ||
                Array.IndexOf(grants, "dashboard.View") >= 0 || Array.IndexOf(grants, "summary.View") >= 0))
                return false;
            if (Array.IndexOf(grants, "dashboard.View") >= 0 &&
                new[] { "products.View", "customers.View", "suppliers.View" }.Any(g => !grants.Contains(g)))
                return false;
            return true;
        }
    }


    // Saved independently of customer policies. Customer authorization never reads templates.
    public sealed class PackageRevision
    {
        public string Name { get; set; }
        public int Revision { get; set; }
        public string Grants { get; set; }
        public string Actor { get; set; }
        public long Changed { get; set; }

        public static readonly string[] Names = { "Basic", "Standard", "Premium" };

        public static string Suggestion(string name)
        {
            if (name == "Basic") return "products.View";
            const string trading = "sales.View,sales.Add,sales.Print,purchases.View,purchases.Add,purchases.Print," +
                "products.View,products.Add,stock.View,customers.View,customers.Add,suppliers.View,suppliers.Add";
            return name == "Premium" ? trading + ",summary.View,summary.Print,dashboard.View" : trading;
        }

        static string PathFor(string name)
        {
            if (!Names.Contains(name)) throw new InvalidOperationException("Unknown package.");
            return HttpContext.Current.Server.MapPath("~/App_Data/ManagedInventory/package-" + name + ".bin");
        }

        public static List<PackageRevision> History(string name)
        {
            string path = PathFor(name);
            byte[] bytes;
            try
            {
                using (var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete))
                using (var reader = new BinaryReader(file))
                    bytes = reader.ReadBytes(checked((int)file.Length));
            }
            catch (FileNotFoundException) { return new List<PackageRevision>(); }
            bytes = MachineKey.Unprotect(bytes, "Inventory.Package.1", name);
            var history = new JavaScriptSerializer().Deserialize<List<PackageRevision>>(Encoding.UTF8.GetString(bytes));
            if (history == null || history.Count == 0 || history.Where((p,i) => p == null ||
                p.Name != name || p.Revision != i + 1 || !Feature.Valid(p.Grants)).Any())
                throw new InvalidDataException("Invalid template history.");
            return history;
        }

        public static string Save(string name, int revision, string[] grants, string actor)
        {
            if (!Names.Contains(name)) return "Unknown package.";
            string csv = String.Join(",", grants ?? new string[0]);
            if (!Feature.Valid(csv)) return "Check the selected permissions and their required views.";
            string path = PathFor(name);
            using (new FileStream(path + ".lock", FileMode.OpenOrCreate, FileAccess.Write, FileShare.None))
            {
                var history = History(name);
                if (history.Count != revision) return "Template changed. Review the latest version.";
                if (revision > 0 && history.Last().Grants == csv) return "Template unchanged.";
                history.Add(new PackageRevision { Name = name, Revision = revision + 1, Grants = csv,
                    Actor = actor, Changed = DateTimeOffset.UtcNow.ToUnixTimeSeconds() });
                var bytes = Encoding.UTF8.GetBytes(new JavaScriptSerializer().Serialize(history));
                string temp = path + "." + Guid.NewGuid().ToString("N");
                try
                {
                    File.WriteAllBytes(temp, MachineKey.Protect(bytes, "Inventory.Package.1", name));
                    if (revision == 0) File.Move(temp, path);
                    else File.Replace(temp, path, null);
                }
                finally { File.Delete(temp); }
                return name + " template saved. Existing licenses unchanged.";
            }
        }
    }

    public sealed class Policy
    {
        public int Schema { get; set; }
        public int Revision { get; set; }
        public string Customer { get; set; }
        public string Grants { get; set; }
        public string Package { get; set; }
        public string PackageGrants { get; set; }
        // Only policies issued by invitation carry a grace period.
        public string CredentialBinding { get; set; }
        public int? GraceDays { get; set; }
        public string Business { get; set; }
        public string Contact { get; set; }
        public bool Blocked { get; set; }
        public long Expiry { get; set; }
        public long Changed { get; set; }
        public string Actor { get; set; }
        public string Event { get; set; }
        [ScriptIgnore]
        public DateTimeOffset End { get { return DateTimeOffset.FromUnixTimeSeconds(Expiry); } }
        [ScriptIgnore]
        public bool Active { get { return !Blocked && End > DateTimeOffset.UtcNow; } }
        [ScriptIgnore]
        public string State
        {
            get
            {
                if (Blocked) return "Suspended";
                if (Active) return "Active";
                if (!GraceDays.HasValue) return "Expired";
                return End.AddDays(GraceDays.Value) > DateTimeOffset.UtcNow ? "Grace" : "Expired · read-only";
            }
        }
        [ScriptIgnore]
        public bool Access { get { return !Blocked && (GraceDays.HasValue || Active); } }
        [ScriptIgnore]
        public bool ReadOnly { get { return State == "Expired · read-only"; } }
        public bool AllowsMethod(string method) { return Access && (!ReadOnly || method == "GET"); }
        public bool Has(string grant)
        {
            return Access && (!ReadOnly || grant.EndsWith(".View", StringComparison.Ordinal)) && Grants.Split(',').Contains(grant);
        }
    }

    public static class ManagedInventory
    {
        const string Prefix = "Inventory.Users.";
        const string Key = "Inventory.Policy";
        public static bool Enabled
        {
            get
            {
                var mode = ConfigurationManager.AppSettings["Inventory.LicensingMode"];
                return mode == "Managed" || mode == "Shared";
            }
        }

        public static bool Shared
        {
            get { return SharedTenancy.Enabled; }
        }

        // Explicit routing directory. Only authenticated server session state can select
        // a business context outside the credential check.
        public static IDictionary<string, string> DirectoryMap()
        {
            var users = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase);
            var databases = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            var pinned = new HashSet<Guid>();
            var settings = ConfigurationManager.AppSettings;
            if (!Enabled || settings["Inventory.CustomerId"] != null || settings["Inventory.LicensePublicKey"] != null)
                throw new ConfigurationErrorsException("Invalid managed mode.");
            if (SharedTenancy.Enabled) return SharedTenancy.DirectoryMap();
            foreach (string key in settings.AllKeys.Where(k => k.StartsWith(Prefix, StringComparison.Ordinal)))
            {
                string id = key.Substring(Prefix.Length);
                if (!Regex.IsMatch(id, @"\A[a-z0-9][a-z0-9_-]{0,63}\z"))
                    throw new ConfigurationErrorsException("Invalid customer mapping.");
                var item = ConfigurationManager.ConnectionStrings["Inventory." + id];
                if (item == null) throw new ConfigurationErrorsException("Missing tenant connection.");
                var entity = new EntityConnectionStringBuilder(item.ConnectionString);
                var sql = new SqlConnectionStringBuilder(entity.ProviderConnectionString);
                if (entity.Provider != "System.Data.SqlClient" || String.IsNullOrWhiteSpace(sql.InitialCatalog)
                    || !String.IsNullOrEmpty(sql.AttachDBFilename) || !databases.Add(sql.InitialCatalog.Trim()))
                    throw new ConfigurationErrorsException("A distinct SQL catalog is required per tenant.");
                if (TenantEnrollment.Enabled(id) &&
                    (!Regex.IsMatch(settings[key], @"\A[A-Za-z0-9][A-Za-z0-9._-]{2,49}\z") ||
                     !pinned.Add(TenantEnrollment.CatalogId(id))))
                    throw new ConfigurationErrorsException("Expected a unique database and a single reserved login.");
                foreach (var login in settings[key].Split(','))
                {
                    if (String.IsNullOrWhiteSpace(login) || users.ContainsKey(login.Trim()))
                        throw new ConfigurationErrorsException("Ambiguous employee mapping.");
                    users.Add(login.Trim(), id);
                }
            }
            foreach (var job in CustomerJob.All().Where(j=>j.State=="Ready"))
            {
                if (users.ContainsKey(job.Admin) || users.Values.Contains(job.Tenant) ||
                    !databases.Add(job.Catalog) || !pinned.Add(job.Pin))
                    throw new ConfigurationErrorsException("Duplicate runtime tenant.");
                users.Add(job.Admin,job.Tenant);
            }
            return users;
        }

        public static string SessionCustomer()
        {
            var session = HttpContext.Current.Session;
            var employee = session["CurrentUser"] as Employee;
            string id;
            return employee != null && employee.IsActive == 1 && employee.Login != null &&
                DirectoryMap().TryGetValue(employee.Login, out id) && id == session["Inventory.Customer"] as string
                ? id : null;
        }

        public static string Connection()
        {
            if (!Enabled || SharedTenancy.Enabled) return "name=BusinessContext";
            var id = SessionCustomer();
            // Controllers construct their EF context before MVC authorization.
            // EF never resolves a connection for an unauthenticated, denied action.
            return id == null ? "name=Inventory.Unbound" : CustomerJob.Connection(id);
        }

        static string PathFor(string id)
        {
            if (!DirectoryMap().Values.Contains(id)) throw new InvalidOperationException("Unknown customer.");
            return HttpContext.Current.Server.MapPath("~/App_Data/ManagedInventory/policy-" + id + ".bin");
        }

        public static List<Policy> History(string id)
        {
            if (SharedTenancy.Enabled) return SharedTenancy.History(id);
            string path = PathFor(id);
            if (TenantEnrollment.Enabled(id))
            {
                // Only a genuinely absent file permits enrollment. File.Exists also hides access failures.
                try
                {
                    File.GetAttributes(path);
                    throw new InvalidOperationException("Existing license cannot be enrolled.");
                }
                catch (FileNotFoundException) { }
                int revision;
                var payload = TenantEnrollment.Read(id, out revision);
                var policies = payload == null ? new List<Policy>() : DecodeHistory(id, payload);
                if (policies.Count != revision) throw new InvalidDataException("Enrollment revision mismatch.");
                return policies;
            }
            byte[] bytes;
            try
            {
                using (var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete))
                using (var reader = new BinaryReader(file))
                    bytes = reader.ReadBytes(checked((int)file.Length));
            }
            catch (FileNotFoundException) { return new List<Policy>(); }
            return DecodeHistory(id, MachineKey.Unprotect(bytes, "Inventory.Managed.1", id));
        }

        static List<Policy> DecodeHistory(string id, byte[] bytes)
        {
            var rows = new JavaScriptSerializer().Deserialize<List<Policy>>(Encoding.UTF8.GetString(bytes));
            if (rows.Count == 0 || rows.Where((p,i) => p.Schema != 1 || p.GraceDays < 0 || p.GraceDays > 30 || p.Customer != id ||
                p.Revision != i + 1 || !Feature.Valid(p.Grants) || p.Expiry <= 0).Any())
                throw new InvalidDataException("Invalid managed history.");
            return rows;
        }

        public static string Apply(string id, int revision, string operation, string[] grants,
            int amount, string unit, string actor, string snapshot = null,
            string admin = null, Invitation invite = null)
        {
            string path = PathFor(id);
            using (new FileStream(path + ".lock", FileMode.OpenOrCreate, FileAccess.Write, FileShare.None))
            {
                var history = History(id);
                var old = history.LastOrDefault();
                if (revision != history.Count) return "Changed elsewhere. Review the latest record.";
                if ((old == null) != (operation == "Issue")) return "Check the current license status.";
                bool enrolled = TenantEnrollment.Enabled(id);
                if (old == null && enrolled)
                {
                    if (admin != TenantEnrollment.ReservedLogin(id) ||
                        String.Equals(admin, actor, StringComparison.OrdinalIgnoreCase))
                        return "Check the reserved admin login. It must differ from the owner.";
                    if (invite == null || !invite.Valid()) return "Check business, contact email and grace days (0–30).";
                }
                var now = DateTimeOffset.UtcNow;
                var next = new Policy { Schema = 1, Customer = id, Revision = revision + 1,
                    Business = old == null ? null : old.Business, Contact = old == null ? null : old.Contact,
                    CredentialBinding = old == null ? null : old.CredentialBinding,
                    GraceDays = old == null ? null : old.GraceDays,
                    Package = old == null ? null : old.Package,
                    PackageGrants = old == null ? null : old.PackageGrants,
                    Actor = actor, Changed = now.ToUnixTimeSeconds(), Event = operation,
                    Grants = old == null ? null : old.Grants, Blocked = old != null && old.Blocked,
                    Expiry = old == null ? 0 : old.Expiry };
                if (operation == "Issue" || operation == "Permissions")
                {
                    next.Grants = String.Join(",", grants ?? new string[0]);
                    if (!Feature.Valid(next.Grants)) return "Select View before actions. Payments require Sales. Combined reports require Sales and Purchases. Dashboard also requires Products, Customers and Suppliers.";
                    if (!String.IsNullOrEmpty(snapshot))
                    {
                        string name = snapshot.Split(':')[0];
                        if (!PackageRevision.Names.Contains(name)) return "Unknown package.";
                        var template = PackageRevision.History(name).LastOrDefault();
                        if (template == null || snapshot != name + ":" + template.Revision)
                            return "Template changed. Preview the latest version before saving.";
                        next.Package = snapshot;
                        next.PackageGrants = template.Grants;
                        next.Event += " from " + snapshot;
                    }
                    if (old != null && next.Grants == old.Grants && next.Package == old.Package)
                        return "Permissions unchanged.";
                }
                if (operation == "Issue" || operation == "Renew")
                {
                    var start = old != null && old.End > now ? old.End : now;
                    if (amount < 1) return "Enter a positive duration.";
                    if (unit == "days" && amount <= 3650) next.Expiry = start.AddDays(amount).ToUnixTimeSeconds();
                    else if (unit == "months" && amount <= 120) next.Expiry = start.AddMonths(amount).ToUnixTimeSeconds();
                    else if (unit == "years" && amount <= 10) next.Expiry = start.AddYears(amount).ToUnixTimeSeconds();
                    else return "Choose up to 3650 days, 120 months or 10 years.";
                    if (next.End > now.AddYears(20)) return "Coverage cannot exceed 20 years from today.";
                    next.Event += " " + amount + " " + unit;
                }
                else if (operation == "Block" && !old.Blocked) next.Blocked = true;
                else if (operation == "Unblock" && old.Blocked) next.Blocked = false;
                else if (operation != "Permissions") return "Invalid operation for this license.";

                if (enrolled && old == null)
                {
                    invite.Plan = next;
                    invite.Amount = amount;
                    invite.Unit = unit;
                    next.Business = invite.Business;
                    next.Contact = invite.Contact;
                    next.GraceDays = invite.Grace;
                    TenantEnrollment.Invite(id, invite);
                    return "Invitation recorded. Access starts after setup.";
                }
                history.Add(next);
                var bytes = Encoding.UTF8.GetBytes(new JavaScriptSerializer().Serialize(history));
                if (enrolled)
                {
                    TenantEnrollment.Store(id, revision, bytes, null, null, next);
                    return id + " · " + next.Event + " recorded. Effective on the next request.";
                }
                string temp = path + "." + Guid.NewGuid().ToString("N");
                try
                {
                    File.WriteAllBytes(temp, MachineKey.Protect(bytes, "Inventory.Managed.1", id));
                    if (revision == 0) File.Move(temp, path);
                    else File.Replace(temp, path, null);
                }
                finally { File.Delete(temp); }
                return id + " · " + next.Event + " recorded. Effective on the next request.";
            }
        }

        public static bool Can(string grant)
        {
            var policy = HttpContext.Current.Items[Key] as Policy;
            if (SharedTenancy.Enabled) return SharedTenancy.Can(grant);
            return !Enabled || (policy != null && policy.Has(grant));
        }

        public static bool Authorize(string controller, string action)
        {
            if (SharedTenancy.Enabled) return SharedTenancy.Authorize(controller, action);
            var context = HttpContext.Current;
            if (!context.Request.IsSecureConnection) return false;
            if (controller == "UserManagement" && (action == "Login" || action == "Logout")) return true;
            var id = SessionCustomer();
            if (id == null) return false;
            var policy = History(id).LastOrDefault();
            if (policy == null || !policy.AllowsMethod(context.Request.HttpMethod)) return false;
            if (TenantEnrollment.Enabled(id) && !TenantEnrollment.CurrentAdmin(id)) return false;
            context.Items[Key] = policy;
            if (controller == "UserManagement" && action == "Workspace") return true;
            // Native mobile reads use the same tenant and exact license ceilings.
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
    }
}
