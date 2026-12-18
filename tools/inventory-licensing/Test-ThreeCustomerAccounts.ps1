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
 @{ Id='qa-license-01'; Months=1; Admin='qa-admin-01'; Db='InventoryLicenseQA01' },
 @{ Id='qa-license-02'; Months=2; Admin='qa-admin-02'; Db='InventoryLicenseQA02' },
 @{ Id='qa-license-03'; Months=3; Admin='qa-admin-03'; Db='InventoryLicenseQA03' }
)
$start = [DateTimeOffset]::UtcNow.AddMinutes(-5)
$start = [DateTimeOffset]::FromUnixTimeSeconds($start.ToUnixTimeSeconds())
$stamp = $start.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")
foreach ($f in $fixtures) {
  & $issuer -PrivateKeyPath $private -CustomerId $f.Id -Months $f.Months -StartUtc $stamp -OutFile (Join-Path $registry.FullName ($f.Id + '.license'))
}
Add-Type -Path @((Join-Path $app 'CustomClasses/license.cs'),(Join-Path $app 'CustomClasses/SubscriptionRegistry.cs')) -ReferencedAssemblies @('System.dll','System.Xml.dll','System.Core.dll')
$result = [MYBUSINESS.CustomClasses.SubscriptionRegistry]::Load($registry.FullName,$key,[DateTimeOffset]::UtcNow)
if ($result.ActiveCount -ne 3 -or $result.Terms.Count -ne 3 -or $result.SkippedCount -ne 0) { throw 'Owner registry did not count three valid active customers' }
foreach ($f in $fixtures) {
  $term = @($result.Terms | Where-Object CustomerId -ceq $f.Id)
  if ($term.Count -ne 1 -or $term[0].ExpiresUtc -ne $start.AddMonths($f.Months)) { throw 'Wrong customer expiry' }
  Write-Output ("Owner registry PASS: {0} ({1} month term)" -f $f.Id,$f.Months)
}
$process = $null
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
  $conn = [System.Data.SqlClient.SqlConnection]::new("Data Source=(localdb)\InventoryQATemp;Initial Catalog=$db;Integrated Security=True;Connect Timeout=20")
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
$testpy=Join-Path $env:RUNNER_TEMP 'license-admin-smoke.py'
@'
import sys, re, time, urllib.request as req, urllib.parse as url
import urllib.error as err
from http.cookiejar import CookieJar
class NoRedirect(req.HTTPRedirectHandler):
    def redirect_request(self,*args,**kw): return None
client = req.build_opener(NoRedirect(),req.HTTPCookieProcessor(CookieJar()))
other = req.build_opener(NoRedirect(),req.HTTPCookieProcessor(CookieJar()))
base='http://localhost:48744'
def request(path,data=None,op=client):
    try:
        with op.open(base+path, data=url.urlencode(data).encode() if data else None, timeout=15) as r:
            return r.status,r.headers,r.read().decode('utf-8','replace')
    except err.HTTPError as r:
        return r.code,r.headers,r.read().decode('utf-8','replace')
def check(ok,what,code):
    if not ok: raise SystemExit(f'{what}: HTTP {code}')
login='/UserManagement/Login'
for _ in range(30):
    try:
        code,headers,body=request(login)
        break
    except (err.URLError,TimeoutError):
        time.sleep(1)
else:
    raise SystemExit('IIS Express did not become ready')
mode=sys.argv[1]
if mode=='deny':
    check(code==403 and 'check or renew your subscription' in body,'wrong tenant token should block sign-in',code)
    print('Admin guard PASS: mismatched customer license blocked with HTTP 403')
    raise SystemExit(0)
check(code==200,'licensed sign-in page',code)
def token(body):
    tag=re.search(r'<input\b[^>]*name="__RequestVerificationToken"[^>]*>',body,re.I)
    if not tag: raise SystemExit('No sign-in anti-forgery field')
    return re.search(r'value="([^"]+)"',tag[0])[1]
