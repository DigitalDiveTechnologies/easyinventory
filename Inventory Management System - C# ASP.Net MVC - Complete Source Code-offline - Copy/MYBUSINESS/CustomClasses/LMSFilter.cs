using MYBUSINESS.CustomClasses;
using System;
using System.Configuration;
using System.IO;
using System.Web;
using System.Web.Mvc;
using System.Web.Routing;

namespace LMSMYBUSINESS.Models
{
    public sealed class LMSFilter : FilterAttribute, IAuthorizationFilter
    {
        public void OnAuthorization(AuthorizationContext filterContext)
        {
            // The sealed owner controller performs its own independent authorization.
            if (filterContext.Controller.GetType() == typeof(MYBUSINESS.Controllers.SubscriptionAdminController))
                return;

            var context = filterContext.HttpContext;
            if (ManagedInventory.Enabled)
            {
                context.Response.Cache.SetCacheability(HttpCacheability.NoCache);
                context.Response.Cache.SetNoStore();
                var method = filterContext.ActionDescriptor as ReflectedActionDescriptor;
                if (method == null || !ManagedInventory.Authorize(
                    method.ControllerDescriptor.ControllerName, method.MethodInfo.Name))
                {
                    context.Response.TrySkipIisCustomErrors = true;
                    filterContext.Result = new HttpStatusCodeResult(403);
                }
                return;
            }
            if (!HasActiveLicense(context))
            {
                context.Response.StatusCode = 403;
                context.Response.TrySkipIisCustomErrors = true;
                context.Response.Cache.SetCacheability(HttpCacheability.NoCache);
                context.Response.Cache.SetNoStore();
                filterContext.Result = new ContentResult
                {
                    Content = "Inventory access is unavailable. Contact Digital Dive to check or renew your subscription.",
                    ContentType = "text/plain"
                };
                return;
            }

            var route = filterContext.RouteData.Values;
            var controller = Convert.ToString(route["controller"]);
            var action = Convert.ToString(route["action"]);

            if (context.Session != null && context.Session["CurrentUser"] != null)
                return;
            if (String.Equals(controller, "Account", StringComparison.OrdinalIgnoreCase))
                return;
            if (String.Equals(controller, "UserManagement", StringComparison.OrdinalIgnoreCase)
                && String.Equals(action, "Login", StringComparison.OrdinalIgnoreCase))
                return;

            filterContext.Result = new RedirectToRouteResult(new RouteValueDictionary
            {
                { "controller", "UserManagement" }, { "action", "Login" }
            });
        }

        private static bool HasActiveLicense(HttpContextBase context)
        {
            var settings = ConfigurationManager.AppSettings;
            string mode = settings["Inventory.LicensingMode"];
            string customer = settings["Inventory.CustomerId"];
            string publicKey = settings["Inventory.LicensePublicKey"];
            // Only an entirely unconfigured legacy install remains unchanged.
            if (mode == null && customer == null && publicKey == null) return true;
            if (!String.Equals(mode, "Required", StringComparison.Ordinal)) return false;

            try
            {
                string path = context.Server.MapPath("~/App_Data/inventory-license.txt");
                using (var reader = new StreamReader(path))
                {
                    // Read at most one character beyond the supported token size.
                    var buffer = new char[8193];
                    int length = reader.ReadBlock(buffer, 0, buffer.Length);
                    return License.IsActive(new String(buffer, 0, length), customer, publicKey, DateTimeOffset.UtcNow);
                }
            }
            catch (IOException) { return false; }
            catch (UnauthorizedAccessException) { return false; }
        }
    }
}
