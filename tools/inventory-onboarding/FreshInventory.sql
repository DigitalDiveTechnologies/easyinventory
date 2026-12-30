-- Data-free storage model from Models/BusinessDataModel.edmx (main 8160881).
-- Execute inside the worker transaction on a verified NEW empty database only.
CREATE TABLE dbo.[Customer] (
    [Id] int NOT NULL,
    [Name] varchar(50) NULL,
    [Address] varchar(100) NULL,
    [Balance] decimal(18,2) NULL,
    [Remarks] nchar(500) NULL,
    [CreateDate] datetime NULL,
    [UpdateDate] datetime NULL,
    [bizId] varchar(50) NULL,
    PRIMARY KEY ([Id])
);
CREATE TABLE dbo.[Department] (
    [Id] int NOT NULL,
    [Name] varchar(50) NULL,
    [Remarks] nchar(500) NULL,
    [CreateDate] date NULL,
    [UpdateDate] date NULL,
    [bizId] varchar(50) NULL,
    PRIMARY KEY ([Id])
);
CREATE TABLE dbo.[Employee] (
    [Id] int NOT NULL,
    [FirstName] varchar(50) NULL,
    [LastName] varchar(50) NULL,
    [Gender] varchar(50) NULL,
    [Login] varchar(50) NOT NULL,
    [Password] varchar(50) NOT NULL,
    [Email] varchar(50) NULL,
    [EmployeeTypeId] numeric(3,0) NOT NULL,
    [RightId] numeric(4,0) NULL,
    [RankId] tinyint NULL,
    [DepartmentId] int NOT NULL,
    [Designation] varchar(50) NULL,
    [Probation] tinyint NULL,
    [RegistrationDate] datetime NULL,
    [Casual] numeric(3,0) NULL,
    [Earned] numeric(3,0) NULL,
    [IsActive] numeric(2,0) NULL,
    [CreateDate] datetime NULL,
    [UpdateDate] datetime NULL,
    [bizId] varchar(50) NULL,
    PRIMARY KEY ([Id])
);
CREATE TABLE dbo.[Location] (
    [Id] int NOT NULL,
    [Name] varchar(50) NULL,
    [Remarks] nchar(500) NULL,
    [CreateDate] date NULL,
    [UpdateDate] date NULL,
    [bizId] varchar(50) NULL,
    PRIMARY KEY ([Id])
);
CREATE TABLE dbo.[MyBusinessInfo] (
    [Id] decimal(18,0) NOT NULL,
    [BizName] nvarchar(500) NULL,
    [BizAddress] nvarchar(500) NULL,
    [Mobile] nvarchar(500) NULL,
    [Email] nvarchar(500) NULL,
    [Website] nvarchar(500) NULL,
    [Tagline] nvarchar(500) NULL,
    PRIMARY KEY ([Id])
);
CREATE TABLE dbo.[Payment] (
    [Id] int NOT NULL,
    [SOId] varchar(50) NULL,
    [PaymentMethod] varchar(50) NULL,
    [PaymentAmount] decimal(10,2) NOT NULL,
    [ReceivedDate] datetime NOT NULL,
    [Remarks] varchar(500) NULL,
    PRIMARY KEY ([Id])
);
CREATE TABLE dbo.[PO] (
    [Id] varchar(50) NOT NULL,
    [POSerial] int NULL,
    [BillAmount] decimal(18,2) NOT NULL,
    [BillPaid] decimal(18,2) NOT NULL,
    [Discount] decimal(18,2) NULL,
    [Balance] decimal(18,2) NULL,
    [PrevBalance] decimal(18,2) NULL,
    [Date] datetime NULL,
    [PurchaseReturn] bit NULL,
    [SupplierId] int NULL,
    [PODId] numeric(18,0) NULL,
    [PurchaseOrderAmount] decimal(18,2) NULL,
    [PurchaseReturnAmount] decimal(18,2) NULL,
    [PurchaseOrderQty] decimal(18,2) NULL,
    [PurchaseReturnQty] decimal(18,2) NULL,
    [PaymentMethod] nvarchar(100) NULL,
    [PaymentDetail] nvarchar(500) NULL,
    [Remarks] nvarchar(500) NULL,
    [Remarks2] nvarchar(500) NULL,
    [EmployeeId] int NULL,
    PRIMARY KEY ([Id])
);
CREATE TABLE dbo.[POD] (
    [Auto] numeric(18,0) IDENTITY(1,1) NOT NULL,
    [POId] varchar(50) NULL,
    [PODId] int NULL,
    [ProductId] int NULL,
    [OpeningStock] decimal(18,2) NULL,
    [Quantity] int NULL,
    [PurchasePrice] numeric(18,2) NULL,
    [PerPack] decimal(18,0) NULL,
    [IsPack] bit NULL,
    [SaleType] bit NULL,
    [Remarks] nvarchar(500) NULL,
    PRIMARY KEY ([Auto])
);
CREATE TABLE dbo.[Product] (
    [Id] int NOT NULL,
    [Name] varchar(500) NULL,
    [PurchasePrice] numeric(18,2) NOT NULL,
    [SalePrice] numeric(18,2) NOT NULL,
    [Stock] decimal(18,2) NULL,
    [PerPack] int NULL,
    [totalPiece] decimal(18,2) NOT NULL,
    [Saleable] bit NOT NULL,
    [RackPosition] varchar(100) NULL,
    [SupplierId] int NOT NULL,
    [Image] varchar(500) NULL,
    [Remarks] varchar(1000) NULL,
    [BarCode] varchar(100) NULL,
    [ReOrder] int NULL,
    [LocationId] int NULL,
    [CreateDate] datetime NULL,
    [UpdateDate] datetime NULL,
    PRIMARY KEY ([Id])
);
CREATE TABLE dbo.[SO] (
    [Id] varchar(50) NOT NULL,
    [SOSerial] int NULL,
    [BillAmount] decimal(18,2) NOT NULL,
    [BillPaid] decimal(18,2) NOT NULL,
    [Discount] decimal(18,2) NULL,
    [Balance] decimal(18,2) NULL,
    [PrevBalance] decimal(18,2) NULL,
    [Date] datetime NULL,
    [SaleReturn] bit NULL,
    [CustomerId] int NULL,
    [SODId] numeric(18,0) NULL,
    [SaleOrderAmount] decimal(18,2) NULL,
    [SaleReturnAmount] decimal(18,2) NULL,
    [SaleOrderQty] decimal(18,2) NULL,
    [SaleReturnQty] decimal(18,2) NULL,
    [Profit] decimal(18,2) NULL,
    [PaymentMethod] nvarchar(100) NULL,
    [PaymentDetail] nvarchar(500) NULL,
    [Remarks] nvarchar(500) NULL,
    [Remarks2] nvarchar(500) NULL,
    [EmployeeId] int NULL,
    PRIMARY KEY ([Id])
);
CREATE TABLE dbo.[SOD] (
    [Auto] numeric(18,0) IDENTITY(1,1) NOT NULL,
    [SOId] varchar(50) NULL,
    [SODId] int NULL,
    [ProductId] int NULL,
    [OpeningStock] decimal(18,2) NULL,
    [Quantity] int NULL,
    [SalePrice] numeric(18,2) NULL,
    [PurchasePrice] decimal(18,2) NULL,
    [PerPack] decimal(18,0) NULL,
    [IsPack] bit NULL,
    [SaleType] bit NULL,
    [Profit] decimal(18,2) NULL,
    [Remarks] nvarchar(500) NULL,
    PRIMARY KEY ([Auto])
);
CREATE TABLE dbo.[Supplier] (
    [Id] int NOT NULL,
    [Name] varchar(50) NULL,
    [Address] varchar(100) NULL,
    [Balance] decimal(10,2) NULL,
    [CreateDate] datetime NULL,
    [UpdateDate] datetime NULL,
    [bizId] varchar(50) NULL,
    PRIMARY KEY ([Id])
);
ALTER TABLE dbo.[Employee] ADD CONSTRAINT [FK_Employee_Department] FOREIGN KEY ([DepartmentId]) REFERENCES dbo.[Department]([Id]);
ALTER TABLE dbo.[Payment] ADD CONSTRAINT [FK_Payment_SO] FOREIGN KEY ([SOId]) REFERENCES dbo.[SO]([Id]);
ALTER TABLE dbo.[PO] ADD CONSTRAINT [FK_PO_Employee] FOREIGN KEY ([EmployeeId]) REFERENCES dbo.[Employee]([Id]);
ALTER TABLE dbo.[PO] ADD CONSTRAINT [FK_PO_Supplier] FOREIGN KEY ([SupplierId]) REFERENCES dbo.[Supplier]([Id]);
ALTER TABLE dbo.[POD] ADD CONSTRAINT [FK_POD_PO] FOREIGN KEY ([POId]) REFERENCES dbo.[PO]([Id]);
ALTER TABLE dbo.[POD] ADD CONSTRAINT [FK_POD_Product] FOREIGN KEY ([ProductId]) REFERENCES dbo.[Product]([Id]);
ALTER TABLE dbo.[Product] ADD CONSTRAINT [FK_Product_Location] FOREIGN KEY ([LocationId]) REFERENCES dbo.[Location]([Id]);
ALTER TABLE dbo.[Product] ADD CONSTRAINT [FK_Product_Supplier] FOREIGN KEY ([SupplierId]) REFERENCES dbo.[Supplier]([Id]);
ALTER TABLE dbo.[SO] ADD CONSTRAINT [FK_SO_Customer] FOREIGN KEY ([CustomerId]) REFERENCES dbo.[Customer]([Id]);
ALTER TABLE dbo.[SO] ADD CONSTRAINT [FK_SO_Employee] FOREIGN KEY ([EmployeeId]) REFERENCES dbo.[Employee]([Id]);
ALTER TABLE dbo.[SOD] ADD CONSTRAINT [FK_SOD_Product] FOREIGN KEY ([ProductId]) REFERENCES dbo.[Product]([Id]);
ALTER TABLE dbo.[SOD] ADD CONSTRAINT [FK_SOD_SO] FOREIGN KEY ([SOId]) REFERENCES dbo.[SO]([Id]);
INSERT dbo.Department(Id,Name) VALUES(1,'Administration');
INSERT dbo.Location(Id,Name) VALUES(1,'Main');

