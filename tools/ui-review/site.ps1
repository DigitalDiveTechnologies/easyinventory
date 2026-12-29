if ($env:GITHUB_ACTIONS -ne 'true') { throw 'Use a disposable Windows runner' }
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Data
$project = @(Get-ChildItem X:\ -Recurse -File -Filter MYBUSINESS.csproj)
if ($project.Count -ne 1) { throw 'Expected exactly one Inventory web application' }
$source = $project[0].Directory.FullName
$app = Join-Path $env:RUNNER_TEMP 'inventory-license-qa-web'
Copy-Item -LiteralPath $source -Destination $app -Recurse
$issuer = Join-Path $env:GITHUB_WORKSPACE 'tools/inventory-licensing/Issue-License.ps1'
$private = Join-Path $env:RUNNER_TEMP 'qa-issuer-private.xml'
$public = Join-Path $env:RUNNER_TEMP 'qa-issuer-public.xml'
& $issuer -GenerateKey -PrivateKeyPath $private -PublicKeyPath $public
$key = Get-Content -Raw $public
$registry = New-Item -Type Directory -Path (Join-Path $env:RUNNER_TEMP 'qa-license-registry')
$appData = Join-Path $app 'App_Data'
New-Item -Type Directory -Force $appData | Out-Null
$ownerConfig = Join-Path $appData 'InventoryOwnerPortal.json'
if (Test-Path $ownerConfig) { throw 'Unexpected owner configuration in app files' }
$licenseFile = Join-Path $appData 'inventory-license.txt'
$fixtures = @(
 @{ Id='qa-license-01'; Months=1; Admin='qa-admin-01'; Db='InventoryLicenseQA01' }
)
$start = [DateTimeOffset]::UtcNow.AddMinutes(-5)
$start = [DateTimeOffset]::FromUnixTimeSeconds($start.ToUnixTimeSeconds())
$stamp = $start.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
foreach ($f in $fixtures) {
  & $issuer -PrivateKeyPath $private -CustomerId $f.Id -Months $f.Months -StartUtc $stamp -OutFile (Join-Path $registry.FullName ($f.Id + '.license'))
}
$sqlTool = Get-Command SqlLocalDB.exe -ErrorAction SilentlyContinue
if (-not $sqlTool) {
  $sqlTool = Get-ChildItem (Join-Path $env:ProgramFiles "Microsoft SQL Server") -Recurse -File -Filter SqlLocalDB.exe -ErrorAction SilentlyContinue | Select-Object -First 1
}
if (-not $sqlTool) { throw 'SQL Server LocalDB CLI not installed' }
$sqlExe = if ($sqlTool.Source) { $sqlTool.Source } else { $sqlTool.FullName }
& $sqlExe create InventoryQATemp
if ($LASTEXITCODE -ne 0) { throw 'Cannot create isolated LocalDB instance' }
& $sqlExe start InventoryQATemp
if ($LASTEXITCODE -ne 0) { throw 'Cannot start isolated LocalDB instance' }
function SQL($db, $query, $login=$null, $cipher=$null) {
  $conn = [System.Data.SqlClient.SqlConnection]::new("Data Source=(localdb)\InventoryQATemp;Initial Catalog=$db;Integrated Security=True;MultipleActiveResultSets=True;Connect Timeout=20")
  try {
    $conn.Open()
    $cmd=$conn.CreateCommand()
    $cmd.CommandText=$query
    if ($login) {
      $null=$cmd.Parameters.AddWithValue('@login',$login)
      $null=$cmd.Parameters.AddWithValue('@encoded',$cipher)
    }
    $null=$cmd.ExecuteNonQuery()
  } finally { $conn.Dispose() }
}
function Encode-QAPassword($password) {
  $md5=[Security.Cryptography.MD5]::Create()
  $tdes=[Security.Cryptography.TripleDES]::Create()
  try {
    $tdes.Key=$md5.ComputeHash([Text.Encoding]::UTF8.GetBytes('d3A#'))
    $tdes.Mode=[Security.Cryptography.CipherMode]::ECB
    $tdes.Padding=[Security.Cryptography.PaddingMode]::PKCS7
    $bytes=[Text.Encoding]::UTF8.GetBytes($password)
    $enc=$tdes.CreateEncryptor()
    try { [Convert]::ToBase64String($enc.TransformFinalBlock($bytes,0,$bytes.Length)) }
    finally { $enc.Dispose() }
  } finally { $md5.Dispose(); $tdes.Dispose() }
}
$configPath=Join-Path $app 'Web.config'
[xml]$template=Get-Content -Raw $configPath
$meta='metadata=res://*/Models.BusinessDataModel.csdl|res://*/Models.BusinessDataModel.ssdl|res://*/Models.BusinessDataModel.msl;provider=System.Data.SqlClient;provider connection string='
$iis=Join-Path $env:ProgramFiles 'IIS Express/iisexpress.exe'
if (-not (Test-Path $iis)) { throw 'IIS Express not installed' }
function Set-Target($fixture,$tokenId) {
  [xml]$config=$template.OuterXml
  $db="Data Source=(localdb)\InventoryQATemp;Initial Catalog=$($fixture.Db);Integrated Security=True;MultipleActiveResultSets=True;Connect Timeout=20"
  foreach ($entry in $config.SelectNodes('/configuration/connectionStrings/add')) {
    if ($entry.name -eq 'BusinessContext') { $entry.SetAttribute('connectionString',$meta+'"'+$db+'"') }
    elseif ($entry.name -eq 'DefaultConnection') { $entry.SetAttribute('connectionString',$db) }
    else { throw 'Unexpected connection string; not starting app' }
  }
  foreach ($pair in @{ 'Inventory.LicensingMode'='Required'; 'Inventory.CustomerId'=$fixture.Id; 'Inventory.LicensePublicKey'=$key }.GetEnumerator()) {
    $node=$config.CreateElement('add')
    $node.SetAttribute('key',$pair.Key); $node.SetAttribute('value',$pair.Value)
    $null=$config.configuration.appSettings.AppendChild($node)
  }
  $config.Save($configPath)
  Copy-Item -LiteralPath (Join-Path $registry.FullName ($tokenId+'.license')) -Destination $licenseFile -Force
}

