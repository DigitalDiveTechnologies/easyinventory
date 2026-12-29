using System;
using System.Data.Entity;
using System.Linq;
using System.Web.Mvc;
using MYBUSINESS.Models;

namespace MYBUSINESS.Controllers
{
    public class ProductsController : Controller
    {
        private readonly BusinessContext db = new BusinessContext();

        [HttpGet]
        public ActionResult Index()
        {
            PrepareCatalogOptions();
            return View(db.Products.Include(p => p.Supplier).Include(p => p.Location).OrderBy(p => p.Id).ToList());
        }

        [HttpGet]
        public ActionResult SearchData(string suppId, string q = null, string stockStatus = null, int? locationId = null)
        {
            // Preserve the existing endpoint while validating filters and using EF parameters.
            IQueryable<Product> products = db.Products.Include(p => p.Supplier).Include(p => p.Location);
            int supplierId;
            if (!String.IsNullOrWhiteSpace(suppId))
            {
                if (!Int32.TryParse(suppId.Trim(), out supplierId) || supplierId < 1)
                    return new HttpStatusCodeResult(400, "Invalid supplier");
                products = products.Where(p => p.SupplierId == supplierId);
            }
            if (!ModelState.IsValid || (locationId.HasValue && locationId.Value < 1))
                return new HttpStatusCodeResult(400, "Invalid location");
            if (locationId.HasValue)
                products = products.Where(p => p.LocationId == locationId.Value);

            q = (q ?? "").Trim();
            if (q.Length > 200) return new HttpStatusCodeResult(400, "Search is too long");
            if (q.Length > 0)
            {
                int id;
                bool hasId = Int32.TryParse(q, out id);
                products = products.Where(p => (hasId && p.Id == id) ||
                    p.Name.Contains(q) || p.BarCode.Contains(q) ||
                    p.RackPosition.Contains(q) || p.Remarks.Contains(q));
            }

            // Stock and reorder thresholds use individual units, not pack counts.
            // A missing stock or reorder value is unknown/unconfigured, never invented.
            switch (stockStatus ?? "")
            {
                case "": break;
                case "out": products = products.Where(p => p.Stock.HasValue && p.Stock.Value <= 0); break;
                case "low":
                    products = products.Where(p => p.Stock.HasValue && p.Stock.Value > 0 &&
                        p.ReOrder.HasValue && p.ReOrder.Value >= 0 && p.Stock.Value <= p.ReOrder.Value);
                    break;
                case "available":
                    products = products.Where(p => p.Stock.HasValue && p.Stock.Value > 0 &&
                        (!p.ReOrder.HasValue || p.ReOrder.Value < 0 || p.Stock.Value > p.ReOrder.Value));
                    break;
                case "unknown": products = products.Where(p => !p.Stock.HasValue); break;
                default: return new HttpStatusCodeResult(400, "Invalid stock status");
            }

            return PartialView("_SelectedProducts", products.OrderBy(p => p.Id).ToList());
        }

        [HttpGet]
        public ActionResult Details(int? id)
        {
            if (!id.HasValue) return new HttpStatusCodeResult(400);
            var product = db.Products.Include(p => p.Supplier).Include(p => p.Location)
                .SingleOrDefault(p => p.Id == id.Value);
            if (product == null) return HttpNotFound();
            return View(product);
        }

        private void PrepareCatalogOptions()
        {
            // Only the information required to identify a supplier is sent to this page.
            ViewBag.Suppliers = db.Suppliers.OrderBy(s => s.Name)
                .Select(s => new { s.Id, s.Name }).ToList()
                .Select(s => new SelectListItem { Value = s.Id.ToString(), Text = s.Name }).ToList();
            ViewBag.Locations = new SelectList(db.Locations.OrderBy(l => l.Name).ToList(), "Id", "Name");
        }

        // GET: Products/Create
        [HttpGet]
        public ActionResult Create()
        {
            int maxId = db.Products.Select(p => (int?)p.Id).Max() ?? 0;
            int suggestedId = checked(maxId + 1);
            ViewBag.SuggestedId = suggestedId;
            PrepareCatalogOptions();
            return View(new Product { Id = suggestedId, PurchasePrice = 0,
                SalePrice = 0, Stock = 0, PerPack = 1, Saleable = true });
        }

        private void ValidatePricing(Product product)
        {
            if (product.PurchasePrice < 0 || decimal.Round(product.PurchasePrice, 2) != product.PurchasePrice)
                ModelState.AddModelError("PurchasePrice", "Use a nonnegative price with at most two decimal places.");
            if (product.SalePrice < 0 || decimal.Round(product.SalePrice, 2) != product.SalePrice)
                ModelState.AddModelError("SalePrice", "Use a nonnegative price with at most two decimal places.");
            if (!(product.PerPack >= 1))
                ModelState.AddModelError("PerPack", "Per Pack must be at least one.");
        }

        private void ValidateCatalog(Product product)
        {
            // Limits match the existing EDMX and SQL schema; no runtime migration.
            if (String.IsNullOrWhiteSpace(product.Name) || product.Name.Length > 500)
                ModelState.AddModelError("Name", "Enter a product name of up to 500 characters.");
            if (product.BarCode != null && product.BarCode.Length > 100)
                ModelState.AddModelError("BarCode", "Barcode must be at most 100 characters.");
            if (product.RackPosition != null && product.RackPosition.Length > 100)
                ModelState.AddModelError("RackPosition", "Rack position must be at most 100 characters.");
            if (product.Remarks != null && product.Remarks.Length > 1000)
                ModelState.AddModelError("Remarks", "Notes must be at most 1000 characters.");
            if (product.ReOrder.HasValue && product.ReOrder.Value < 0)
                ModelState.AddModelError("ReOrder", "Reorder threshold must be zero or greater.");
            if (product.LocationId.HasValue && !db.Locations.Any(l => l.Id == product.LocationId.Value))
                ModelState.AddModelError("LocationId", "Select an existing location.");
        }

