$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Data

function Find-SqlLocalDB {
  $cmd = Get-Command SqlLocalDB.exe -ErrorAction SilentlyContinue
  if ($cmd) { return $cmd.Source }
  $hit = Get-ChildItem "${env:ProgramFiles}\Microsoft SQL Server" -Recurse -Filter SqlLocalDB.exe -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($hit) { return $hit.FullName }
  throw 'SQL Server LocalDB is not installed'
}

$localdb = Find-SqlLocalDB
$localReady = $false
for ($attempt = 1; $attempt -le 4; $attempt++) {
  & $localdb create SharedTenantQA | Out-Host
  & $localdb start SharedTenantQA | Out-Host
  $info = & $localdb info SharedTenantQA | Out-String
  if ($info -match 'State:\s+Running') { $localReady = $true; break }
  Start-Sleep -Seconds (3 * $attempt)
}
if (-not $localReady) { throw 'Cannot start isolated LocalDB instance' }

function Conn([string]$db = 'master') {
  $c = New-Object System.Data.SqlClient.SqlConnection "Data Source=(localdb)\SharedTenantQA;Initial Catalog=$db;Integrated Security=True;Connect Timeout=20"
  $c.Open()
  return $c
}

function Exec($conn, [string]$sql) {
  foreach ($batch in [regex]::Split($sql, '(?im)^\s*GO\s*$')) {
    if ([string]::IsNullOrWhiteSpace($batch)) { continue }
    $cmd = $conn.CreateCommand()
    $cmd.CommandText = $batch
    $cmd.CommandTimeout = 60
    try { [void]$cmd.ExecuteNonQuery() }
    catch { throw ("SQL failed: " + $_.Exception.Message + "`n" + $batch.Substring(0, [Math]::Min(240, $batch.Length))) }
  }
}

function Scalar($conn, [string]$sql) {
  $cmd = $conn.CreateCommand()
  $cmd.CommandText = $sql
  return $cmd.ExecuteScalar()
}

function Encrypt-Legacy([string]$plain) {
  $md5 = [Security.Cryptography.MD5]::Create()
  $des = [Security.Cryptography.TripleDES]::Create()
  try {
    $des.Key = $md5.ComputeHash([Text.Encoding]::ASCII.GetBytes('d3A#'))
    $des.Mode = [Security.Cryptography.CipherMode]::ECB
    $bytes = [Text.Encoding]::ASCII.GetBytes($plain)
    return [Convert]::ToBase64String($des.CreateEncryptor().TransformFinalBlock($bytes, 0, $bytes.Length))
  } finally { $des.Dispose(); $md5.Dispose() }
}

$master = Conn
$id = Scalar $master "SELECT DB_ID('InventorySharedQA')"
if ($id -isnot [DBNull] -and $id) {
  Exec $master 'ALTER DATABASE InventorySharedQA SET SINGLE_USER WITH ROLLBACK IMMEDIATE'
  Exec $master 'DROP DATABASE InventorySharedQA'
}
Exec $master 'CREATE DATABASE InventorySharedQA'
$master.Close()

$db = Conn 'InventorySharedQA'
$root = Split-Path (Split-Path $PSScriptRoot -Parent) -Parent
if (-not (Test-Path (Join-Path $PSScriptRoot 'Migrate-SharedTenancy.sql'))) { $root = (Get-Location).Path }
$fresh = Join-Path $PSScriptRoot '..\inventory-onboarding\FreshInventory.sql'
$migrate = Join-Path $PSScriptRoot 'Migrate-SharedTenancy.sql'
$enable = Join-Path $PSScriptRoot 'Enable-SharedTenancy.sql'

# FreshInventory uses EXEC batches, not GO.
Exec $db ([IO.File]::ReadAllText($fresh))
$defaultPass = Encrypt-Legacy 'DefaultAdmin#2026'
Exec $db 'INSERT dbo.MyBusinessInfo(Id,BizName) VALUES(1,N''Default Biz'')'
Exec $db 'INSERT dbo.Supplier(Id,Name) VALUES(1,''Default Supplier'')'
Exec $db 'INSERT dbo.Product(Id,Name,PurchasePrice,SalePrice,totalPiece,Saleable,SupplierId) VALUES(1,''Default Product'',1,2,5,1,1)'
Exec $db ("INSERT dbo.Employee(Id,Login,Password,EmployeeTypeId,DepartmentId,IsActive) VALUES(1,'default-admin','{0}',1,1,1)" -f $defaultPass.Replace("'","''"))

