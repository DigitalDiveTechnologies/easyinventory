# Inventory UI: release evidence

Use only disposable Windows, IIS Express, LocalDB and QA identities. No production writes.

| Area | Required behavior | Evidence |
| --- | --- | --- |
| Identity | Employee login validation and success; logout; licensed customer provisioning and login | Admin and Owner browser suites |
| Public sign-up | Legacy AccountController.Register is ASP.NET Identity, without a checked-in registration view. It is separate from licensed Employee access. Do not enable public admin sign-up as part of a theme release. | Unsupported for self-service; test Owner-issued access |
| Theme | Keyboard-select Light/Dark, persistence, mobile/desktop layout, labels/focus contrast; invoice printing stays light | Admin and Owner browser theme checks |
| Admin views | Summary, Dashboard, Catalog, Customers, Suppliers, Sales, Purchases, both returns, Payments, Stock, Departments, Locations, employee and business settings; detail/edit/create/delete confirmation views where implemented | Route and interaction checks with per-screen captures |
| Trading | Create, edit, separate payment, partial/repeated returns, balances and stock; reject empty orders, invalid discounts/prices, and undocumented returns | Transaction browser suite and database snapshots |
| Reports | Daily date ranges, sales by product/customer, monthly sales/purchases, stock reconciliation and Chromium PDF; invoice previews | Section-specific tests; physical printer is not covered |
| Owner | Sign-in, issue/assign a managed license, customer sign-in, editable package and override, immediate block/unblock, renewals by days/months/years, signed record import, stale changes, tenant isolation and permissions | Owner browser suite after Admin gates |
| Open gaps | Rendering is not equivalent to testing each button. Non-order CRUD mutations, individual report filters/exports, real printers, all roles and browser/device combinations need separate evidence before claiming exhaustive coverage. | Keep open, not counted as passed |

For a full-coverage request, do not merge until required open tests pass or the release
owner explicitly accepts the remaining exceptions. Do not issue production test licenses.
