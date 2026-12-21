using System;
using System.Collections.Generic;
using System.Linq;
using MYBUSINESS.Models;

namespace MYBUSINESS.CustomClasses
{
    // Run inside the same serializable transaction as the stock and ledger updates.
    internal static class OrderRules
    {
        private sealed class Line
        {
            public int? Product, Quantity;
            public decimal? Price, Pack;
            public bool? Packed, Returned;

            public decimal Units
            {
                get { return (Quantity ?? 0) * (Packed == true ? Pack ?? 0 : 1m); }
            }
        }

        private static Line FromSale(SOD x)
        {
            return x == null ? null : new Line { Product=x.ProductId, Quantity=x.Quantity,
                Price=x.SalePrice, Pack=x.PerPack, Packed=x.IsPack, Returned=x.SaleType };
        }

        private static Line FromPurchase(POD x)
        {
            return x == null ? null : new Line { Product=x.ProductId, Quantity=x.Quantity,
                Price=x.PurchasePrice, Pack=x.PerPack, Packed=x.IsPack, Returned=x.SaleType };
        }

        // A later receipt stores the balance immediately before that receipt
        // in PrevBalance. Editing the invoice uses cumulative BillPaid, so
        // reconstruct its opening balance rather than counting the sale twice.
        internal static decimal OpeningForEdit(SO order)
        {
            var net = order.SaleOrderAmount - order.SaleReturnAmount - order.Discount;
            return (order.Balance + order.BillPaid - net) ?? order.PrevBalance ?? 0m;
        }

        internal static string Sale(BusinessContext db, SO bill, List<SOD> rows, SO original = null)
        {
            if (bill == null || bill.CustomerId == null || bill.SaleReturn == null ||
                (original != null && original.SaleReturn != bill.SaleReturn))
                return "Check the customer and order type.";
            var customer = db.Customers.Find(bill.CustomerId.Value);
            var previous = original != null && original.CustomerId == bill.CustomerId
                ? OpeningForEdit(original) : customer == null ? 0m : customer.Balance;
            var old = original == null ? new List<SOD>() : db.SODs.Where(x => x.SOId == original.Id).ToList();
            return Check(db, true, bill.SaleReturn.Value, bill.CustomerId.Value,
                (rows ?? new List<SOD>()).Select(FromSale).ToList(), old.Select(FromSale),
                original == null ? null : original.Id, bill.Discount, bill.BillPaid, bill.BillAmount,
                previous ?? 0, bill.PrevBalance, bill.Balance);
        }

        internal static string Purchase(BusinessContext db, PO bill, List<POD> rows, PO original = null)
        {
            if (bill == null || bill.SupplierId == null || bill.PurchaseReturn == null ||
                (original != null && original.PurchaseReturn != bill.PurchaseReturn))
                return "Check the supplier and order type.";
            var supplier = db.Suppliers.Find(bill.SupplierId.Value);
            if (bill.PurchaseReturn.Value && supplier == null) return "Choose the original supplier.";
            var previous = original != null && original.SupplierId == bill.SupplierId
                ? original.PrevBalance : supplier == null ? 0m : supplier.Balance;
            var old = original == null ? new List<POD>() : db.PODs.Where(x => x.POId == original.Id).ToList();
            return Check(db, false, bill.PurchaseReturn.Value, bill.SupplierId.Value,
                (rows ?? new List<POD>()).Select(FromPurchase).ToList(), old.Select(FromPurchase),
                original == null ? null : original.Id, bill.Discount, bill.BillPaid, bill.BillAmount,
                previous ?? 0, bill.PrevBalance, bill.Balance);
        }

        // Only aggregate remaining piece counts are needed by the return form.
        internal static Dictionary<string, decimal> ReturnLimits(BusinessContext db, string original,
            int? productId = null, int? supplierId = null)
        {
            var history = db.PODs.Where(x => x.ProductId.HasValue && x.PO.SupplierId.HasValue);
            if (original != null) history = history.Where(x => x.POId != original);
            if (productId.HasValue) history = history.Where(x => x.ProductId == productId);
            if (supplierId.HasValue) history = history.Where(x => x.PO.SupplierId == supplierId);
            return history.GroupBy(x => new { x.ProductId, x.PO.SupplierId })
                .Select(g => new {
                    g.Key.ProductId, g.Key.SupplierId,
                    Bought = g.Sum(x => x.SaleType == false ? x.Quantity * (x.IsPack == true ? x.PerPack : 1m) : 0m),
                    Returned = g.Sum(x => x.SaleType == true ? x.Quantity * (x.IsPack == true ? x.PerPack : 1m) : 0m)
                }).Where(x => x.Bought > 0).ToList()
                .ToDictionary(x => x.ProductId + ":" + x.SupplierId, x => (x.Bought ?? 0) - (x.Returned ?? 0));
        }

        private static bool Money(decimal value)
        {
            return Math.Abs(value) < 10000000000000000m && decimal.Round(value, 2) == value;
        }

        private static string Check(BusinessContext db, bool sale, bool returned, int party,
            List<Line> lines, IEnumerable<Line> old, string original, decimal? discount,
            decimal paid, decimal amount, decimal previous, decimal? postedPrevious, decimal? balance)
        {
            if (lines.Count == 0) return "Add an item before saving.";
            if (lines.Any(x => x == null || !x.Product.HasValue || !(x.Quantity > 0) ||
                !x.Packed.HasValue || x.Returned != returned || !(x.Price >= 0) || !Money(x.Price.Value)))
                return "Check each product, quantity, price and order type.";

            decimal gross = 0;
            var direction = sale != returned ? -1 : 1;
            var ids = lines.Select(x => x.Product).Union(old.Select(x => x.Product)).ToList();
            foreach (var id in ids.OrderBy(i => i))
            {
                if (!id.HasValue) return "Missing product.";
                var product = db.Products.Find(id.Value);
                if (product == null || !(product.PerPack >= 1) || !product.Stock.HasValue)
                    return "Check the product and pack size.";
                var group = lines.Where(x => x.Product == id).ToList();
                if (group.Any(x => x.Pack != product.PerPack)) return "Pack size changed. Reload the order.";
                var units = group.Sum(x => x.Units);
                var replaced = old.Where(x => x.Product == id).Sum(x => x.Units);
                if (product.Stock.Value + direction * (units - replaced) < 0)
                    return "Insufficient stock for the combined quantity.";
                if (!sale && returned && units > 0)
                {
                    // A POD has no originating invoice link. Match the supplier and
                    // product across purchases, deducting previous returns in pieces.
                    decimal available;
                    var limits = ReturnLimits(db, original, id, party);
                    if (!limits.TryGetValue(id + ":" + party, out available))
                        return "No documented purchase for this product from the selected supplier.";
                    if (units > available)
                        return "Return quantity exceeds the remaining documented purchases from this supplier.";
                }
                gross += group.Sum(x => x.Price.Value * x.Units);
                if (!Money(gross)) return "Order value exceeds the supported range.";
            }
            if (!discount.HasValue || !Money(discount.Value) || discount < 0 || discount > (returned ? 0 : gross))
                return "Discount must be between zero and the order amount.";
            var due = previous + (returned ? -gross : gross) - discount.Value;
            if (!Money(paid) || paid < Math.Min(0m, due) || paid > Math.Max(0m, due))
                return "Payment or refund exceeds the outstanding amount.";
            if (amount != (returned ? 0m : gross) || previous != postedPrevious || balance != due - paid)
                return "Totals or account balance changed. Reload the order.";
            return null;
        }
    }
}
