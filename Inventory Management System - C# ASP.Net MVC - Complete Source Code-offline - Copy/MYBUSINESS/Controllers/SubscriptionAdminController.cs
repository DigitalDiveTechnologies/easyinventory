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
                && config.Verify(username, password))
            {
                var ticket = MachineKey.Protect(BitConverter.GetBytes(DateTime.UtcNow.AddMinutes(20).Ticks),
                    CookiePurpose, config.Revision);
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
                if (ManagedInventory.Enabled)
                {
                    ViewBag.Packages = PackageRevision.Names.ToDictionary(n => n, n => PackageRevision.History(n));
                    return View("Managed", ManagedInventory.DirectoryMap().Values.Distinct()
                        .OrderBy(id => id).ToDictionary(id => id, id => ManagedInventory.History(id)));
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
        public ActionResult Manage()
        {
            NoStore();
            var config = Configuration();
            if (!ManagedInventory.Enabled || config == null) return HttpNotFound();
            if (!HasOwnerCookie(config)) return RedirectToAction("Login");
            try
            {
                int revision, duration;
                if (!Int32.TryParse(Request.Form["revision"], out revision) ||
                    !ManagedInventory.DirectoryMap().Values.Contains(Request.Form["customer"]))
                    return new HttpStatusCodeResult(400);
                var id = Request.Form["customer"];
                bool onboarding = TenantEnrollment.Enabled(id) && revision == 0;
                if (onboarding && Request.Form["operation"] != "CreateAdmin") return new HttpStatusCodeResult(400);
                if (!onboarding && Request.Form["operation"] == "CreateAdmin") return new HttpStatusCodeResult(409);
                Int32.TryParse(Request.Form["amount"], out duration);
                TempData["Result"] = ManagedInventory.Apply(Request.Form["customer"], revision,
                    onboarding ? "Issue" : Request.Form["operation"], Request.Form.GetValues("grant"), duration,
                    Request.Form["unit"], config.Username, Request.Form["snapshot"], Request.Form["admin"],
                    Request.Unvalidated.Form["newPassword"], Request.Unvalidated.Form["confirmation"]);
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
                var ticket = MachineKey.Unprotect(bytes, CookiePurpose, config.Revision);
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
