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
