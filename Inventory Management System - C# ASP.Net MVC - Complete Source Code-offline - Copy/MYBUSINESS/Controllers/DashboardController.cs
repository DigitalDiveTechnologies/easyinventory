using System;
using System.Collections.Generic;
using System.Data.Entity;
using System.Linq;
using System.Web.Mvc;
using MYBUSINESS.CustomClasses;
using MYBUSINESS.Models;

namespace MYBUSINESS.Controllers
{
    public class DashboardController : Controller
    {
        private readonly BusinessContext db = new BusinessContext();

        public sealed class DayRow
        {
            public DateTime Date { get; set; }
            public decimal Sales { get; set; }
            public decimal Purchases { get; set; }
        }

        public sealed class StockRow
        {
            public string Name { get; set; }
            public decimal Stock { get; set; }
        }

        public sealed class ActivityRow
        {
            public DateTime Date { get; set; }
            public string Kind { get; set; }
            public int? Serial { get; set; }
            public string Account { get; set; }
            public decimal Net { get; set; }
        }

        public sealed class Workspace
        {
            public int Days { get; set; }
            public DateTime From { get; set; }
            public DateTime Through { get; set; }
            public bool SalesAccess { get; set; }
            public bool PurchasesAccess { get; set; }
            public bool StockAccess { get; set; }
            public decimal? Receivables { get; set; }
            public decimal? Payables { get; set; }
            public int LowStockCount { get; set; }
            public int StockThreshold { get; set; }
            public bool HasOrders { get; set; }
            public List<DayRow> Trend { get; set; }
            public List<StockRow> Stock { get; set; }
            public List<ActivityRow> Recent { get; set; }
        }

        public ActionResult Index(int? days)
        {
            if (!ManagedInventory.Can("dashboard.View")) return new HttpStatusCodeResult(403);
            var count = days == 7 ? 7 : 30;
            var today = TimeZoneInfo.ConvertTimeFromUtc(DateTime.UtcNow,
                TimeZoneInfo.FindSystemTimeZoneById("Pakistan Standard Time")).Date;
            var from = today.AddDays(1 - count);
            var end = today.AddDays(1);
            var model = new Workspace
            {
                Days = count, From = from, Through = today,
                SalesAccess = ManagedInventory.Can("sales.View"),
                PurchasesAccess = ManagedInventory.Can("purchases.View"),
                StockAccess = ManagedInventory.Can("stock.View") && ManagedInventory.Can("products.View"),
                StockThreshold = 5,
                Trend = Enumerable.Range(0, count).Select(n => new DayRow { Date = from.AddDays(n) }).ToList(),
                Stock = new List<StockRow>(), Recent = new List<ActivityRow>()
            };
            var byDate = model.Trend.ToDictionary(x => x.Date);
            if (model.SalesAccess)
            {
                var orders = db.SOes.AsNoTracking().Where(x => x.Date >= from && x.Date < end);
                var daily = orders.GroupBy(x => DbFunctions.TruncateTime(x.Date)).Select(g => new
                {
                    Date = g.Key,
                    Net = g.Sum(x => (x.SaleOrderAmount ?? 0m) - (x.SaleReturnAmount ?? 0m) - (x.Discount ?? 0m))
                }).ToList();
                foreach (var day in daily) if (day.Date.HasValue) byDate[day.Date.Value].Sales = day.Net;
                model.HasOrders |= daily.Count > 0;
                var showAccounts = ManagedInventory.Can("customers.View");
                model.Recent.AddRange(orders.OrderByDescending(x => x.Date).ThenByDescending(x => x.SOSerial).Take(5)
                    .Select(x => new ActivityRow
                    {
                        Date = x.Date.Value, Kind = x.SaleReturn == true ? "Sales return" : "Sale",
                        Serial = x.SOSerial, Account = showAccounts ? x.Customer.Name : null,
                        Net = (x.SaleOrderAmount ?? 0m) - (x.SaleReturnAmount ?? 0m) - (x.Discount ?? 0m)
                    }).ToList());
                if (showAccounts)
                    model.Receivables = db.Customers.Where(x => x.Balance > 0).Sum(x => x.Balance) ?? 0m;
            }
            if (model.PurchasesAccess)
            {
                var orders = db.POes.AsNoTracking().Where(x => x.Date >= from && x.Date < end);
                var daily = orders.GroupBy(x => DbFunctions.TruncateTime(x.Date)).Select(g => new
                {
                    Date = g.Key,
                    Net = g.Sum(x => (x.PurchaseOrderAmount ?? 0m) - (x.PurchaseReturnAmount ?? 0m) - (x.Discount ?? 0m))
                }).ToList();
                foreach (var day in daily) if (day.Date.HasValue) byDate[day.Date.Value].Purchases = day.Net;
                model.HasOrders |= daily.Count > 0;
                var showAccounts = ManagedInventory.Can("suppliers.View");
                model.Recent.AddRange(orders.OrderByDescending(x => x.Date).ThenByDescending(x => x.POSerial).Take(5)
                    .Select(x => new ActivityRow
                    {
                        Date = x.Date.Value, Kind = x.PurchaseReturn == true ? "Purchase return" : "Purchase",
                        Serial = x.POSerial, Account = showAccounts ? x.Supplier.Name : null,
                        Net = (x.PurchaseOrderAmount ?? 0m) - (x.PurchaseReturnAmount ?? 0m) - (x.Discount ?? 0m)
                    }).ToList());
                if (showAccounts)
                    model.Payables = db.Suppliers.Where(x => x.Balance > 0).Sum(x => x.Balance) ?? 0m;
            }
            model.Recent = model.Recent.OrderByDescending(x => x.Date).ThenByDescending(x => x.Serial).Take(8).ToList();
            if (model.StockAccess)
            {
                var low = db.Products.AsNoTracking().Where(x => x.Saleable && x.Stock.HasValue &&
                    x.Stock.Value <= model.StockThreshold);
                model.LowStockCount = low.Count();
                model.Stock = low.OrderBy(x => x.Stock).ThenBy(x => x.Name).ThenBy(x => x.Id).Take(6)
                    .Select(x => new StockRow { Name = x.Name, Stock = x.Stock.Value }).ToList();
            }
            return View(model);
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing) db.Dispose();
            base.Dispose(disposing);
        }
    }
}