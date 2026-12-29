using System;
using System.Data.Entity;
using System.Globalization;
using System.Linq;
using System.Web;
using System.Web.Helpers;
using System.Web.Mvc;
using MYBUSINESS.CustomClasses;
using MYBUSINESS.Models;

namespace MYBUSINESS.Controllers
{
    // No independent login, database, bearer credentials or write pathway. The
    // global LMSFilter checks current tenant policy on every request before EF.
    [NoCache]
    public sealed class InventoryMobileController : Controller
    {
        private const int PageSize = 50;
        private const int MaxPage = 10000;
        private readonly BusinessContext db = new BusinessContext();

        protected override void OnActionExecuting(ActionExecutingContext context)
        {
            Response.TrySkipIisCustomErrors = true;
            // Legacy installs also require HTTPS on the native API. No mobile
            // data is served to missing, disabled or stale employee identities.
            var employee = HttpContext.Session == null ? null : HttpContext.Session["CurrentUser"] as Employee;
            if (!Request.IsSecureConnection || employee == null || String.IsNullOrEmpty(employee.Login))
            {
                context.Result = new HttpStatusCodeResult(403);
                return;
            }
            if (!db.Employees.AsNoTracking().Any(e => e.Id == employee.Id && e.Login == employee.Login && e.IsActive == 1))
            {
                HttpContext.Session.Clear();
                HttpContext.Session.Abandon();
                context.Result = new HttpStatusCodeResult(403);
                return;
            }
            base.OnActionExecuting(context);
        }

        [HttpGet, ActionName("Session")]
        public ActionResult SessionInfo()
        {
            // Framework-generated form token, used only for existing POST logout.
            string oldToken = Request.Cookies[AntiForgeryConfig.CookieName] == null ? null :
                Request.Cookies[AntiForgeryConfig.CookieName].Value;
            string newToken, formToken;
            AntiForgery.GetTokens(oldToken, out newToken, out formToken);
            if (newToken != null)
                Response.Cookies.Set(new HttpCookie(AntiForgeryConfig.CookieName, newToken)
                {
                    HttpOnly = true, Secure = true, Path = String.IsNullOrEmpty(Request.ApplicationPath) ? "/" : Request.ApplicationPath
                });
            var features = Feature.Catalog.SelectMany(f => f.Actions.Select(a => f.Id + "." + a))
                .Where(ManagedInventory.Can).ToArray();
            return Json(new { authenticated = true, features, antiForgeryToken = formToken }, JsonRequestBehavior.AllowGet);
        }

        [HttpGet]
        public ActionResult Products(int page = 1, string q = null)
        {
            if (!ManagedInventory.Can("products.View")) return new HttpStatusCodeResult(403);
            return CatalogPage(page, q, ManagedInventory.Can("stock.View"));
        }

        [HttpGet]
        public ActionResult Stock(int page = 1, string q = null)
        {
            if (!ManagedInventory.Can("stock.View")) return new HttpStatusCodeResult(403);
            return CatalogPage(page, q, true);
        }

        private ActionResult CatalogPage(int page, string q, bool includeStock)
        {
            q = (q ?? String.Empty).Trim();
            if (!ValidPage(page) || q.Length > 100) return new HttpStatusCodeResult(400);
            IQueryable<Product> products = db.Products.AsNoTracking();
            if (q.Length > 0)
                products = products.Where(p => (p.Name != null && p.Name.Contains(q)) ||
                    (p.BarCode != null && p.BarCode.Contains(q)));
            var rows = products.OrderBy(p => p.Id).Skip((page - 1) * PageSize).Take(PageSize + 1)
                .Select(p => new { id = p.Id, name = p.Name, barcode = p.BarCode,
                    salePrice = p.SalePrice, stock = includeStock ? p.Stock : (decimal?)null,
                    perPack = p.PerPack, saleable = p.Saleable }).ToList();
            return Json(new { items = rows.Take(PageSize).ToArray(), page, hasMore = rows.Count > PageSize }, JsonRequestBehavior.AllowGet);
        }

        [HttpGet]
        public ActionResult Sales(int page = 1)
        {
            if (!ManagedInventory.Can("sales.View")) return new HttpStatusCodeResult(403);
            if (!ValidPage(page)) return new HttpStatusCodeResult(400);
            var rows = db.SOes.AsNoTracking().OrderByDescending(s => s.Date).ThenByDescending(s => s.Id)
                .Skip((page - 1) * PageSize).Take(PageSize + 1)
                .Select(s => new { id = s.Id, date = s.Date, total = s.BillAmount }).ToList();
            var items = rows.Take(PageSize).Select(s => new { s.id,
                date = s.date.HasValue ? s.date.Value.ToString("yyyy-MM-dd'T'HH:mm:ss", CultureInfo.InvariantCulture) : null,
                s.total }).ToArray();
            return Json(new { items, page, hasMore = rows.Count > PageSize }, JsonRequestBehavior.AllowGet);
        }

        private bool ValidPage(int page)
        {
            return ModelState.IsValid && page > 0 && page <= MaxPage;
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing) db.Dispose();
            base.Dispose(disposing);
        }
    }
}
