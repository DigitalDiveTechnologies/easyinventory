-- Rollback shared-database row-level security.
-- Leaves TenantId columns and composite keys in place so a later switch-on
-- does not need a second data migration. Restores the 'default' insert value
-- so the legacy single-organization app can keep writing rows.
-- Set Inventory.LicensingMode back to the previous value and recycle the app pool.

SET NOCOUNT ON;
SET XACT_ABORT ON;

IF EXISTS (SELECT 1 FROM sys.security_policies WHERE name='InventoryTenantPolicy')
    DROP SECURITY POLICY dbo.InventoryTenantPolicy;

IF OBJECT_ID('dbo.fn_inventory_tenant','IF') IS NOT NULL
    DROP FUNCTION dbo.fn_inventory_tenant;

DECLARE @tables TABLE (Name sysname NOT NULL);
INSERT @tables(Name) VALUES
 ('Customer'),('Department'),('Employee'),('Location'),('MyBusinessInfo'),
 ('Payment'),('PO'),('POD'),('Product'),('SO'),('SOD'),('Supplier');

DECLARE @name sysname, @sql nvarchar(max);
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT Name FROM @tables;
OPEN c;
FETCH NEXT FROM c INTO @name;
WHILE @@FETCH_STATUS = 0
BEGIN
    IF COL_LENGTH('dbo.' + @name, 'TenantId') IS NOT NULL
    BEGIN
        SET @sql = N'IF EXISTS (SELECT 1 FROM sys.default_constraints WHERE name=''DF_' + @name + N'_TenantId'')
            ALTER TABLE dbo.[' + @name + N'] DROP CONSTRAINT [DF_' + @name + N'_TenantId];
            ALTER TABLE dbo.[' + @name + N'] ADD CONSTRAINT [DF_' + @name + N'_TenantId] DEFAULT (''default'') FOR TenantId;';
        EXEC(@sql);
    END
    FETCH NEXT FROM c INTO @name;
END
CLOSE c; DEALLOCATE c;

PRINT 'Shared tenancy row-level security is off. TenantId columns remain. Restore the previous LicensingMode and recycle the app pool.';
