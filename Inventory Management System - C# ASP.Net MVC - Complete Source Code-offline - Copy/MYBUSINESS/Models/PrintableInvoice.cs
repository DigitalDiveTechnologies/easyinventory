using System;
using System.Collections.Generic;

namespace MYBUSINESS.Models
{
    public sealed class PrintableInvoice
    {
        public MyBusinessInfo Business { get; set; }
        public string Title { get; set; }
        public string Number { get; set; }
        public DateTime? Date { get; set; }
        public string PartyLabel { get; set; }
        public string PartyName { get; set; }
        public string PartyAddress { get; set; }
        public decimal? OrderAmount { get; set; }
        public decimal? ReturnAmount { get; set; }
        public decimal? Discount { get; set; }
        public decimal? PreviousBalance { get; set; }
        public decimal Paid { get; set; }
        public decimal? Balance { get; set; }
        public string PaymentMethod { get; set; }
        public string Remarks { get; set; }
        public IList<PrintableInvoiceLine> Lines { get; set; }
    }

    public sealed class PrintableInvoiceLine
    {
        public string Product { get; set; }
        public bool IsReturn { get; set; }
        public int? Quantity { get; set; }
        public bool IsPack { get; set; }
        public decimal? PerPack { get; set; }
        public decimal? UnitPrice { get; set; }

        public decimal? Amount
        {
            get { return Quantity * UnitPrice * (IsPack ? PerPack : 1m); }
        }
    }
}