$captures=Join-Path $env:GITHUB_WORKSPACE 'qa-screenshots'
New-Item -Type Directory -Force $captures | Out-Null
$captureScript=Join-Path $env:GITHUB_WORKSPACE 'tools/inventory-licensing/Capture-LicenseQA.py'
function Create-EmptyModelTables($db) {
  [xml]$model=Get-Content -Raw (Join-Path $app 'Models/BusinessDataModel.edmx')
  $schemaModel=$model.SelectSingleNode("//*[local-name()='StorageModels']/*[local-name()='Schema']")
  foreach ($es in $schemaModel.SelectNodes("./*[local-name()='EntityContainer']/*[local-name()='EntitySet']")) {
    $table=$es.GetAttribute('Table'); if (-not $table) { $table=$es.GetAttribute('Name') }
    if ($table -eq 'Employee') { continue }
    $schema=$es.GetAttribute('Schema'); if (-not $schema) { $schema='dbo' }
    if ($schema -ne 'dbo' -or $table -notmatch '^\w+$') { throw 'Unexpected model table identifier' }
    $type=$es.GetAttribute('EntityType').Split('.')[-1]
    $def=$schemaModel.SelectSingleNode("./*[local-name()='EntityType'][@Name='$type']")
    $fields=@(foreach ($field in $def.SelectNodes("./*[local-name()='Property']")) {
      $n=$field.GetAttribute('Name'); $sqlType=$field.GetAttribute('Type')
      if ($n -notmatch '^\w+$' -or $sqlType -notmatch '^\w+$') { throw 'Unexpected model column' }
      if ($sqlType -in 'decimal','numeric') {
        $prec=$field.GetAttribute('Precision'); if (-not $prec){$prec='18'}
        $scale=$field.GetAttribute('Scale'); if (-not $scale){$scale='0'}
        $sqlType+='('+$prec+','+$scale+')'
      }
      elseif ($sqlType -in 'varchar','nvarchar','char','nchar','binary','varbinary') {
        $len=$field.GetAttribute('MaxLength'); if ($len -notmatch '^(max|[1-9][0-9]*)$') { $len='50' }
        $sqlType+='('+$len+')'
      }
      "[$n] $sqlType"
    })
    SQL $db ("CREATE TABLE [dbo].[$table] ("+($fields -join ',')+")")
  }
}
  foreach ($f in $fixtures) {
    SQL master "CREATE DATABASE [$($f.Db)]"
    SQL $f.Db @'
CREATE TABLE dbo.Employee (
Id int NOT NULL PRIMARY KEY, FirstName varchar(50), LastName varchar(50), Gender varchar(50),
Login varchar(50) NOT NULL, Password varchar(50) NOT NULL, Email varchar(50),
EmployeeTypeId numeric(3,0) NOT NULL, RightId numeric(4,0), RankId tinyint, DepartmentId int NOT NULL,
Designation varchar(50), Probation tinyint, RegistrationDate datetime, Casual numeric(3,0),
Earned numeric(3,0), IsActive numeric(2,0), CreateDate datetime, UpdateDate datetime, bizId varchar(50))
'@
    Create-EmptyModelTables $f.Db
    $f.Password=[Guid]::NewGuid().ToString('N').Substring(0,20)
    SQL $f.Db 'INSERT dbo.Employee (Id, FirstName,LastName,Login,Password,EmployeeTypeId,RightId,DepartmentId,IsActive) VALUES (1,''QA'',''Admin'',@login,@encoded,1,1,1,1)' $f.Admin (Encode-QAPassword $f.Password)
  }