code,headers,body=request(login,{'Login':sys.argv[2],'Password':sys.argv[3],'__RequestVerificationToken':token(body)})
check(code==302 and url.urlsplit(headers.get('Location','')).path.lower() in ('/','/home','/home/index'),'own QA admin sign-in should redirect to Home',code)
code,_,_=request('/SubscriptionAdmin')
check(code==404,'customer admin must not get owner portal',code)
code,_,body=request(login,op=other)
check(code==200,'other session sign-in page',code)
code,_,body=request(login,{'Login':sys.argv[4],'Password':sys.argv[5],'__RequestVerificationToken':token(body)},op=other)
check(code==200 and 'Invalid login or password.' in body,'different customer admin must not authenticate',code)
print('Admin login PASS: own account accepted; other customer account and owner portal denied')
'@ | Set-Content -Encoding UTF8 $testpy
$configPath=Join-Path $app 'Web.config'
[xml]$template=Get-Content -Raw $configPath
$meta='metadata=res://*/Models.BusinessDataModel.csdl|res://*/Models.BusinessDataModel.ssdl|res://*/Models.BusinessDataModel.msl;provider=System.Data.SqlClient;provider connection string='
$iis=Join-Path $env:ProgramFiles 'IIS Express/iisexpress.exe'
if (-not (Test-Path $iis)) { throw 'IIS Express not installed' }
function Set-Target($fixture,$tokenId) {
  [xml]$config=$template.OuterXml
  $db="Data Source=(localdb)\InventoryQATemp;Initial Catalog=$($fixture.Db);Integrated Security=True;Connect Timeout=20"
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
function Screenshot($mode,$name,$pass,$file) {
  python $captureScript $mode $name $pass (Join-Path $captures $file)
  if ($LASTEXITCODE -ne 0) { throw "Screenshot verification failed: $file" }
}
function Write-LabConfig($fixture) {
  [xml]$config=$template.OuterXml
  $db="Data Source=(localdb)\InventoryQATemp;Initial Catalog=$($fixture.Db);Integrated Security=True;Connect Timeout=20"
  foreach ($entry in $config.SelectNodes('/configuration/connectionStrings/add')) {
    if ($entry.name -eq 'BusinessContext') { $entry.SetAttribute('connectionString',$meta+'"'+$db+'"') }
    elseif ($entry.name -eq 'DefaultConnection') { $entry.SetAttribute('connectionString',$db) }
    else { throw 'Unexpected connection string; not starting app' }
  }
  $config.Save($configPath)
}
function Owner-Screenshot {
  Write-LabConfig $fixtures[0]
  $ownerPass=[Guid]::NewGuid().ToString('N')
  $salt=[byte[]]::new(32)
  $rng=[Security.Cryptography.RandomNumberGenerator]::Create()
  try { $rng.GetBytes($salt) } finally { $rng.Dispose() }
  $kdf=[Security.Cryptography.Rfc2898DeriveBytes]::new([Text.Encoding]::UTF8.GetBytes($ownerPass),$salt,600000,[Security.Cryptography.HashAlgorithmName]::SHA256)
  try { $hash=$kdf.GetBytes(32) } finally { $kdf.Dispose() }
  @{ Enabled=$true; Username='qa.owner'; Salt=[Convert]::ToBase64String($salt); PasswordHash=[Convert]::ToBase64String($hash); RegistryPublicKey=$key } | ConvertTo-Json -Compress | Set-Content -Encoding UTF8 -LiteralPath $ownerConfig
  $registryTarget=Join-Path $appData 'InventorySubscriptions'
  New-Item -Type Directory -Force $registryTarget | Out-Null
  Copy-Item (Join-Path $registry.FullName '*.license') $registryTarget
  $documents=[Environment]::GetFolderPath('MyDocuments')
  $root=Split-Path $iis
  $candidate=@((Join-Path $documents 'IISExpress/config/applicationhost.config'),(Join-Path $root 'AppServer/applicationhost.config')) | Where-Object { Test-Path $_ } | Select-Object -First 1
  if (-not $candidate) { throw 'IIS Express apphost template missing' }
  [xml]$server=Get-Content -Raw $candidate
  $sites=$server.SelectSingleNode('/configuration/system.applicationHost/sites')
  if (-not $sites) { throw 'IIS Express sites section missing' }
  foreach ($prev in @($sites.SelectNodes('site'))) { $null=$sites.RemoveChild($prev) }
  $site=$server.CreateElement('site'); $site.SetAttribute('name','InventoryQA'); $site.SetAttribute('id','31')
  $ap=$server.CreateElement('application'); $ap.SetAttribute('path','/'); $null=$site.AppendChild($ap)
  $vdir=$server.CreateElement('virtualDirectory'); $vdir.SetAttribute('path','/'); $vdir.SetAttribute('physicalPath',$app); $null=$ap.AppendChild($vdir)
  $bindings=$server.CreateElement('bindings'); $null=$site.AppendChild($bindings)
  $binding=$server.CreateElement('binding'); $binding.SetAttribute('protocol','https'); $binding.SetAttribute('bindingInformation','*:44300:localhost'); $null=$bindings.AppendChild($binding)
  $null=$sites.AppendChild($site)
  $hostFile=Join-Path $env:RUNNER_TEMP 'inventory-qa-host.config'
  $server.Save($hostFile)
  $cert=$null; $installed=$false; $ownerProcess=$null
  try {
    $oldBinding=(& netsh http show sslcert ipport=0.0.0.0:44300 | Out-String)
    if ($oldBinding -notmatch '(?i)Certificate Hash\s*:') {
      $cert=New-SelfSignedCertificate -DnsName localhost -CertStoreLocation Cert:\LocalMachine\My
      & netsh http add sslcert ipport=0.0.0.0:44300 "certhash=$($cert.Thumbprint)" 'appid={ec9361a2-9a8a-45db-b193-40f272b3046e}' certstorename=MY | Out-Null
      if ($LASTEXITCODE -ne 0) { throw 'Could not bind localhost QA certificate' }
      $installed=$true
    }
    $ownerProcess=Start-Process -FilePath $iis -ArgumentList @("/config:`"$hostFile`"",'/site:InventoryQA','/systray:false') -PassThru
    Screenshot 'owner' 'qa.owner' $ownerPass '01-owner-three-active.png'
  } finally {
    if ($ownerProcess -and -not $ownerProcess.HasExited) { Stop-Process -Id $ownerProcess.Id -Force; $ownerProcess.WaitForExit() }
    if ($installed) { & netsh http delete sslcert ipport=0.0.0.0:44300 | Out-Null }
    if ($cert) { Remove-Item ("Cert:\LocalMachine\My\"+$cert.Thumbprint) -ErrorAction SilentlyContinue }
    Remove-Item $ownerConfig,$registryTarget -Recurse -Force -ErrorAction SilentlyContinue
  }
}
function Create-EmptyModelTables($db) {
  [xml]$model=Get-Content -Raw (Join-Path $app 'Models/BusinessDataModel.edmx')
  $store=$model.SelectSingleNode("//*[local-name()='StorageModels']/*[local-name()='Schema']")
  foreach ($es in $store.SelectNodes("./*[local-name()='EntityContainer']/*[local-name()='EntitySet']")) {
    $table=$es.GetAttribute('Table'); if (-not $table) { $table=$es.Name }
    if ($table -eq 'Employee') { continue }
    $schema=$es.GetAttribute('Schema'); if (-not $schema) { $schema='dbo' }
    if ($schema -ne 'dbo' -or $table -notmatch '^\w+
  $process=Start-Process -FilePath $iis -ArgumentList @("/path:`"$app`"",'/port:48744','/clr:v4.0','/systray:false') -PassThru
  try {
    if ($mode -eq 'allow') { python $testpy $mode $fixture.Admin $fixture.Password $other.Admin $other.Password }
    else { python $testpy $mode }
    if ($LASTEXITCODE -ne 0) { throw "QA HTTP test failed for $($fixture.Id)" }
    if ($mode -eq 'allow') { Screenshot 'admin' $fixture.Admin $fixture.Password ($fixture.Id+'-admin.png') }
    elseif ($fixture.Id -eq 'qa-license-01') { Screenshot 'deny' 'unused' 'unused' '05-mismatched-license-blocked.png' }
  } finally {
    if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force; $process.WaitForExit() }
  }
}
try {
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
  try { Owner-Screenshot } catch { Write-Warning ("Owner screenshot unavailable: "+$_.Exception.Message) }
  for ($i=0; $i -lt $fixtures.Count; $i++) {
    $f=$fixtures[$i]; $other=$fixtures[($i+1)%$fixtures.Count]
    Set-Target $f $f.Id
    Invoke-LocalTest 'allow' $f $other
    Set-Target $f $other.Id
    Invoke-LocalTest 'deny' $f $other
    Write-Output ("End-to-end admin checks passed for {0}" -f $f.Id)
  }
} finally {
  & $sqlExe stop InventoryQATemp -k | Out-Null
  & $sqlExe delete InventoryQATemp | Out-Null
  Remove-Item $app,$private,$public,$registry.FullName,$testpy -Recurse -Force -ErrorAction SilentlyContinue
}
) { throw 'Unexpected model table identifier' }
    $type=$es.EntityType.Split('.')[-1]
    $def=$store.SelectSingleNode("./*[local-name()='EntityType'][@Name='$type']")
    $fields=@(foreach ($field in $def.SelectNodes("./*[local-name()='Property']")) {
      $n=$field.Name; $sqlType=$field.Type
      if ($n -notmatch '^\w+
  $process=Start-Process -FilePath $iis -ArgumentList @("/path:`"$app`"",'/port:48744','/clr:v4.0','/systray:false') -PassThru
  try {
    if ($mode -eq 'allow') { python $testpy $mode $fixture.Admin $fixture.Password $other.Admin $other.Password }
    else { python $testpy $mode }
    if ($LASTEXITCODE -ne 0) { throw "QA HTTP test failed for $($fixture.Id)" }
  } finally {
    if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force; $process.WaitForExit() }
  }
}
try {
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
    $f.Password=[Guid]::NewGuid().ToString('N').Substring(0,20)
    SQL $f.Db 'INSERT dbo.Employee (Id, FirstName,LastName,Login,Password,EmployeeTypeId,RightId,DepartmentId,IsActive) VALUES (1,''QA'',''Admin'',@login,@encoded,1,1,1,1)' $f.Admin (Encode-QAPassword $f.Password)
  }
  for ($i=0; $i -lt $fixtures.Count; $i++) {
    $f=$fixtures[$i]; $other=$fixtures[($i+1)%$fixtures.Count]
    Set-Target $f $f.Id
    Invoke-LocalTest 'allow' $f $other
    Set-Target $f $other.Id
    Invoke-LocalTest 'deny' $f $other
    Write-Output ("End-to-end admin checks passed for {0}" -f $f.Id)
  }
} finally {
  & $sqlExe stop InventoryQATemp -k | Out-Null
  & $sqlExe delete InventoryQATemp | Out-Null
  Remove-Item $app,$private,$public,$registry.FullName,$testpy -Recurse -Force -ErrorAction SilentlyContinue
}
 -or $sqlType -notmatch '^\w+
  $process=Start-Process -FilePath $iis -ArgumentList @("/path:`"$app`"",'/port:48744','/clr:v4.0','/systray:false') -PassThru
  try {
    if ($mode -eq 'allow') { python $testpy $mode $fixture.Admin $fixture.Password $other.Admin $other.Password }
    else { python $testpy $mode }
    if ($LASTEXITCODE -ne 0) { throw "QA HTTP test failed for $($fixture.Id)" }
  } finally {
    if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force; $process.WaitForExit() }
  }
}
try {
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
    $f.Password=[Guid]::NewGuid().ToString('N').Substring(0,20)
    SQL $f.Db 'INSERT dbo.Employee (Id, FirstName,LastName,Login,Password,EmployeeTypeId,RightId,DepartmentId,IsActive) VALUES (1,''QA'',''Admin'',@login,@encoded,1,1,1,1)' $f.Admin (Encode-QAPassword $f.Password)
  }
  for ($i=0; $i -lt $fixtures.Count; $i++) {
    $f=$fixtures[$i]; $other=$fixtures[($i+1)%$fixtures.Count]
    Set-Target $f $f.Id
    Invoke-LocalTest 'allow' $f $other
    Set-Target $f $other.Id
    Invoke-LocalTest 'deny' $f $other
    Write-Output ("End-to-end admin checks passed for {0}" -f $f.Id)
  }
} finally {
  & $sqlExe stop InventoryQATemp -k | Out-Null
  & $sqlExe delete InventoryQATemp | Out-Null
  Remove-Item $app,$private,$public,$registry.FullName,$testpy -Recurse -Force -ErrorAction SilentlyContinue
}
) { throw 'Unexpected model column' }
      if ($sqlType -in 'decimal','numeric') { $prec=$field.GetAttribute('Precision'); if (-not $prec){$prec='18'}; $scale=$field.GetAttribute('Scale'); if (-not $scale){$scale='0'}; $sqlType+='('+$prec+','+$scale+')' }
      elseif ($sqlType -in 'varchar','nvarchar','char','nchar','binary','varbinary') {
        $len=$field.GetAttribute('MaxLength'); if ($len -notmatch '^(max|[1-9][0-9]*)
  $process=Start-Process -FilePath $iis -ArgumentList @("/path:`"$app`"",'/port:48744','/clr:v4.0','/systray:false') -PassThru
  try {
    if ($mode -eq 'allow') { python $testpy $mode $fixture.Admin $fixture.Password $other.Admin $other.Password }
    else { python $testpy $mode }
    if ($LASTEXITCODE -ne 0) { throw "QA HTTP test failed for $($fixture.Id)" }
  } finally {
    if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force; $process.WaitForExit() }
  }
}
try {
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
    $f.Password=[Guid]::NewGuid().ToString('N').Substring(0,20)
    SQL $f.Db 'INSERT dbo.Employee (Id, FirstName,LastName,Login,Password,EmployeeTypeId,RightId,DepartmentId,IsActive) VALUES (1,''QA'',''Admin'',@login,@encoded,1,1,1,1)' $f.Admin (Encode-QAPassword $f.Password)
  }
  for ($i=0; $i -lt $fixtures.Count; $i++) {
    $f=$fixtures[$i]; $other=$fixtures[($i+1)%$fixtures.Count]
    Set-Target $f $f.Id
    Invoke-LocalTest 'allow' $f $other
    Set-Target $f $other.Id
    Invoke-LocalTest 'deny' $f $other
    Write-Output ("End-to-end admin checks passed for {0}" -f $f.Id)
  }
} finally {
  & $sqlExe stop InventoryQATemp -k | Out-Null
  & $sqlExe delete InventoryQATemp | Out-Null
  Remove-Item $app,$private,$public,$registry.FullName,$testpy -Recurse -Force -ErrorAction SilentlyContinue
}
) { $len='50' }
        $sqlType+='('+$len+')'
      }
      "[$n] $sqlType"
    })
    SQL $db ("CREATE TABLE [dbo].[$table] ("+($fields -join ',')+")")
  }
}

function Invoke-LocalTest($mode,$fixture,$other) {
  $process=Start-Process -FilePath $iis -ArgumentList @("/path:`"$app`"",'/port:48744','/clr:v4.0','/systray:false') -PassThru
  try {
    if ($mode -eq 'allow') { python $testpy $mode $fixture.Admin $fixture.Password $other.Admin $other.Password }
    else { python $testpy $mode }
    if ($LASTEXITCODE -ne 0) { throw "QA HTTP test failed for $($fixture.Id)" }
  } finally {
    if (-not $process.HasExited) { Stop-Process -Id $process.Id -Force; $process.WaitForExit() }
  }
}
try {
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
    $f.Password=[Guid]::NewGuid().ToString('N').Substring(0,20)
    SQL $f.Db 'INSERT dbo.Employee (Id, FirstName,LastName,Login,Password,EmployeeTypeId,RightId,DepartmentId,IsActive) VALUES (1,''QA'',''Admin'',@login,@encoded,1,1,1,1)' $f.Admin (Encode-QAPassword $f.Password)
  }
  for ($i=0; $i -lt $fixtures.Count; $i++) {
    $f=$fixtures[$i]; $other=$fixtures[($i+1)%$fixtures.Count]
    Set-Target $f $f.Id
    Invoke-LocalTest 'allow' $f $other
    Set-Target $f $other.Id
    Invoke-LocalTest 'deny' $f $other
    Write-Output ("End-to-end admin checks passed for {0}" -f $f.Id)
  }
} finally {
  & $sqlExe stop InventoryQATemp -k | Out-Null
  & $sqlExe delete InventoryQATemp | Out-Null
  Remove-Item $app,$private,$public,$registry.FullName,$testpy -Recurse -Force -ErrorAction SilentlyContinue
}