        // Opening stock is entered in packs and stored in individual units, as before.
        [HttpPost]
        [ValidateAntiForgeryToken]
        public ActionResult Create([Bind(Include = "Id,Name,PurchasePrice,SalePrice,Stock,SupplierId,Saleable,PerPack,BarCode,RackPosition,ReOrder,LocationId,Remarks")] Product product)
        {
            decimal openingPacks = product.Stock ?? 0m;
            decimal openingUnits = 0m;
            if (openingPacks < 0)
                ModelState.AddModelError("Stock", "Opening stock cannot be negative.");
            else if (product.PerPack.HasValue && product.PerPack.Value >= 1)
            {
                const decimal maxUnits = 9999999999999999.99m; // SQL decimal(18,2)
                if (openingPacks > maxUnits / product.PerPack.Value)
                    ModelState.AddModelError("Stock", "Opening stock exceeds the supported amount.");
                else
                {
                    openingUnits = openingPacks * product.PerPack.Value;
                    if (openingUnits > maxUnits || decimal.Round(openingUnits, 2) != openingUnits)
                        ModelState.AddModelError("Stock", "Opening stock must convert to units with at most two decimal places.");
                }
            }
            ValidatePricing(product);
            ValidateCatalog(product);
            if (product.Id < 1 || db.Products.Any(p => p.Id == product.Id))
                ModelState.AddModelError("Id", "This record ID is unavailable. Reload and try again.");
            if (!db.Suppliers.Any(s => s.Id == product.SupplierId))
                ModelState.AddModelError("SupplierId", "Select an existing supplier.");

            if (ModelState.IsValid)
            {
                product.Stock = openingUnits;
                db.Products.Add(product);
                try
                {
                    db.SaveChanges();
                    return RedirectToAction("Index");
                }
                catch (System.Data.Entity.Infrastructure.DbUpdateException)
                {
                    ModelState.AddModelError("", "The product could not be saved. Reload and check the supplier, location and record ID.");
                    db.Entry(product).State = EntityState.Detached;
                    product.Stock = openingPacks;
                }
            }
            PrepareCatalogOptions();
            ViewBag.SuggestedId = product.Id;
            ViewBag.SuppName = db.Suppliers.Where(s => s.Id == product.SupplierId).Select(s => s.Name).FirstOrDefault();
            return View(product);
        }

        [HttpGet]
        public ActionResult Edit(int? id)
        {
            if (!id.HasValue) return new HttpStatusCodeResult(400);
            var product = db.Products.Include(p => p.Supplier).SingleOrDefault(p => p.Id == id.Value);
            if (product == null) return HttpNotFound();
            PrepareCatalogOptions();
            ViewBag.SuppName = product.Supplier != null ? product.Supplier.Name : "";
            return View(product);
        }

        [HttpPost]
        [ValidateAntiForgeryToken]
        public ActionResult Edit([Bind(Include = "Id,Name,PurchasePrice,SalePrice,Saleable,PerPack,BarCode,RackPosition,ReOrder,LocationId,Remarks")] Product product)
        {
            var existing = db.Products.Include(p => p.Supplier).SingleOrDefault(p => p.Id == product.Id);
            if (existing == null) return HttpNotFound();
            // Older clients do not post the new fields. Do not erase their current values.
            if (!ValueProvider.ContainsPrefix("BarCode")) product.BarCode = existing.BarCode;
            if (!ValueProvider.ContainsPrefix("RackPosition")) product.RackPosition = existing.RackPosition;
            if (!ValueProvider.ContainsPrefix("ReOrder")) product.ReOrder = existing.ReOrder;
            if (!ValueProvider.ContainsPrefix("LocationId")) product.LocationId = existing.LocationId;
            if (!ValueProvider.ContainsPrefix("Remarks")) product.Remarks = existing.Remarks;

            ValidatePricing(product);
            ValidateCatalog(product);
            if (ModelState.IsValid)
            {
                // Modify only editable metadata on the tracked entity. In particular, never
                // write posted Stock, SupplierId, totalPiece, Image or creation timestamps.
                // Pack size changes do not change the physical number of units on hand.
                existing.Name = product.Name;
                existing.PurchasePrice = product.PurchasePrice;
                existing.SalePrice = product.SalePrice;
                existing.Saleable = product.Saleable;
                existing.PerPack = product.PerPack;
                existing.BarCode = product.BarCode;
                existing.RackPosition = product.RackPosition;
                existing.ReOrder = product.ReOrder;
                existing.LocationId = product.LocationId;
                existing.Remarks = product.Remarks;
                try
                {
                    db.SaveChanges();
                    return RedirectToAction("Index");
                }
                catch (System.Data.Entity.Infrastructure.DbUpdateException)
                {
                    ModelState.AddModelError("", "The product could not be saved. Reload and try again.");
                }
            }
            PrepareCatalogOptions();
            ViewBag.SuppName = existing.Supplier != null ? existing.Supplier.Name : "";
            product.SupplierId = existing.SupplierId;
            product.Stock = existing.Stock;
            return View(product);
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing) db.Dispose();
            base.Dispose(disposing);
        }
    }
}