Exec $db ([IO.File]::ReadAllText($migrate))
Exec $db ([IO.File]::ReadAllText($migrate)) # repeatable
if ((Scalar $db "SELECT TenantId FROM dbo.Product WHERE Id=1") -ne 'default') { throw 'Existing product was not assigned to default' }
if ((Scalar $db "SELECT AdminLogin FROM dbo.InventoryOrg WHERE TenantId='default'") -ne 'default-admin') { throw 'Default admin login was not preserved' }
if ((Scalar $db "SELECT TenantId FROM dbo.InventoryDirectory WHERE Login='default-admin'") -ne 'default') { throw 'Default admin was not written to the login directory' }

Exec $db ([IO.File]::ReadAllText($enable))

function Set-Tenant($conn, $tenant) {
  $cmd = $conn.CreateCommand()
  $cmd.CommandText = "EXEC sys.sp_set_session_context @key=N'InventoryTenant', @value=@v"
  $null = $cmd.Parameters.AddWithValue('@v', $(if ($tenant) { $tenant } else { [DBNull]::Value }))
  [void]$cmd.ExecuteNonQuery()
}

$orgs = @(
  @{ Id='abc'; Login='abcadmin'; Grants='products.View' },
  @{ Id='abcd'; Login='abcdadmin'; Grants='products.View,products.Add,stock.View,sales.View,purchases.View' },
  @{ Id='abcdef'; Login='abcdefadmin'; Grants='products.View,customers.View,customers.Add,sales.View,sales.Add,sales.Print,purchases.View,purchases.Add' },
  @{ Id='abcdefgh'; Login='abcdefghadmin'; Grants='products.View,products.Add,products.Edit,stock.View,stock.Print,customers.View,customers.Add,customers.Edit,suppliers.View,suppliers.Add,suppliers.Edit,sales.View,sales.Add,sales.Edit,sales.Print,purchases.View,purchases.Add,purchases.Edit,purchases.Print,payments.View,payments.Add,dashboard.View,summary.View,business.Edit' }
)

foreach ($org in $orgs) {
  Exec $db ("INSERT dbo.InventoryOrg(TenantId,Name,AdminLogin,Contact) VALUES('{0}',N'{0}', '{1}', '{0}@example.test')" -f $org.Id, $org.Login)
  Exec $db ("INSERT dbo.InventoryPolicy(TenantId,Revision,Grants,Blocked,Expiry,GraceDays,Business,Contact,Actor,Event,Changed) VALUES('{0}',1,'{1}',0,4102444800,7,N'{0}','{0}@example.test',N'qa','Issue',1)" -f $org.Id, $org.Grants)
  Set-Tenant $db $org.Id
  Exec $db ("INSERT dbo.Department(Id,Name,TenantId) VALUES(1,'Administration','{0}')" -f $org.Id)
  Exec $db ("INSERT dbo.Location(Id,Name,TenantId) VALUES(1,'Main','{0}')" -f $org.Id)
  Exec $db ("INSERT dbo.MyBusinessInfo(Id,BizName,TenantId) VALUES(1,N'{0}','{0}')" -f $org.Id)
  Exec $db ("INSERT dbo.Supplier(Id,Name,TenantId) VALUES(1,'{0} Supplier','{0}')" -f $org.Id)
  Exec $db ("INSERT dbo.Product(Id,Name,PurchasePrice,SalePrice,totalPiece,Saleable,SupplierId,Stock,TenantId) VALUES(1,'{0} Product',1,2,3,1,1,3,'{0}')" -f $org.Id)
  Exec $db ("INSERT dbo.Customer(Id,Name,TenantId) VALUES(1,'{0} Customer','{0}')" -f $org.Id)
  Exec $db ("INSERT dbo.Employee(Id,Login,Password,EmployeeTypeId,DepartmentId,IsActive,TenantId) VALUES(1,'{0}','x',1,1,1,'{1}')" -f $org.Login, $org.Id)
}

# Each org sees only its product, even with the same Id=1.
foreach ($org in $orgs) {
  Set-Tenant $db $org.Id
  $name = [string](Scalar $db 'SELECT Name FROM dbo.Product WHERE Id=1')
  if ($name -ne ($org.Id + ' Product')) { throw "$($org.Id) saw product '$name'" }
  $count = [int](Scalar $db 'SELECT COUNT(*) FROM dbo.Product')
  if ($count -ne 1) { throw "$($org.Id) saw $count products" }
  $other = [string](Scalar $db "SELECT Name FROM dbo.Product WHERE Name='abc Product'")
  if ($org.Id -ne 'abc' -and $other) { throw "$($org.Id) could read ABC product" }
}