-- Read-only dbo report queries recovered from the repository archive (schema only).
-- EXEC separates CREATE PROCEDURE batches for the ODBC bootstrap, without GO.
EXEC(N'CREATE PROCEDURE [dbo].[spPOReport] @PurchaseOrderID nvarchar(36)
AS
SELECT dbo.PO.Id,dbo.PO.POSerial,dbo.PO.PurchaseOrderQty,dbo.PO.PurchaseReturnQty, dbo.Supplier.Name, dbo.Product.Name AS ProductName, dbo.POD.PurchasePrice, dbo.POD.Quantity, dbo.POD.PerPack, dbo.POD.IsPack,
dbo.MyBusinessInfo.BizName, dbo.MyBusinessInfo.BizAddress, dbo.MyBusinessInfo.Mobile, dbo.MyBusinessInfo.Email, dbo.MyBusinessInfo.Website, dbo.MyBusinessInfo.Tagline,
(CASE WHEN dbo.POD.IsPack = 0 THEN dbo.POD.PurchasePrice * dbo.POD.Quantity ELSE dbo.POD.PurchasePrice * dbo.POD.Quantity * dbo.POD.PerPack END) AS ItemTotal,
(CASE WHEN dbo.POD.SaleType = 0 THEN ''O'' ELSE ''R'' END) AS SaleType,
dbo.PO.PurchaseOrderAmount, dbo.PO.PurchaseReturnAmount, dbo.PO.BillPaid, dbo.PO.Discount, dbo.PO.Balance, dbo.PO.PrevBalance, dbo.PO.Date, dbo.PO.Remarks
FROM     dbo.MyBusinessInfo, dbo.POD INNER JOIN
dbo.Product ON dbo.POD.ProductId = dbo.Product.Id RIGHT JOIN
dbo.PO ON dbo.POD.POId = dbo.PO.Id INNER JOIN
dbo.Supplier ON dbo.PO.SupplierId = dbo.Supplier.Id
WHERE  (dbo.PO.Id = @PurchaseOrderID)');
EXEC(N'CREATE PROCEDURE [dbo].[spSOReport] @SaleOrderID nvarchar(36)
AS
SELECT dbo.SO.Id,dbo.SO.SOSerial,dbo.SO.SaleOrderQty,dbo.SO.SaleReturnQty, dbo.Customer.Name, dbo.Product.Name AS ProductName, dbo.SOD.SalePrice, dbo.SOD.Quantity, dbo.SOD.PerPack, dbo.SOD.IsPack,
dbo.MyBusinessInfo.BizName, dbo.MyBusinessInfo.BizAddress, dbo.MyBusinessInfo.Mobile, dbo.MyBusinessInfo.Email, dbo.MyBusinessInfo.Website, dbo.MyBusinessInfo.Tagline,
(CASE WHEN dbo.SOD.IsPack = 0 THEN dbo.SOD.SalePrice * dbo.SOD.Quantity ELSE dbo.SOD.SalePrice * dbo.SOD.Quantity * dbo.SOD.PerPack END) AS ItemTotal,
(CASE WHEN dbo.SOD.SaleType = 0 THEN ''O'' ELSE ''R'' END) AS SaleType,
dbo.SO.SaleOrderAmount, dbo.SO.SaleReturnAmount, dbo.SO.BillPaid, dbo.SO.Discount, dbo.SO.Balance, dbo.SO.PrevBalance, dbo.SO.Date, dbo.SO.Remarks
FROM    dbo.MyBusinessInfo, dbo.SOD INNER JOIN
dbo.Product ON dbo.SOD.ProductId = dbo.Product.Id RIGHT JOIN
dbo.SO ON dbo.SOD.SOId = dbo.SO.Id INNER JOIN
dbo.Customer ON dbo.SO.CustomerId = dbo.Customer.Id
WHERE  (dbo.SO.Id = @SaleOrderID)');
