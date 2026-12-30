-- Run once in a separate protected, empty control catalog. Never in a customer database.
CREATE TABLE dbo.InventoryJob (
    Job uniqueidentifier NOT NULL PRIMARY KEY,
    Tenant varchar(40) COLLATE Latin1_General_100_CI_AS NOT NULL UNIQUE,
    AdminLogin varchar(50) COLLATE Latin1_General_100_CI_AS NOT NULL UNIQUE,
    Business nvarchar(120) NOT NULL, Contact varchar(254) NOT NULL,
    Package varchar(20) NOT NULL, TemplateRevision int NOT NULL CHECK(TemplateRevision>0),
    Duration int NOT NULL, Unit varchar(6) NOT NULL,
    CHECK ((Unit='months' AND Duration BETWEEN 1 AND 120) OR
           (Unit='days' AND Duration BETWEEN 1 AND 3650) OR (Unit='years' AND Duration BETWEEN 1 AND 10)),
    Actor nvarchar(128) NOT NULL,
    State varchar(20) NOT NULL DEFAULT 'Pending' CHECK(State IN
        ('Pending','Provisioning','Ready','Failed','Reconcile')),
    Created datetime2 NOT NULL DEFAULT SYSUTCDATETIME(),
    Changed datetime2 NOT NULL DEFAULT SYSUTCDATETIME(),
    Attempt uniqueidentifier NULL,
    Catalog varchar(96) NULL, Pin uniqueidentifier NULL, SqlLogin varchar(128) NULL,
    Wrapped varbinary(1024) NULL, ServerName varchar(253) NULL,
    CHECK(State<>'Ready' OR (Catalog IS NOT NULL AND Pin IS NOT NULL AND ServerName IS NOT NULL))
);
CREATE UNIQUE INDEX UniqueCatalog ON dbo.InventoryJob(Catalog) WHERE Catalog IS NOT NULL;
CREATE UNIQUE INDEX UniquePin ON dbo.InventoryJob(Pin) WHERE Pin IS NOT NULL;
CREATE UNIQUE INDEX UniquePrincipal ON dbo.InventoryJob(SqlLogin) WHERE SqlLogin IS NOT NULL;
CREATE TABLE dbo.InventoryJobEvent (
    EventNo bigint IDENTITY PRIMARY KEY, Job uniqueidentifier NOT NULL,
    State varchar(20) NOT NULL, Attempt uniqueidentifier NULL,
    AtUtc datetime2 NOT NULL DEFAULT SYSUTCDATETIME()
);
EXEC(N'CREATE TRIGGER dbo.InventoryJobHistory ON dbo.InventoryJob AFTER INSERT,UPDATE AS
BEGIN
    SET NOCOUNT ON;
    IF EXISTS (SELECT 1 FROM deleted d JOIN inserted i ON d.Job=i.Job
        WHERE d.State=''Ready'' OR NOT (
            (d.State=''Pending'' AND i.State=''Provisioning'') OR
            (d.State=''Provisioning'' AND i.State IN (''Ready'',''Failed'',''Reconcile'')) OR
            (d.State=''Failed'' AND i.State=''Pending'')))
        THROW 51000,''Invalid job transition'',1;
    INSERT dbo.InventoryJobEvent(Job,State,Attempt) SELECT Job,State,Attempt FROM inserted;
END');
EXEC(N'CREATE PROCEDURE dbo.RetryInventoryJob @job uniqueidentifier AS
    UPDATE dbo.InventoryJob SET State=''Pending'',Changed=SYSUTCDATETIME()
    WHERE Job=@job AND State=''Failed''');

EXEC(N'CREATE PROCEDURE dbo.RequestInventoryJob
    @job uniqueidentifier,@tenant varchar(40),@login varchar(50),@business nvarchar(120),@contact varchar(254),
    @package varchar(20),@version int,@duration int,@unit varchar(6),@actor nvarchar(128)
AS
BEGIN
    IF @package NOT IN (''Basic'',''Standard'',''Premium'') OR @tenant COLLATE Latin1_General_100_BIN2 LIKE ''%[^a-z0-9_-]%''
        THROW 51000,''Invalid request'',1;
    INSERT dbo.InventoryJob(Job,Tenant,AdminLogin,Business,Contact,Package,TemplateRevision,Duration,Unit,Actor)
        VALUES(@job,@tenant,@login,@business,@contact,@package,@version,@duration,@unit,@actor);
END');
