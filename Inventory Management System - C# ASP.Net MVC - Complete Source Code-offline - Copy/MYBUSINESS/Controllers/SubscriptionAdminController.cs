using System;
using System.Configuration;
using System.IO;
using System.Linq;
using System.Security.Cryptography;
using System.Web;
using System.Web.Mvc;
using System.Web.Security;
using MYBUSINESS.CustomClasses;

namespace MYBUSINESS.Controllers
{
    public sealed class SubscriptionAdminController : Controller
    {
        private const string CookieName = "InventoryOwnerPortal";
        private const string CookiePurpose = "DigitalDive.Inventory.OwnerPortal.v1";

        [HttpGet]
        public ActionResult Login()
        {
            NoStore();
            var config = Configuration();
            if (config == null) return HttpNotFound();
            if (HasOwnerCookie(config)) return RedirectToAction("Index");
            return View();
        }

        [HttpPost]
        [ValidateAntiForgeryToken]
        public ActionResult Login(string username, string password)
        {
            NoStore();
            var config = Configuration();
            if (config == null) return HttpNotFound();

            if (OwnerPortalRateLimit.TryReserve(Request.UserHostAddress, DateTime.UtcNow)
                && config.Verify(username, password) && OwnerFactor.Accept(Request.Form["otp"]))
            {
                var ticket = MachineKey.Protect(BitConverter.GetBytes(DateTime.UtcNow.AddMinutes(20).Ticks),
                    CookiePurpose, config.Revision, OwnerFactor.Binding);
                SetCookie(HttpServerUtility.UrlTokenEncode(ticket), DateTime.UtcNow.AddMinutes(20));
                return RedirectToAction("Index");
            }

            ViewBag.Error = "Sign-in failed. Check your credentials or try again later.";
            return View();
        }

        [HttpPost]
        [ValidateAntiForgeryToken]
        public ActionResult Logout()
        {
            NoStore();
            var config = Configuration();
            if (config == null) return HttpNotFound();
            if (!HasOwnerCookie(config)) return RedirectToAction("Login");
            Session.Remove("Inventory.ProvisionWatch");
            SetCookie("", DateTime.UtcNow.AddDays(-1));
            return RedirectToAction("Login");
        }

        [HttpGet]
        public ActionResult Index()
        {
            NoStore();
            var config = Configuration();
            if (config == null) return HttpNotFound();
            if (!HasOwnerCookie(config)) return RedirectToAction("Login");

            try
            {
                if (SharedTenancy.Enabled)
                {
                    return View("Shared", SharedTenancy.Organizations());
                }
                if (ManagedInventory.Enabled)
                {
                    ViewBag.Jobs = CustomerJob.All();
                    ViewBag.Packages = PackageRevision.Names.ToDictionary(n => n, n => PackageRevision.History(n));
                    var customers = ManagedInventory.DirectoryMap().Values.Distinct()
                        .OrderBy(id => id).ToDictionary(id => id, id => ManagedInventory.History(id));
                    ViewBag.Generations = customers.Where(x => x.Value.Count == 0 && TenantEnrollment.Enabled(x.Key))
                        .ToDictionary(x => x.Key, x => TenantEnrollment.Generation(x.Key));
                    ViewBag.Pending = customers.Where(x => x.Value.Count == 0 && TenantEnrollment.Enabled(x.Key))
                        .ToDictionary(x => x.Key, x => TenantEnrollment.Pending(x.Key));
                    return View("Managed", customers);
                }
                var registry = SubscriptionRegistry.Load(Server.MapPath("~/App_Data/InventorySubscriptions"),
                    config.RegistryPublicKey, DateTimeOffset.UtcNow);
                return View(registry);
            }
            catch (ConfigurationErrorsException) { return Unavailable(); }
            catch (System.Data.SqlClient.SqlException) { return Unavailable(); }
            catch (InvalidOperationException) { return Unavailable(); }
            catch (CryptographicException) { return Unavailable(); }
            catch (IOException) { return Unavailable(); }
            catch (UnauthorizedAccessException) { return Unavailable(); }
        }

        [HttpPost]
        [ValidateAntiForgeryToken]
        public ActionResult SavePackage()
        {
            NoStore();
            var config = Configuration();
            if (!ManagedInventory.Enabled || config == null) return HttpNotFound();
            if (!HasOwnerCookie(config)) return RedirectToAction("Login");
            int revision;
            if (!Int32.TryParse(Request.Form["revision"], out revision)) return new HttpStatusCodeResult(400);
            try
            {
                TempData["Result"] = PackageRevision.Save(Request.Form["package"], revision,
                    Request.Form.GetValues("grant"), config.Username);
                return RedirectToAction("Index");
            }
            catch (ConfigurationErrorsException) { return Unavailable(); }
            catch (System.Data.SqlClient.SqlException) { return Unavailable(); }
            catch (InvalidOperationException) { return Unavailable(); }
            catch (CryptographicException) { return Unavailable(); }
            catch (IOException) { return Unavailable(); }
            catch (UnauthorizedAccessException) { return Unavailable(); }
        }

