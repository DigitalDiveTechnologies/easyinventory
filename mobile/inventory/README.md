# Digital Dive Inventory Mobile

A **single native Flutter companion** to the original Digital Dive Inventory
ASP.NET MVC / SQL Server application. It borrows the native login/dashboard,
product catalog and POS/stock navigation ideas from the three supplied ZIPs
(POS system, perfume shop and stock manager) but does not introduce their
independent databases, demo users, seeded products or authentication stacks.

## Phase-one scope

- Native sign-in to the existing employee account and licensed server, including
  CSRF, session-cookie handling and sign-out.
- Server-driven home, product search, inventory stock and sales history. Only
  licensed viewing sections are displayed. The server still enforces all routes.
- Light/dark mode; a responsive Material 3 list UI; empty/loading/error states,
  pull to refresh, search and pagination. No fallback to mock/demo information.
- A user-initiated **Open web POS** link under the sales-add permission. The
  browser uses its own authentication; no cookies or token are exported.
- **Read-only** native client. New sales, purchases, refunds, adjustments,
  fragrance-specific management and payment operations remain in the web
  application; their eventual native writes require separately tested APIs.
  No offline stock changes, pretend checkout or mobile payment collection.

## Build and test

Use Flutter 3.47+ (CI pins 3.50.4) with its bundled Dart SDK and a configured Android SDK.
For iOS use a Mac with Xcode. The three supplied archives did not contain
platform project shells. Generate Android/iOS platform files with the SDK
rather than copying outdated Gradle/Xcode scaffolding:

```sh
bash bootstrap_platforms.sh android,ios
flutter pub get
flutter analyze
flutter test
flutter run -d <your_device>
flutter build apk --debug
```

Use `bash bootstrap_platforms.sh android` on a Linux CI runner for Android.
The bootstrap adds the main Android Internet permission and explicitly
disallows cleartext traffic and app-data backup. iOS default App Transport
Security remains enabled; never allow arbitrary network loads. The build is
not signed for distribution. For actual release builds use your own signing
credentials and verified application identifiers; never commit signing keys.

The server shown on login defaults to the existing Inventory HTTPS origin;
build a customer-specific default with `--dart-define=INVENTORY_URL=https://...`
or enter a trusted HTTPS origin in the native form. Existing login credentials
stay with the customer. The server must expose the mobile routes described
below; an unavailable route shows an error instead of demo data.

## Backend contract

All requests are made to one user-selected, validated HTTPS origin.
No automatic redirects or token forwarding. Successful login requires a
server-verified session. The following JSON fields are case sensitive.

| Method | Path | Response / behavior |
|---|---|---|
| GET | /UserManagement/Login | MVC HTML with hidden `__RequestVerificationToken` and origin cookies |
| POST | /UserManagement/Login | Form values `Login`, `Password`, `__RequestVerificationToken`, may redirect |
| GET | /InventoryMobile/Session | `{authenticated:true, features:["products.View",...], antiForgeryToken:"..."}` |
| GET | /InventoryMobile/Products?page=1&q=query | Page below, requires products.View |
| GET | /InventoryMobile/Stock?page=1&q=query | Same row shape, requires stock.View |
| GET | /InventoryMobile/Sales?page=1 | Sale page, requires sales.View |
| POST | /UserManagement/Logout | Form `__RequestVerificationToken` taken from session endpoint, may redirect |

Products/stock use `{items:[{id:1,name:"Test",barcode:null,salePrice:12.25,stock:null,perPack:3,saleable:true}],page:1,hasMore:false}`.
A sale row is `{id:"order-id",date:"2026-12-29T12:00:00",total:12.25}`.
Amounts are displayed without inventing a currency; stock is displayed in
base pieces. The product list never displays stock quantities. Nullable or
omitted optional fields are not interpreted as zero. A 401, 403 or redirect
from a protected endpoint ends the current mobile session; any server/API
malformation, 404, insecure connection or network failure is shown as an error.

The server must gate and re-check permissions, licensing and tenant SQL
routing for every request. The native screens are not a security boundary.
Never expose quantities to an unauthorized product-view-only role;
suppress optional fields as required by policy. Use existing web sales checks
for writes. Session and anti-forgery cookies are held only in memory, scoped
to one origin, never copied to external browsers; they are dropped on logout,
revoked access or process close. Passwords are cleared from the input when
submitted; no credential/token persistence, analytics, cache or third-party API.

## QA

`test/inventory_api_test.dart` exercises HTTPS URL validation, cross-origin
blocking, form CSRF parsing, authenticated-session proof, pagination, nullable
data, local permission blocking, server revocation, malformed data and logout.
`test/widget_test.dart` exercises login, restricted navigation, server-backed
synthetic product fixture, sign-out and revoked access. Fixtures are test-only.

Before release, run these tests on a Flutter-equipped host and a disposable
Inventory deployment with managed licenses. Verify separate Sales-only,
Products-only and stock-enabled users, active and blocked/expired sessions,
cross-tenant isolation, stock/sale totals, invalid password, logout, and real
device browser handoff. Never use real customer data or payment credentials
in QA.
