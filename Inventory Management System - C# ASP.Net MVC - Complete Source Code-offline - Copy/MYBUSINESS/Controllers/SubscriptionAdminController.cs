using System;
using System.Configuration;
using System.IO;
using System.Web;
using System.Web.Mvc;
using MYBUSINESS.CustomClasses;
using MYBUSINESS.Models;

namespace MYBUSINESS.Controllers
{
    public sealed class SubscriptionAdminController : Controller
    {
        [HttpGet]
        public ActionResult Index()
        {
            var settings = ConfigurationManager.AppSettings;
            var employee = Session == null ? null : Session["CurrentUser"] as Employee;

            // Owner portal is opt-in and must not be enabled on customer instances.
            bool isCustomer = settings["Inventory.LicensingMode"] != null
                || settings["Inventory.CustomerId"] != null
                || settings["Inventory.LicensePublicKey"] != null;
            if (!OwnerPortalAccess.Allows(Request.IsSecureConnection, settings["Inventory.OperatorPortalEnabled"],
                isCustomer, settings["Inventory.OperatorOwnerEmployeeId"], employee == null ? (int?)null : employee.Id))
                return HttpNotFound();

            Response.Cache.SetCacheability(HttpCacheability.NoCache);
            Response.Cache.SetNoStore();
            Response.Headers["X-Frame-Options"] = "DENY";
            Response.Headers["X-Robots-Tag"] = "noindex, nofollow";

            string publicKey = settings["Inventory.OperatorRegistryPublicKey"];
            if (String.IsNullOrWhiteSpace(publicKey))
                return Unavailable();

            try
            {
                var registry = SubscriptionRegistry.Load(Server.MapPath("~/App_Data/InventorySubscriptions"),
                    publicKey, DateTimeOffset.UtcNow);
                return View(registry);
            }
            catch (IOException) { return Unavailable(); }
            catch (UnauthorizedAccessException) { return Unavailable(); }
        }

        private ActionResult Unavailable()
        {
            Response.StatusCode = 503;
            Response.TrySkipIisCustomErrors = true;
            return Content("Subscription registry is unavailable. Check the private registry setup.", "text/plain");
        }
    }
}
