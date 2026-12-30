# Shared-database customer onboarding

This mode keeps every customer organization in **one** SQL Server database. Isolation is enforced by SQL Server row-level security. The tenant comes only from the signed-in session.

Merging this code does **not** change the live site. Shared mode stays off until an operator runs the migration, enables row-level security, and sets `Inventory.LicensingMode` to `Shared`.

## What the owner does

1. Sign in at `/SubscriptionAdmin/Login`.
2. Create a customer: organization name, customer ID, admin login, contact, module checkboxes, and license length.
3. Copy the one-time setup link and send it privately to the customer admin.
4. Later, change features, renew, or block from the same page.

No signed license file, no new database, and no per-customer `Web.config` edit.

## What the customer does

1. Open the setup link and choose a password.
2. Sign in at `/UserManagement/Login`.
3. Use only the modules on the license. Other organizations' products, stock, sales, and reports are not visible.

## Switch on

Do this on a copy first. Do not run it against the live database until the copy has been checked.

1. Deploy the new application files as usual. Leave the current `Inventory.LicensingMode` unchanged.
2. Back up the live database.
3. Run `tools/shared-tenancy/Migrate-SharedTenancy.sql` against that one database. Existing rows become organization `default`.
4. Confirm the current site still works.
5. Run `tools/shared-tenancy/Enable-SharedTenancy.sql`.
6. In the protected live `Web.config`, set `Inventory.LicensingMode` to `Shared`. Remove per-customer `Inventory.Users.*` and `Inventory.*` connection strings only after Shared mode is confirmed.
7. Recycle the app pool.
8. Sign in as the existing admin. That account now belongs to organization `default`.
9. Create a test organization and confirm it cannot see `default` data.

To leave Shared mode, run `tools/shared-tenancy/Rollback-SharedTenancy.sql`, restore the previous `LicensingMode`, and recycle the app pool. The rollback drops the security policy and predicate, and restores the `default` insert value on `TenantId`. It leaves the tenant columns and composite keys in place.

Rollback refuses to drop row-level security if any organization other than `default` still exists, or if any business table still has another organization's rows. Dropping the policy in that state would expose those rows to the default admin. The safe path is to restore the pre-switch backup. If the other organizations must be removed first, delete their business rows and `InventoryOrg` records, confirm only `default` remains, then run the rollback. Keep the backup until that rollback is proven.

## SQL permissions

The migration, switch-on, and rollback scripts need a normal database owner on that one database. They create tables, columns, keys, a trigger, a function, and a security policy. They do not need `sysadmin` or server-level rights. On SmarterASP shared SQL Server 2022 the site login is the owner of its own database, which is enough for these statements. Confirm that on a copy before the live switch-on. A login that can only read and write rows cannot run the scripts.

## Isolation

Every business table carries `TenantId`. After switch-on, SQL Server hides rows whose `TenantId` does not match `SESSION_CONTEXT('InventoryTenant')`. The application sets that value from the authenticated session on each database connection and clears it when the connection opens and closes, so a pooled connection cannot keep the previous organization. Stored procedures, views, and the mobile API use the same connections, so they inherit the same filter. Numeric record IDs are unique inside one organization, so two customers can both have product `1`, department `1`, or store `1`. Entity Framework still looks up rows by `Id` alone; with row-level security on, those edits and deletes touch only the signed-in organization's row. Employee logins stay unique across the whole database.

The migration and switch-on scripts refuse to continue if the database has a table outside the known business and tenancy tables, or if a procedure, function, view, or trigger uses `EXECUTE AS`. That fail-safe stops a live copy from going shared while an extra object would stay unfiltered.

## Legacy signed licenses

Customers who host Inventory on their own server keep `Inventory.LicensingMode=Required` and the signed license file. Shared mode stays off unless an operator sets `Shared`. Merging this change does not alter that self-hosted path.
