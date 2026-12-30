-- Repeatable shared-database tenancy migration.
-- Safe to run while Inventory.LicensingMode is not Shared.
-- Existing rows are assigned to organization 'default'.
-- Does NOT enable row-level security. Run Enable-SharedTenancy.sql only when switching on.

SET NOCOUNT ON;
SET XACT_ABORT ON;

IF OBJECT_ID('dbo.InventoryOrg','U') IS NULL
BEGIN
    CREATE TABLE dbo.InventoryOrg (
        TenantId varchar(40) NOT NULL PRIMARY KEY,
        Name nvarchar(120) NOT NULL,
        AdminLogin varchar(50) NOT NULL UNIQUE,
        Contact varchar(254) NOT NULL,
        Salt binary(32) NULL,
        Verifier binary(32) NULL,
        SetupDigest binary(32) NULL,
        SetupDeadline datetime2 NULL,
        Created datetime2 NOT NULL DEFAULT SYSUTCDATETIME()
    );
END

IF OBJECT_ID('dbo.InventoryPolicy','U') IS NULL
BEGIN
    CREATE TABLE dbo.InventoryPolicy (
        TenantId varchar(40) NOT NULL,
        Revision int NOT NULL,
        Grants varchar(2048) NOT NULL,
        Package varchar(40) NULL,
        Blocked bit NOT NULL,
        Expiry bigint NOT NULL,
        GraceDays int NULL,
        Business nvarchar(120) NULL,
        Contact varchar(254) NULL,
        Actor nvarchar(128) NOT NULL,
        Event nvarchar(80) NOT NULL,
        Changed bigint NOT NULL,
        PRIMARY KEY (TenantId, Revision)
    );
END

IF OBJECT_ID('dbo.InventoryDirectory','U') IS NULL
BEGIN
    CREATE TABLE dbo.InventoryDirectory (
        Login varchar(50) NOT NULL PRIMARY KEY,
        TenantId varchar(40) NOT NULL
    );
END

DECLARE @tables TABLE (Name sysname NOT NULL);
INSERT @tables(Name) VALUES
 ('Customer'),('Department'),('Employee'),('Location'),('MyBusinessInfo'),
 ('Payment'),('PO'),('POD'),('Product'),('SO'),('SOD'),('Supplier');

DECLARE @unknown nvarchar(max) = N'';
SELECT @unknown = @unknown + t.name + N', '
FROM sys.tables t
WHERE t.is_ms_shipped = 0
  AND t.name NOT IN ('Customer','Department','Employee','Location','MyBusinessInfo','Payment','PO','POD','Product','SO','SOD','Supplier','InventoryOrg','InventoryPolicy','InventoryDirectory');
IF @unknown <> N''
    THROW 51010, 'Migration refused: unhandled tables would stay unfiltered. Add TenantId isolation or remove them first.', 1;

IF EXISTS (
    SELECT 1
    FROM sys.sql_modules m
    JOIN sys.objects o ON o.object_id = m.object_id
    WHERE o.is_ms_shipped = 0
      AND o.type IN ('P','FN','IF','TF','TR','V')
      AND m.execute_as_principal_id IS NOT NULL
)
    THROW 51011, 'Migration refused: a procedure, function, view, or trigger uses EXECUTE AS and could bypass caller isolation.', 1;