# Cross-tenant write is blocked.
Set-Tenant $db 'abcd'
try {
  Exec $db "UPDATE dbo.Product SET Name='Hacked' WHERE TenantId='abc' AND Id=1"
  $changed = [int](Scalar $db "SELECT COUNT(*) FROM dbo.Product WHERE Name='Hacked'")
  if ($changed -ne 0) { throw 'abcd updated another tenant product' }
} catch {
  if ($_.Exception.Message -notmatch 'blocked|security|tenant') { throw }
}
Set-Tenant $db 'abc'
if ([string](Scalar $db 'SELECT Name FROM dbo.Product WHERE Id=1') -ne 'abc Product') { throw 'ABC product was changed by another org' }

# Stored procedure respects tenant.
Set-Tenant $db 'abcdef'
Exec $db "INSERT dbo.SO(Id,BillAmount,BillPaid,CustomerId,SaleReturn,TenantId) VALUES('SO-ABCDEF',10,0,1,0,'abcdef')"
$cmd = $db.CreateCommand()
$cmd.CommandText = "EXEC dbo.spSOReport @SaleOrderID"
$null = $cmd.Parameters.AddWithValue('@SaleOrderID', 'SO-ABCDEF')
$reader = $cmd.ExecuteReader()
if (-not $reader.Read()) { throw 'abcdef could not read its own sales report' }
$reader.Close()
Set-Tenant $db 'abc'
$cmd = $db.CreateCommand()
$cmd.CommandText = "EXEC dbo.spSOReport @SaleOrderID"
$null = $cmd.Parameters.AddWithValue('@SaleOrderID', 'SO-ABCDEF')
$reader = $cmd.ExecuteReader()
if ($reader.Read()) { throw 'abc could read abcdef sales report' }
$reader.Close()

# Blocking and renewal are license-row changes.
Exec $db "INSERT dbo.InventoryPolicy(TenantId,Revision,Grants,Blocked,Expiry,GraceDays,Business,Contact,Actor,Event,Changed) SELECT TenantId,2,Grants,1,Expiry,GraceDays,Business,Contact,N'qa',N'Block',2 FROM dbo.InventoryPolicy WHERE TenantId='abc' AND Revision=1"
if ([int](Scalar $db "SELECT Blocked FROM dbo.InventoryPolicy WHERE TenantId='abc' AND Revision=2") -ne 1) { throw 'Block did not persist' }
Exec $db "INSERT dbo.InventoryPolicy(TenantId,Revision,Grants,Blocked,Expiry,GraceDays,Business,Contact,Actor,Event,Changed) SELECT TenantId,3,Grants,0,Expiry+86400,GraceDays,Business,Contact,N'qa',N'Renew',3 FROM dbo.InventoryPolicy WHERE TenantId='abc' AND Revision=2"
if ([int64](Scalar $db "SELECT Expiry FROM dbo.InventoryPolicy WHERE TenantId='abc' AND Revision=3") -le 4102444800) { throw 'Renew did not extend expiry' }

# No tenant context returns no business rows.
Set-Tenant $db $null
if ([int](Scalar $db 'SELECT COUNT(*) FROM dbo.Product') -ne 0) { throw 'Unauthenticated context saw products' }

# Existing default admin remains reachable after switch-on.
if ((Scalar $db "SELECT TenantId FROM dbo.InventoryDirectory WHERE Login='default-admin'") -ne 'default') { throw 'Default admin directory row missing after switch-on' }
Set-Tenant $db 'default'
if ([string](Scalar $db "SELECT Password FROM dbo.Employee WHERE Login='default-admin'") -ne $defaultPass) { throw 'Default admin password row was not readable in the default tenant' }
if ([string](Scalar $db 'SELECT Name FROM dbo.Product WHERE Id=1') -ne 'Default Product') { throw 'Default admin tenant could not read the original product' }
Set-Tenant $db 'abc'
if ([string](Scalar $db 'SELECT Name FROM dbo.Product WHERE Id=1') -eq 'Default Product') { throw 'ABC saw the default product' }

# Same numeric IDs stay independent; identity values are global and harmless.
Set-Tenant $db 'abcd'
if ([int](Scalar $db 'SELECT Id FROM dbo.Product WHERE Name=''abcd Product''') -ne 1) { throw 'ABCD product id was not reused independently' }