        [HttpPost]
        [ValidateAntiForgeryToken]
        public ActionResult Provision()
        {
            NoStore();
            var config=Configuration();
            if (!CustomerJob.Enabled || config==null) return HttpNotFound();
            if (!HasOwnerCookie(config)) return RedirectToAction("Login");
            try
            {
                Guid key;
                string operation=Request.Form["operation"];
                if (operation=="Queue")
                {
                    int version, duration;
                    var package=(Request.Form["plan"]??"").Split(':');
                    if (package.Length!=2 || !Int32.TryParse(package[1],out version) ||
                        !Int32.TryParse(Request.Form["duration"],out duration)) return new HttpStatusCodeResult(400);
                    var job=new CustomerJob { Job=Guid.NewGuid(),Tenant=Request.Form["tenant"],
                        Admin=Request.Form["login"],Business=Request.Form["business"],Contact=Request.Form["contact"],
                        Package=package[0],Version=version,Unit=Request.Form["unit"],Duration=duration };
                    if (!CustomerJob.Queue(job,config.Username))
                    {
                        TempData["Result"]="Check the unique customer ID, login, contact, saved package and duration.";
                        return RedirectToAction("Index");
                    }
                    key=job.Job;
                }
                else
                {
                    if (!Guid.TryParse(Request.Form["job"],out key)) return new HttpStatusCodeResult(400);
                    if (operation=="Retry") CustomerJob.Retry(key);
                    else if (operation=="Invite")
                    {
                        Session.Remove("Inventory.ProvisionWatch");
                        var job=CustomerJob.All().Single(j=>j.Job==key && j.State=="Ready");
                        if (ManagedInventory.History(job.Tenant).Count!=0 || TenantEnrollment.Generation(job.Tenant)!=0)
                            return RedirectToAction("Index");
                        var plan=PackageRevision.History(job.Package).Last();
                        if (plan.Revision!=job.Version)
                        {
                            TempData["Result"]="Package changed. Review the customer and invite from the prepared slot.";
                            return RedirectToAction("Index");
                        }
                        var invite=new Invitation { Business=job.Business, Contact=job.Contact, Grace=7 };
                        TempData["Result"]=ManagedInventory.Apply(job.Tenant,0,"Issue",plan.Grants.Split(','),
                            job.Duration,job.Unit,config.Username,job.Package+":"+job.Version,job.Admin,invite);
                        if (invite.Token!=null) return Handoff(job.Tenant,invite);
                        return RedirectToAction("Index");
                    }
                    else return new HttpStatusCodeResult(400);
                }
                Session["Inventory.ProvisionWatch"]=key.ToString();
                return RedirectToAction("Index");
            }
            catch (System.Data.SqlClient.SqlException ex)
            {
                if (ex.Number==2601 || ex.Number==2627)
                {
                    TempData["Result"]="Customer ID or admin login already reserved. Review the list.";
                    return RedirectToAction("Index");
                }
                return Unavailable();
            }
            catch (Exception) { return Unavailable(); }
        }

        private ActionResult Handoff(string id, Invitation invite)
        {
            Response.Headers["Referrer-Policy"] = "no-referrer";
            Response.Headers["Content-Security-Policy"] = "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'";
            var relative = Url.Action("Setup") + "#" + id + "." + invite.Token;
            ViewBag.Accepted = TryNotify(invite.Contact,relative);
            ViewBag.Link = relative;
            ViewBag.Customer = id;
            return View(SharedTenancy.Enabled ? "SharedHandoff" : "Handoff", invite);
        }

        [HttpPost]
        [ValidateAntiForgeryToken]
        public ActionResult CreateOrg()
        {
            NoStore();
            var config = Configuration();
            if (!SharedTenancy.Enabled || config == null) return HttpNotFound();
            if (!HasOwnerCookie(config)) return RedirectToAction("Login");
            try
            {
                int duration;
                Int32.TryParse(Request.Form["duration"], out duration);
                var result = SharedTenancy.Create(Request.Form["business"], Request.Form["tenant"],
                    Request.Form["login"], Request.Form["contact"], Request.Form.GetValues("grant"),
                    duration, Request.Form["unit"], config.Username);
                if (result != null && result.StartsWith("CREATED:", StringComparison.Ordinal))
                {
                    var tenant = (Request.Form["tenant"] ?? "").Trim().ToLowerInvariant();
                    var token = result.Substring(("CREATED:" + tenant + ".").Length);
                    var invite = new Invitation { Business = Request.Form["business"], Contact = Request.Form["contact"], Token = token };
                    return Handoff(tenant, invite);
                }
                TempData["Result"] = result;
                return RedirectToAction("Index");
            }
            catch (Exception) { return Unavailable(); }
        }

