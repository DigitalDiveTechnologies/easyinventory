-- Rollback shared-database row-level security.
-- Safe only while every business row still belongs to organization 'default'.
-- If any other organization exists, this script refuses to drop the policy.
-- Dropping row-level security while those rows remain would expose them to
-- the default admin and to the legacy single-organization app.
--
-- Safe path:
-- 1. Keep the pre-switch backup.
-- 2. If other organizations were created, restore that backup, or remove those
--    organizations and their rows first.
-- 3. Run this script only after the checks below pass.
-- 4. Set Inventory.LicensingMode back to the previous value and recycle the app pool.
-- TenantId columns and composite keys stay in place so a later switch-on does
-- not need a second data migration.

SET NOCOUNT ON;
SET XACT_ABORT ON;

IF EXISTS (SELECT 1 FROM dbo.InventoryOrg WHERE TenantId <> 'default')
    THROW 51020, 'Rollback refused: other organizations still exist. Restore the backup or remove those organizations before dropping row-level security.', 1;

DECLARE @tables TABLE (Name sysname NOT NULL);
INSERT @tables(Name) VALUES
 ('Customer'),('Department'),('Employee'),('Location'),('MyBusinessInfo'),
 ('Payment'),('PO'),('POD'),('Product'),('SO'),('SOD'),('Supplier');

DECLARE @name sysname, @sql nvarchar(max), @foreign int;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT Name FROM @tables;
OPEN c;
FETCH NEXT FROM c INTO @name;
WHILE @@FETCH_STATUS = 0
BEGIN
    IF COL_LENGTH('dbo.' + @name, 'TenantId') IS NOT NULL
    BEGIN
        SET @sql = N'SELECT @n = COUNT(*) FROM dbo.[' + @name + N'] WHERE TenantId <> ''default'';';
        EXEC sp_executesql @sql, N'@n int OUTPUT', @n = @foreign OUTPUT;
        IF @foreign > 0
            THROW 51021, 'Rollback refused: another organization still has business rows. Restore the backup or remove those rows before dropping row-level security.', 1;
    END
    FETCH NEXT FROM c INTO @name;
END
CLOSE c; DEALLOCATE c;

IF EXISTS (SELECT 1 FROM sys.security_policies WHERE name='InventoryTenantPolicy')
    DROP SECURITY POLICY dbo.InventoryTenantPolicy;

IF OBJECT_ID('dbo.fn_inventory_tenant','IF') IS NOT NULL
    DROP FUNCTION dbo.fn_inventory_tenant;

DECLARE d CURSOR LOCAL FAST_FORWARD FOR SELECT Name FROM @tables;
OPEN d;
FETCH NEXT FROM d INTO @name;
WHILE @@FETCH_STATUS = 0
BEGIN
    IF COL_LENGTH('dbo.' + @name, 'TenantId') IS NOT NULL
    BEGIN
        SET @sql = N'IF EXISTS (SELECT 1 FROM sys.default_constraints WHERE name=''DF_' + @name + N'_TenantId'')
            ALTER TABLE dbo.[' + @name + N'] DROP CONSTRAINT [DF_' + @name + N'_TenantId];
            ALTER TABLE dbo.[' + @name + N'] ADD CONSTRAINT [DF_' + @name + N'_TenantId] DEFAULT (''default'') FOR TenantId;';
        EXEC(@sql);
    END
    FETCH NEXT FROM d INTO @name;
END
CLOSE d; DEALLOCATE d;

PRINT 'Shared tenancy row-level security is off. TenantId columns remain. Restore the previous LicensingMode and recycle the app pool.';