# Departments and stores are tenant-scoped, including EF-style Id-only updates and deletes.
Set-Tenant $db 'abc'
Exec $db "INSERT dbo.Department(Id,Name,TenantId) VALUES(2,'ABC Desk','abc')"
Exec $db "INSERT dbo.Location(Id,Name,TenantId) VALUES(2,'ABC Store','abc')"
if ([int](Scalar $db 'SELECT COUNT(*) FROM dbo.Department') -ne 2) { throw 'ABC department count was wrong' }
Set-Tenant $db 'abcd'
if ([string](Scalar $db "SELECT Name FROM dbo.Department WHERE Id=2")) { throw 'ABCD saw ABC department' }
if ([string](Scalar $db "SELECT Name FROM dbo.Location WHERE Id=2")) { throw 'ABCD saw ABC store' }
Exec $db "UPDATE dbo.Department SET Name='Hacked' WHERE Id=1"
Exec $db "DELETE FROM dbo.Location WHERE Id=1"
Set-Tenant $db 'abc'
if ([string](Scalar $db 'SELECT Name FROM dbo.Department WHERE Id=1') -ne 'Administration') { throw 'ABCD updated ABC department through an Id-only write' }
if ([string](Scalar $db 'SELECT Name FROM dbo.Location WHERE Id=1') -ne 'Main') { throw 'ABCD deleted ABC store through an Id-only delete' }
if ([string](Scalar $db 'SELECT Name FROM dbo.Department WHERE Id=2') -ne 'ABC Desk') { throw 'ABC department was lost' }

# Purchase report procedure is tenant-scoped.
Set-Tenant $db 'abcdef'
Exec $db "INSERT dbo.PO(Id,BillAmount,BillPaid,SupplierId,PurchaseReturn,TenantId) VALUES('PO-ABCDEF',10,0,1,0,'abcdef')"
$cmd = $db.CreateCommand()
$cmd.CommandText = "EXEC dbo.spPOReport @PurchaseOrderID"
$null = $cmd.Parameters.AddWithValue('@PurchaseOrderID', 'PO-ABCDEF')
$reader = $cmd.ExecuteReader()
if (-not $reader.Read()) { throw 'abcdef could not read its own purchase report' }
$reader.Close()
Set-Tenant $db 'abc'
$cmd = $db.CreateCommand()
$cmd.CommandText = "EXEC dbo.spPOReport @PurchaseOrderID"
$null = $cmd.Parameters.AddWithValue('@PurchaseOrderID', 'PO-ABCDEF')
$reader = $cmd.ExecuteReader()
if ($reader.Read()) { throw 'abc could read abcdef purchase report' }
$reader.Close()

# Views inherit the same row filter.
Exec $db 'CREATE VIEW dbo.vwInventoryProduct AS SELECT Id, Name, TenantId FROM dbo.Product'
Set-Tenant $db 'abc'
if ([int](Scalar $db 'SELECT COUNT(*) FROM dbo.vwInventoryProduct') -ne 1) { throw 'View leaked or hid ABC products' }
if ([string](Scalar $db 'SELECT Name FROM dbo.vwInventoryProduct') -ne 'abc Product') { throw 'View returned the wrong tenant product' }

# Connection pooling must not keep a previous tenant on a reused connection.
$db.Close()
$poolCs = 'Data Source=(localdb)\SharedTenantQA;Initial Catalog=InventorySharedQA;Integrated Security=True;Pooling=true;Max Pool Size=1;Connect Timeout=20'
$pooled = New-Object System.Data.SqlClient.SqlConnection $poolCs
$pooled.Open()
Set-Tenant $pooled 'abc'
if ([string](Scalar $pooled 'SELECT Name FROM dbo.Product WHERE Id=1') -ne 'abc Product') { throw 'Pooled connection did not see ABC' }
Set-Tenant $pooled $null
$pooled.Close()
$reused = New-Object System.Data.SqlClient.SqlConnection $poolCs
$reused.Open()
if ([int](Scalar $reused 'SELECT COUNT(*) FROM dbo.Product') -ne 0) { throw 'Pooled connection leaked the previous tenant context' }
Set-Tenant $reused 'abcdefgh'
if ([string](Scalar $reused 'SELECT Name FROM dbo.Product WHERE Id=1') -ne 'abcdefgh Product') { throw 'Reused connection could not switch tenant' }
$reused.Close()

