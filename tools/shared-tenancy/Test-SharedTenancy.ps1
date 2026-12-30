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
Exec $db 'INSERT dbo.MyBusinessInfo(Id,BizName) VALUES(1,N''Default Biz'')'
Exec $db 'INSERT dbo.Supplier(Id,Name) VALUES(1,''Default Supplier'')'
Exec $db 'INSERT dbo.Product(Id,Name,PurchasePrice,SalePrice,totalPiece,Saleable,SupplierId) VALUES(1,''Default Product'',1,2,5,1,1)'
Exec $db 'INSERT dbo.Employee(Id,Login,Password,EmployeeTypeId,DepartmentId,IsActive) VALUES(1,''default-admin'',''x'',1,1,1)'

Exec $db ([IO.File]::ReadAllText($migrate))
Exec $db ([IO.File]::ReadAllText($migrate)) # repeatable
if ((Scalar $db "SELECT TenantId FROM dbo.Product WHERE Id=1") -ne 'default') { throw 'Existing product was not assigned to default' }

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

$db.Close()
Write-Output 'Shared tenancy isolation, reports, block and renewal checks passed for ABC, ABCD, ABCDEF and ABCDEFGH.'