        [HttpPost]
        [ValidateAntiForgeryToken]
        public ActionResult Manage()
        {
            NoStore();
            var config = Configuration();
            if (SharedTenancy.Enabled && config != null)
            {
                if (!HasOwnerCookie(config)) return RedirectToAction("Login");
                try
                {
                    int duration;
                    Int32.TryParse(Request.Form["amount"], out duration);
                    TempData["Result"] = SharedTenancy.Apply(Request.Form["customer"], Request.Form["operation"],
                        Request.Form.GetValues("grant"), duration, Request.Form["unit"], config.Username);
                    return RedirectToAction("Index");
                }
                catch (Exception) { return Unavailable(); }
            }
            if (!ManagedInventory.Enabled || config == null) return HttpNotFound();
            if (!HasOwnerCookie(config)) return RedirectToAction("Login");
            try
            {
                int revision, duration, grace, generation;
                if (!Int32.TryParse(Request.Form["revision"], out revision) ||
                    !ManagedInventory.DirectoryMap().Values.Contains(Request.Form["customer"]))
                    return new HttpStatusCodeResult(400);
                var id = Request.Form["customer"];
                bool onboarding = TenantEnrollment.Enabled(id) && revision == 0;
                if (onboarding && Request.Form["operation"] == "Revoke")
                {
                    Guid number;
                    if (!Guid.TryParse(Request.Form["number"],out number)) return new HttpStatusCodeResult(400);
                    TenantEnrollment.Revoke(id,number,config.Username);
                    TempData["Result"] = "Invitation revoked.";
                    return RedirectToAction("Index");
                }
                if (onboarding && Request.Form["operation"] != "CreateAdmin") return new HttpStatusCodeResult(400);
                if (!onboarding && Request.Form["operation"] == "CreateAdmin") return new HttpStatusCodeResult(409);
                Int32.TryParse(Request.Form["amount"], out duration);
                var invite = new Invitation { Business = Request.Form["business"], Contact = Request.Form["contact"],
                    Generation = Int32.TryParse(Request.Form["generation"],out generation) ? generation : -1,
                    Grace = Int32.TryParse(Request.Form["grace"],out grace) ? grace : -1 };
                if (onboarding && (!invite.Valid() || Request.Form["newPassword"] != null)) return new HttpStatusCodeResult(400);
                TempData["Result"] = ManagedInventory.Apply(Request.Form["customer"], revision,
                    onboarding ? "Issue" : Request.Form["operation"], Request.Form.GetValues("grant"), duration,
                    Request.Form["unit"], config.Username, Request.Form["snapshot"], Request.Form["admin"],
                    invite);
                if (invite.Token != null) return Handoff(id,invite);
                return RedirectToAction("Index");
            }
            catch (ConfigurationErrorsException) { return Unavailable(); }
            catch (System.Data.SqlClient.SqlException) { return Unavailable(); }
            catch (InvalidOperationException) { return Unavailable(); }
            catch (CryptographicException) { return Unavailable(); }
            catch (IOException) { return Unavailable(); }
            catch (UnauthorizedAccessException) { return Unavailable(); }
        }

        [HttpPost]
        [ValidateAntiForgeryToken]
        public ActionResult Record()
        {
            if (ManagedInventory.Enabled) return HttpNotFound();
            NoStore();
            var config = Configuration();
            if (config == null) return HttpNotFound();
            if (!HasOwnerCookie(config)) return RedirectToAction("Login");

            try
            {
                var file = Request.Files["license"];
                int months;
                if (file == null || file.ContentLength < 1 || file.ContentLength > 8192
                    || !Int32.TryParse(Request.Form["months"], out months))
                    TempData["Result"] = "Choose a signed file up to 8 KB and its term.";
                else
                {
                    using (var reader = new StreamReader(file.InputStream))
                        TempData["Result"] = SubscriptionRegistry.Record(
                            Server.MapPath("~/App_Data/InventorySubscriptions"), config.RegistryPublicKey,
                            Request.Form["customer"], reader.ReadToEnd(), months, Request.Form["operation"],
                            DateTimeOffset.UtcNow);
                }
                return RedirectToAction("Index");
            }
            catch (IOException) { return Unavailable(); }
            catch (UnauthorizedAccessException) { return Unavailable(); }
        }