# A normal database owner, not sysadmin, can migrate, enable RLS, and roll back.
$master = Conn
$id = Scalar $master "SELECT DB_ID('InventorySharedOwnerQA')"
if ($id -isnot [DBNull] -and $id) {
  Exec $master 'ALTER DATABASE InventorySharedOwnerQA SET SINGLE_USER WITH ROLLBACK IMMEDIATE'
  Exec $master 'DROP DATABASE InventorySharedOwnerQA'
}
Exec $master 'CREATE DATABASE InventorySharedOwnerQA'
$master.Close()
$ownerDb = Conn 'InventorySharedOwnerQA'
Exec $ownerDb ([IO.File]::ReadAllText($fresh))
Exec $ownerDb 'INSERT dbo.MyBusinessInfo(Id,BizName) VALUES(1,N''Owner Biz'')'
Exec $ownerDb 'INSERT dbo.Supplier(Id,Name) VALUES(1,''Owner Supplier'')'
Exec $ownerDb 'INSERT dbo.Product(Id,Name,PurchasePrice,SalePrice,totalPiece,Saleable,SupplierId) VALUES(1,''Owner Product'',1,2,5,1,1)'
Exec $ownerDb 'CREATE USER SharedDbOwner WITHOUT LOGIN'
Exec $ownerDb 'ALTER ROLE db_owner ADD MEMBER SharedDbOwner'
Exec $ownerDb 'EXECUTE AS USER=''SharedDbOwner'''
if ([int](Scalar $ownerDb 'SELECT IS_SRVROLEMEMBER(''sysadmin'')') -ne 0) { throw 'db_owner fixture unexpectedly has sysadmin' }
Exec $ownerDb ([IO.File]::ReadAllText($migrate))
Exec $ownerDb ([IO.File]::ReadAllText($enable))
Exec $ownerDb "EXEC sys.sp_set_session_context @key=N'InventoryTenant', @value=N'default'"
if ([string](Scalar $ownerDb 'SELECT Name FROM dbo.Product WHERE Id=1') -ne 'Owner Product') { throw 'db_owner could not read default rows after enabling RLS' }
Exec $ownerDb "EXEC sys.sp_set_session_context @key=N'InventoryTenant', @value=NULL"
if ([int](Scalar $ownerDb 'SELECT COUNT(*) FROM dbo.Product') -ne 0) { throw 'db_owner session without tenant still saw products' }
$rollback = Join-Path $PSScriptRoot 'Rollback-SharedTenancy.sql'
Exec $ownerDb ([IO.File]::ReadAllText($rollback))
if ([string](Scalar $ownerDb 'SELECT Name FROM dbo.Product WHERE Id=1') -ne 'Owner Product') { throw 'Rollback did not restore unfiltered reads' }
Exec $ownerDb 'REVERT'
$ownerDb.Close()

# Extra legacy tables must fail the migration instead of remaining unfiltered.
$master = Conn
$id = Scalar $master "SELECT DB_ID('InventorySharedExtraQA')"
if ($id -isnot [DBNull] -and $id) {
  Exec $master 'ALTER DATABASE InventorySharedExtraQA SET SINGLE_USER WITH ROLLBACK IMMEDIATE'
  Exec $master 'DROP DATABASE InventorySharedExtraQA'
}
Exec $master 'CREATE DATABASE InventorySharedExtraQA'
$master.Close()
$extra = Conn 'InventorySharedExtraQA'
Exec $extra ([IO.File]::ReadAllText($fresh))
Exec $extra 'CREATE TABLE dbo.LegacyExtra(Id int NOT NULL PRIMARY KEY)'
$failed = $false
try { Exec $extra ([IO.File]::ReadAllText($migrate)) } catch { $failed = $true }
if (-not $failed) { throw 'Migration accepted an unhandled legacy table' }
$extra.Close()

# Rollback must refuse while another organization still has rows.
$db = Conn 'InventorySharedQA'
$refused = $false
try { Exec $db ([IO.File]::ReadAllText($rollback)) } catch { $refused = $true }
if (-not $refused) { throw 'Rollback dropped row-level security while other organizations still existed' }
Set-Tenant $db 'abc'
if ([string](Scalar $db 'SELECT Name FROM dbo.Product WHERE Id=1') -ne 'abc Product') { throw 'Refused rollback changed tenant isolation' }
$db.Close()

Write-Output 'Shared tenancy isolation, reports, pooling, default admin, db_owner switch-on, rollback, block and renewal checks passed for ABC, ABCD, ABCDEF and ABCDEFGH.'
