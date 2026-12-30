-- Switch-on script. Run only after Migrate-SharedTenancy.sql and after setting
-- Inventory.LicensingMode=Shared in the live Web.config. Enables row-level security.
SET NOCOUNT ON;
SET XACT_ABORT ON;

IF OBJECT_ID('dbo.fn_inventory_tenant','IF') IS NULL
EXEC(N'CREATE FUNCTION dbo.fn_inventory_tenant(@TenantId varchar(40))
RETURNS TABLE WITH SCHEMABINDING
AS RETURN
SELECT 1 AS allowed
WHERE @TenantId = CONVERT(varchar(40), SESSION_CONTEXT(N''InventoryTenant''));');
GO

DECLARE @tables TABLE (Name sysname NOT NULL);
INSERT @tables(Name) VALUES
 ('Customer'),('Department'),('Employee'),('Location'),('MyBusinessInfo'),
 ('Payment'),('PO'),('POD'),('Product'),('SO'),('SOD'),('Supplier');

IF EXISTS (
    SELECT 1 FROM sys.tables t
    WHERE t.is_ms_shipped = 0
      AND t.name NOT IN ('Customer','Department','Employee','Location','MyBusinessInfo','Payment','PO','POD','Product','SO','SOD','Supplier','InventoryOrg','InventoryPolicy','InventoryDirectory')
)
    THROW 51012, 'Switch-on refused: an unhandled table is not covered by row-level security.', 1;

IF EXISTS (
    SELECT 1 FROM @tables x
    WHERE COL_LENGTH('dbo.' + x.Name, 'TenantId') IS NULL
)
    THROW 51013, 'Switch-on refused: a business table is missing TenantId. Run Migrate-SharedTenancy.sql first.', 1;

DECLARE @name sysname, @sql nvarchar(max);
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT Name FROM @tables;
OPEN c;
FETCH NEXT FROM c INTO @name;
WHILE @@FETCH_STATUS = 0
BEGIN
    SET @sql = N'IF EXISTS (SELECT 1 FROM sys.default_constraints WHERE name=''DF_' + @name + N'_TenantId'')
        ALTER TABLE dbo.[' + @name + N'] DROP CONSTRAINT [DF_' + @name + N'_TenantId];
        ALTER TABLE dbo.[' + @name + N'] ADD CONSTRAINT [DF_' + @name + N'_TenantId]
        DEFAULT (CONVERT(varchar(40), SESSION_CONTEXT(N''InventoryTenant''))) FOR TenantId;';
    EXEC(@sql);
    FETCH NEXT FROM c INTO @name;
END
CLOSE c; DEALLOCATE c;

IF EXISTS (SELECT 1 FROM sys.security_policies WHERE name='InventoryTenantPolicy')
    DROP SECURITY POLICY dbo.InventoryTenantPolicy;

CREATE SECURITY POLICY dbo.InventoryTenantPolicy
ADD FILTER PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.Customer,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.Customer AFTER INSERT,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.Customer AFTER UPDATE,
ADD FILTER PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.Department,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.Department AFTER INSERT,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.Department AFTER UPDATE,
ADD FILTER PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.Employee,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.Employee AFTER INSERT,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.Employee AFTER UPDATE,
ADD FILTER PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.Location,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.Location AFTER INSERT,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.Location AFTER UPDATE,
ADD FILTER PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.MyBusinessInfo,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.MyBusinessInfo AFTER INSERT,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.MyBusinessInfo AFTER UPDATE,
ADD FILTER PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.Payment,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.Payment AFTER INSERT,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.Payment AFTER UPDATE,
ADD FILTER PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.PO,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.PO AFTER INSERT,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.PO AFTER UPDATE,
ADD FILTER PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.POD,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.POD AFTER INSERT,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.POD AFTER UPDATE,
ADD FILTER PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.Product,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.Product AFTER INSERT,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.Product AFTER UPDATE,
ADD FILTER PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.SO,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.SO AFTER INSERT,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.SO AFTER UPDATE,
ADD FILTER PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.SOD,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.SOD AFTER INSERT,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.SOD AFTER UPDATE,
ADD FILTER PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.Supplier,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.Supplier AFTER INSERT,
ADD BLOCK PREDICATE dbo.fn_inventory_tenant(TenantId) ON dbo.Supplier AFTER UPDATE
WITH (STATE = ON);

PRINT 'Shared tenancy row-level security is on. Set Inventory.LicensingMode=Shared and recycle the app pool.';