        // Opt-in, explicit HTTPS origin. Never construct an email from the incoming Host header.
        private static bool TryNotify(string recipient, string relative)
        {
            Uri origin;
            var settings = ConfigurationManager.AppSettings;
            if (settings["Inventory.SendInvites"] != "true" ||
                !Uri.TryCreate(settings["Inventory.PublicOrigin"],UriKind.Absolute,out origin) ||
                origin.Scheme != "https" || origin.AbsolutePath != "/" || origin.UserInfo != "" ||
                origin.Query != "" || origin.Fragment != "") return false;
            try
            {
                using (var client = new System.Net.Mail.SmtpClient())
                using (var message = new System.Net.Mail.MailMessage())
                {
                    client.EnableSsl = true;
                    client.DeliveryMethod = System.Net.Mail.SmtpDeliveryMethod.Network;
                    client.Timeout = 10000;
                    message.To.Add(recipient);
                    message.Subject = "Set up your Inventory login";
                    message.Body = "Use this private link within 30 minutes. If unexpected, ignore it.\r\n" +
                        origin.GetLeftPart(UriPartial.Authority) + relative;
                    client.Send(message);
                    return true;
                }
            }
            catch (Exception) { return false; } // Never log message bodies, recipient or SMTP exceptions.
        }

        [HttpGet]
        public ActionResult Setup()
        {
            NoStore();
            if ((!ManagedInventory.Enabled && !SharedTenancy.Enabled) || !Request.IsSecureConnection) return HttpNotFound();
            Response.Headers["Referrer-Policy"] = "no-referrer";
            Response.Headers["Content-Security-Policy"] = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; form-action 'self'; base-uri 'none'";
            return View();
        }

        [HttpPost, ValidateAntiForgeryToken, ActionName("Setup")]
        public ActionResult CompleteSetup()
        {
            NoStore();
            if ((!ManagedInventory.Enabled && !SharedTenancy.Enabled) || !Request.IsSecureConnection) return HttpNotFound();
            try
            {
                if (SharedTenancy.Enabled)
                {
                    if (SharedTenancy.Activate(Request.Form["tenant"], Request.Form["token"],
                        Request.Unvalidated.Form["password"], Request.Unvalidated.Form["confirmation"]))
                        return RedirectToAction("Login", "UserManagement");
                    return new HttpStatusCodeResult(400);
                }
                if (TenantEnrollment.Activate(Request.Form["tenant"],Request.Form["token"],
                    Request.Unvalidated.Form["password"],Request.Unvalidated.Form["confirmation"]))
                    return RedirectToAction("Login","UserManagement");
            }
            catch (Exception) { return Unavailable(); }
            return new HttpStatusCodeResult(400);
        }

        private OwnerPortalCredentials Configuration()
        {
            var settings = ConfigurationManager.AppSettings;
            if (!Request.IsSecureConnection || (!ManagedInventory.Enabled && settings["Inventory.LicensingMode"] != null)
                || settings["Inventory.CustomerId"] != null || settings["Inventory.LicensePublicKey"] != null)
                return null;
            return OwnerPortalCredentials.Load(Server.MapPath("~/App_Data/InventoryOwnerPortal.json"));
        }

        private bool HasOwnerCookie(OwnerPortalCredentials config)
        {
            var cookie = Request.Cookies[CookieName];
            if (cookie == null || String.IsNullOrEmpty(cookie.Value) || cookie.Value.Length > 1024)
                return false;
            try
            {
                var bytes = HttpServerUtility.UrlTokenDecode(cookie.Value);
                if (bytes == null) return false;
                var ticket = MachineKey.Unprotect(bytes, CookiePurpose, config.Revision, OwnerFactor.Binding);
                return ticket != null && ticket.Length == sizeof(long) && BitConverter.ToInt64(ticket, 0) > DateTime.UtcNow.Ticks;
            }
            catch (CryptographicException) { return false; }
            catch (ArgumentException) { return false; }
            catch (FormatException) { return false; }
        }

        private void SetCookie(string value, DateTime expires)
        {
            Response.Cookies.Set(new HttpCookie(CookieName, value)
            {
                HttpOnly = true,
                Secure = true,
                SameSite = SameSiteMode.Strict,
                Path = Url.Content("~/SubscriptionAdmin"),
                Expires = expires
            });
        }

        private void NoStore()
        {
            Response.Cache.SetCacheability(HttpCacheability.NoCache);
            Response.Cache.SetNoStore();
            Response.Headers["Referrer-Policy"] = "no-referrer";
            Response.Headers["X-Frame-Options"] = "DENY";
            Response.Headers["X-Robots-Tag"] = "noindex, nofollow";
        }

        private ActionResult Unavailable()
        {
            Response.StatusCode = 503;
            Response.TrySkipIisCustomErrors = true;
            return Content("License status unavailable. Reload the owner dashboard before retrying. Check private storage and tenant setup.", "text/plain");
        }
    }
}
