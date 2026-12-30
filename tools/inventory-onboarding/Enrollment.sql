-- Operator-only schema for a verified, empty tenant database. Never run from the application.
-- Insert exactly one reservation separately after verifying the catalog and admin profile.
CREATE TABLE dbo.InventoryEnrollment (
    Slot tinyint NOT NULL PRIMARY KEY CHECK (Slot=1),
    TenantId varchar(64) NOT NULL,
    AdminLogin varchar(50) NOT NULL,
    AdminType numeric(3,0) NOT NULL,
    AdminRight numeric(4,0) NOT NULL,
    DepartmentId int NOT NULL,
    Revision int NOT NULL DEFAULT 0,
    Salt binary(32) NULL,
    Verifier binary(32) NULL,
    PolicyBytes varbinary(max) NULL,
    CHECK ((Revision=0 AND Salt IS NULL AND Verifier IS NULL AND PolicyBytes IS NULL)
        OR (Revision>0 AND Salt IS NOT NULL AND Verifier IS NOT NULL AND PolicyBytes IS NOT NULL))
);

-- Invitation extension for new reservations. Never re-run the enrollment DDL on an existing tenant.
CREATE TABLE dbo.InventoryInvite (
    Invitation uniqueidentifier PRIMARY KEY,
    Digest binary(32) NULL,
    Draft varbinary(max) NOT NULL,
    Deadline datetime2 NOT NULL,
    IssuedBy nvarchar(128) NOT NULL,
    State varchar(12) NOT NULL CHECK(State IN ('Pending','Revoked','Consumed')),
    Changed datetime2 NOT NULL DEFAULT SYSUTCDATETIME(),
    ChangedBy nvarchar(128) NOT NULL
);
CREATE UNIQUE INDEX OnePending ON dbo.InventoryInvite(State) WHERE State='Pending';
CREATE TABLE dbo.InventoryNotice (
    Revision int NOT NULL, Kind varchar(20) NOT NULL, Recipient varchar(254) NOT NULL,
    DueUtc datetime2 NOT NULL, ExpiryUtc datetime2 NOT NULL,
    Status varchar(12) NOT NULL DEFAULT 'Pending'
        CHECK(Status IN ('Pending','Uncertain','Failed','Accepted','Delivered','Cancelled')),
    Attempt uniqueidentifier NULL,
    AttemptUtc datetime2 NULL,
    FinishedUtc datetime2 NULL,
    PRIMARY KEY (Revision,Kind)
);

-- Minimal transport projection written with the protected policy. No machine keys in the worker.
CREATE TABLE dbo.InventoryDelivery (
    Slot tinyint PRIMARY KEY CHECK(Slot=1),
    Catalog uniqueidentifier NOT NULL,
    Tenant varchar(64) NOT NULL,
    PolicyRevision int NOT NULL,
    ScheduleRevision int NOT NULL,
    PolicyDigest binary(32) NOT NULL,
    Recipient varchar(254) NOT NULL,
    ExpiryUtc datetime2 NOT NULL,
    GraceDays int NOT NULL CHECK(GraceDays BETWEEN 0 AND 30),
    Suspended bit NOT NULL
);
EXEC(N'CREATE VIEW dbo.InventoryDispatchState AS
    SELECT d.*, e.AdminLogin FROM dbo.InventoryDelivery d
    INNER JOIN dbo.InventoryEnrollment e ON e.Slot=d.Slot
      AND e.TenantId COLLATE Latin1_General_100_BIN2=d.Tenant
      AND e.Revision=d.PolicyRevision
      AND HASHBYTES(''SHA2_256'',e.PolicyBytes)=d.PolicyDigest');