DECLARE @name sysname, @sql nvarchar(max);
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT Name FROM @tables;
OPEN c;
FETCH NEXT FROM c INTO @name;
WHILE @@FETCH_STATUS = 0
BEGIN
    IF COL_LENGTH('dbo.' + @name, 'TenantId') IS NULL
    BEGIN
        SET @sql = N'ALTER TABLE dbo.[' + @name + N'] ADD TenantId varchar(40) NOT NULL CONSTRAINT [DF_' + @name + N'_TenantId] DEFAULT (''default'');';
        EXEC(@sql);
    END
    SET @sql = N'UPDATE dbo.[' + @name + N'] SET TenantId=''default'' WHERE TenantId IS NULL OR TenantId='''';';
    EXEC(@sql);
    FETCH NEXT FROM c INTO @name;
END
CLOSE c; DEALLOCATE c;

IF NOT EXISTS (SELECT 1 FROM dbo.InventoryOrg WHERE TenantId='default')
    INSERT dbo.InventoryOrg(TenantId,Name,AdminLogin,Contact)
    VALUES('default', N'Default organization', 'default-admin', 'owner@localhost');

DECLARE @admin varchar(50);
SELECT TOP 1 @admin = Login FROM dbo.Employee WHERE Login IS NOT NULL AND IsActive=1
ORDER BY CASE WHEN Id=1 THEN 0 ELSE 1 END, Id;
IF @admin IS NOT NULL
    UPDATE dbo.InventoryOrg SET AdminLogin=@admin WHERE TenantId='default' AND Verifier IS NULL;

IF NOT EXISTS (SELECT 1 FROM dbo.InventoryPolicy WHERE TenantId='default')
    INSERT dbo.InventoryPolicy(TenantId,Revision,Grants,Blocked,Expiry,GraceDays,Business,Contact,Actor,Event,Changed)
    VALUES('default',1,
      'sales.View,sales.Add,sales.Edit,sales.Print,sales.Export,purchases.View,purchases.Add,purchases.Edit,purchases.Print,purchases.Export,products.View,products.Add,products.Edit,stock.View,stock.Print,customers.View,customers.Add,customers.Edit,suppliers.View,suppliers.Add,suppliers.Edit,payments.View,payments.Add,payments.Edit,payments.Delete,summary.View,summary.Print,dashboard.View,business.Edit,departments.View,departments.Add,departments.Edit,departments.Delete,stores.View,stores.Add,stores.Edit,stores.Delete',
      0, DATEDIFF(second,'19700101',DATEADD(year,10,SYSUTCDATETIME())), 7,
      N'Default organization','owner@localhost',N'migration','Issue',
      DATEDIFF(second,'19700101',SYSUTCDATETIME()));

-- Composite keys so two organizations can both use Id=1.
DECLARE @pk sysname, @tbl sysname;
DECLARE k CURSOR LOCAL FAST_FORWARD FOR
SELECT t.name, kc.name
FROM sys.tables t
JOIN sys.key_constraints kc ON kc.parent_object_id=t.object_id AND kc.type='PK'
WHERE t.name IN ('Customer','Department','Employee','Location','MyBusinessInfo','Payment','Product','Supplier');
OPEN k;
FETCH NEXT FROM k INTO @tbl, @pk;
WHILE @@FETCH_STATUS = 0
BEGIN
    IF (SELECT COUNT(*) FROM sys.index_columns ic
        JOIN sys.indexes i ON i.object_id=ic.object_id AND i.index_id=ic.index_id
        WHERE i.object_id=OBJECT_ID('dbo.'+@tbl) AND i.is_primary_key=1) = 1
    BEGIN
        -- Drop FKs that reference this table before changing the key.
        DECLARE @fk nvarchar(max) = N'';
        SELECT @fk = @fk + N'ALTER TABLE dbo.[' + OBJECT_NAME(parent_object_id) + N'] DROP CONSTRAINT [' + name + N'];'
        FROM sys.foreign_keys WHERE referenced_object_id=OBJECT_ID('dbo.'+@tbl);
        IF @fk <> N'' EXEC(@fk);
        SET @sql = N'ALTER TABLE dbo.[' + @tbl + N'] DROP CONSTRAINT [' + @pk + N'];';
        EXEC(@sql);
        SET @sql = N'ALTER TABLE dbo.[' + @tbl + N'] ADD CONSTRAINT [PK_' + @tbl + N'] PRIMARY KEY (TenantId, Id);';
        EXEC(@sql);
    END
    FETCH NEXT FROM k INTO @tbl, @pk;
END
CLOSE k; DEALLOCATE k;

-- Recreate composite foreign keys when missing. Dynamic SQL so TenantId exists.
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name='FK_Employee_Department')
    EXEC(N'ALTER TABLE dbo.Employee ADD CONSTRAINT FK_Employee_Department FOREIGN KEY (TenantId, DepartmentId) REFERENCES dbo.Department(TenantId, Id)');
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name='FK_Product_Supplier')
    EXEC(N'ALTER TABLE dbo.Product ADD CONSTRAINT FK_Product_Supplier FOREIGN KEY (TenantId, SupplierId) REFERENCES dbo.Supplier(TenantId, Id)');
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name='FK_Product_Location')
    EXEC(N'ALTER TABLE dbo.Product ADD CONSTRAINT FK_Product_Location FOREIGN KEY (TenantId, LocationId) REFERENCES dbo.Location(TenantId, Id)');
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name='FK_SO_Customer')
    EXEC(N'ALTER TABLE dbo.SO ADD CONSTRAINT FK_SO_Customer FOREIGN KEY (TenantId, CustomerId) REFERENCES dbo.Customer(TenantId, Id)');
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name='FK_SO_Employee')
    EXEC(N'ALTER TABLE dbo.SO ADD CONSTRAINT FK_SO_Employee FOREIGN KEY (TenantId, EmployeeId) REFERENCES dbo.Employee(TenantId, Id)');
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name='FK_PO_Supplier')
    EXEC(N'ALTER TABLE dbo.PO ADD CONSTRAINT FK_PO_Supplier FOREIGN KEY (TenantId, SupplierId) REFERENCES dbo.Supplier(TenantId, Id)');
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name='FK_PO_Employee')
    EXEC(N'ALTER TABLE dbo.PO ADD CONSTRAINT FK_PO_Employee FOREIGN KEY (TenantId, EmployeeId) REFERENCES dbo.Employee(TenantId, Id)');
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name='FK_Payment_SO')
    ALTER TABLE dbo.Payment ADD CONSTRAINT FK_Payment_SO FOREIGN KEY (SOId) REFERENCES dbo.SO(Id);
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name='FK_POD_PO')
    ALTER TABLE dbo.POD ADD CONSTRAINT FK_POD_PO FOREIGN KEY (POId) REFERENCES dbo.PO(Id);
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name='FK_POD_Product')
    EXEC(N'ALTER TABLE dbo.POD ADD CONSTRAINT FK_POD_Product FOREIGN KEY (TenantId, ProductId) REFERENCES dbo.Product(TenantId, Id)');
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name='FK_SOD_SO')
    ALTER TABLE dbo.SOD ADD CONSTRAINT FK_SOD_SO FOREIGN KEY (SOId) REFERENCES dbo.SO(Id);
IF NOT EXISTS (SELECT 1 FROM sys.foreign_keys WHERE name='FK_SOD_Product')
    EXEC(N'ALTER TABLE dbo.SOD ADD CONSTRAINT FK_SOD_Product FOREIGN KEY (TenantId, ProductId) REFERENCES dbo.Product(TenantId, Id)');

IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name='UX_Employee_Login' AND object_id=OBJECT_ID('dbo.Employee'))
    CREATE UNIQUE INDEX UX_Employee_Login ON dbo.Employee(Login);

DELETE FROM dbo.InventoryDirectory;
EXEC(N'INSERT dbo.InventoryDirectory(Login, TenantId)
SELECT Login, TenantId FROM dbo.Employee WHERE Login IS NOT NULL');

IF OBJECT_ID('dbo.tr_Employee_Directory','TR') IS NULL
EXEC(N'CREATE TRIGGER dbo.tr_Employee_Directory ON dbo.Employee AFTER INSERT, UPDATE, DELETE AS
BEGIN
    SET NOCOUNT ON;
    DELETE d FROM dbo.InventoryDirectory d
    WHERE EXISTS (SELECT 1 FROM deleted x WHERE x.Login=d.Login)
      AND NOT EXISTS (SELECT 1 FROM dbo.Employee e WHERE e.Login=d.Login);
    MERGE dbo.InventoryDirectory AS t
    USING (SELECT Login, TenantId FROM inserted WHERE Login IS NOT NULL) AS s
    ON t.Login=s.Login
    WHEN MATCHED THEN UPDATE SET TenantId=s.TenantId
    WHEN NOT MATCHED THEN INSERT (Login, TenantId) VALUES (s.Login, s.TenantId);
END');

PRINT 'Shared tenancy schema is ready. RLS is still off. Existing app behavior is unchanged until Enable-SharedTenancy.sql and LicensingMode=Shared.';