$f=$fixtures[0]
SQL $f.Db @'
INSERT dbo.Customer (Id,Name,Address,Balance) VALUES (1,'River Street Books','18 River Street',0)
INSERT dbo.Supplier (Id,Name,Address,Balance) VALUES (1,'Oak Paper Co','12 Park Road',0)
INSERT dbo.MyBusinessInfo (Id,BizName,BizAddress) VALUES (1,'Demo Stationery','1 Sample Street')
INSERT dbo.Department (Id,Name) VALUES (1,'Retail')
INSERT dbo.Location (Id,Name) VALUES (1,'Front counter')
INSERT dbo.Product (Id,Name,PurchasePrice,SalePrice,Stock,PerPack,totalPiece,Saleable,SupplierId,LocationId,ReOrder)
VALUES (1,'Grid notebook',10,15,10,1,10,1,1,1,2)
INSERT dbo.SO (Id,SOSerial,BillAmount,BillPaid,Discount,Balance,PrevBalance,[Date],SaleReturn,CustomerId,SaleOrderAmount,SaleReturnAmount,SaleOrderQty,SaleReturnQty,Profit,EmployeeId)
VALUES ('1',1,15,15,0,0,0,GETDATE(),0,1,15,0,1,0,5,1)
INSERT dbo.Payment (Id,SOId,PaymentMethod,PaymentAmount,ReceivedDate) VALUES (1,'1','Cash',15,GETDATE())
INSERT dbo.SOD ([Auto],SOId,SODId,ProductId,OpeningStock,Quantity,SalePrice,PurchasePrice,PerPack,IsPack,SaleType,Profit)
VALUES (1,'1',1,1,11,1,15,10,1,0,0,5)
INSERT dbo.PO (Id,POSerial,BillAmount,BillPaid,Discount,Balance,PrevBalance,[Date],PurchaseReturn,SupplierId,PurchaseOrderAmount,PurchaseReturnAmount,PurchaseOrderQty,PurchaseReturnQty,EmployeeId)
VALUES ('1',1,10,10,0,0,0,GETDATE(),0,1,10,0,1,0,1)
INSERT dbo.POD ([Auto],POId,PODId,ProductId,OpeningStock,Quantity,PurchasePrice,PerPack,IsPack,SaleType)
VALUES (1,'1',1,1,10,1,10,1,0,0)
'@
Set-Target $f $f.Id
  $process=Start-Process -FilePath $iis -ArgumentList @("/path:`"$app`"",'/port:48744','/clr:v4.0','/systray:false') -PassThru
  try {
    python tools/ui-review/check.py $f.Admin $f.Password
    if ($LASTEXITCODE) { throw 'Browser checks failed' }
    python tools/retail-review/catalog_check.py $f.Admin $f.Password
    if ($LASTEXITCODE) { throw 'Catalog integration checks failed' }
  } finally { Stop-Process -Id $process.Id -ErrorAction SilentlyContinue }
