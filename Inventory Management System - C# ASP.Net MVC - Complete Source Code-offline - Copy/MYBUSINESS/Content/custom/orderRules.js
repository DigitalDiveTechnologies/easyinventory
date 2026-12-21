// Order totals and validation for both create and edit. Use cents for money and
// pieces for stock. The server independently rechecks the current database.
(function ($) {
    var manual = false, original = {}, catalog = {}, ready = false;
    function money(value) {
        value = String(value).trim();
        if (!/^-?(?:\d+(?:\.\d{0,2})?|\.\d{1,2})$/.test(value)) return NaN;
        var cents = Math.round(Number(value) * 100);
        return Number.isSafeInteger(cents) ? cents : NaN;
    }
    function display(cents) { return (cents / 100).toFixed(2); }
    function read(row, prefix) { return $(row).find('[id^="' + prefix + '"]').val(); }
    function units(row) {
        return Number(read(row, 'quantity')) * (read(row, 'isPack') === 'true' ? Number(read(row, 'perPack')) : 1);
    }
    function rows() { return $('#selectedProducts tbody tr'); }

    function refresh() {
        if (!ready) return;
        var sale = $('#saleReturn').length > 0;
        var returned = IsReturn === 'true';
        var party = $(sale ? '#idnCustomer' : '#idnSupplier').val();
        var outgoing = sale !== returned;
        var gross = 0, packs = 0, pieces = 0, requested = {}, error = '';
        function reject(message) { if (!error) error = message; }
        if (!rows().length) {
            reject('Add at least one item before saving.');
            $('#discount').val('0');
            manual = false;
        }
        rows().each(function (index) {
            var id = read(this,'idn'), product = catalog[id];
            var count = Number(read(this,'quantity')), size = Number(read(this,'perPack'));
            var price = money(read(this, sale ? 'salePrice' : 'purchasePrice'));
            var qty = units(this), amount = qty * price;
            $(this).find('[id^=SNo]').text(index + 1);
            $(this).find('[id^=saleType]').val(String(returned));
            if (!product || !read(this,'name')) reject('Select a product for each line.');
            else if (!Number.isSafeInteger(count) || count < 1 || count > 2147483647 ||
                     size !== Number(product[4]) || size < 1) reject('Use a positive whole quantity and a valid pack size.');
            else if (!(price >= 0) || !Number.isSafeInteger(amount)) reject('Use a nonnegative unit price with up to two decimals.');
            else {
                requested[id] = (requested[id] || 0) + qty;
                if (read(this,'isPack') === 'true') packs += count;
                else pieces += count;
                gross += amount;
                $(this).find('[id^=itemTotal]').val(display(amount));
                return;
            }
            $(this).find('[id^=itemTotal]').val('0.00');
        });
        Object.keys(catalog).forEach(function (id) {
            if (!requested[id] && !original[id]) return;
            var product = catalog[id], stock = Number(product[5]);
            var delta = (requested[id] || 0) - (original[id] || 0);
            if (stock + (outgoing ? -delta : delta) < 0) {
                reject(product[1] + ': insufficient stock. Available now: ' + stock + ' pieces.');
            }
            if (!sale && returned && requested[id] && party) {
                var available = window.returnLimits[id + ':' + party];
                if (available === undefined)
                    reject(product[1] + ': no documented purchase from this supplier.');
                else if (requested[id] > available)
                    reject(product[1] + ': only ' + Math.max(0, available) + ' documented pieces remain returnable to this supplier.');
            }
        });

        var label = ' (' + packs + ' pack, ' + pieces + ' piece)';
        $('#OrderTotal').val('Order Total' + (returned ? '' : label));
        $('#ReturnTotal').val('Return Total' + (returned ? label : ''));
        $('#ItemsTotal').val(display(returned ? 0 : gross));
        $('#ReturnItemsTotal').val(display(returned ? gross : 0));
        var discount = money($('#discount').val() || '0');
        if (!(discount >= 0 && discount <= (returned ? 0 : gross))) {
            reject('Discount must be between zero and the order amount.');
            discount = 0;
        }
        var subtotal = returned ? -gross : gross - discount;
        var previous = money($('#PreviousBalance').val() || '0');
        if (!isFinite(previous)) reject('Select the account again to refresh its balance.');
        var due = rows().length ? previous + subtotal : 0;
        $('#subtotal').val(display(subtotal));
        $('#total').val(display(due));
        if (!manual) $('#paid').val(display(due));
        var paid = money($('#paid').val());
        if (!(paid >= Math.min(0,due) && paid <= Math.max(0,due)))
            reject('Paid must be between ' + display(Math.min(0,due)) + ' and ' + display(Math.max(0,due)) + '.');
        $('#balance').val(isFinite(paid) ? display(due - paid) : '');
        if (!party) reject(sale ? 'Choose a customer.' : 'Choose a supplier.');
        $('#order-message').text(error).toggle(!!error);
        $('#CreateSO,#CreatePO').prop('disabled', !!error);
        $('#SOCreate #CreateSO').text(error ? 'Pay' : 'Pay ' + display(paid));
        return !error;
    }

    window.update_itemTotal = refresh;
    $(function () {
        var form = $('#selectedProducts').closest('form');
        if (!form.length || form.find('#CreateSO,#CreatePO').is(':disabled')) return;
        products.forEach(function (p) { catalog[p[0]] = p; });
        if (form.is('#SOEdit,#POEdit')) {
            manual = true;
            rows().each(function () {
                var id = read(this,'idn');
                original[id] = (original[id] || 0) + units(this);
            });
        }
        $('<p id="order-message" class="text-danger" role="status" aria-live="polite"></p>').css({padding:'10px',fontWeight:600}).insertBefore('#grandTotal');
        ready = true;
        form.on('input change', 'input,select', function (event) {
            if (this.id === 'paid') manual = true;
            if (event.type === 'input') {
                if (/^name\d+$/.test(this.id)) $('#idn' + this.id.slice(4)).val('');
                if (this.id === 'customer' || this.id === 'supplier') $('#idnCustomer,#idnSupplier').val('');
            }
            refresh();
        });
        form[0].addEventListener('submit', function (event) {
            if (!refresh()) {
                event.preventDefault();
                event.stopImmediatePropagation();
            } else if (!$('#discount').val()) $('#discount').val('0');
        }, true);
        $('#addNewRow').on('click', refresh);
        refresh();
    });
}(jQuery));
