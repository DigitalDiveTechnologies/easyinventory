$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Data
$project = @(Get-ChildItem X:\ -Recurse -File -Filter MYBUSINESS.csproj)
if ($project.Count -ne 1) { throw 'Expected exactly one Inventory web application' }
$source = $project[0].Directory.FullName
$app = Join-Path $env:RUNNER_TEMP 'inventory-license-qa-web'
New-Item -ItemType Directory -Force $app | Out-Null
Get-ChildItem -LiteralPath $source -Force | Where-Object { $_.Name -ne 'App_Data' } |
    Copy-Item -Destination $app -Recurse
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
$process = $null
$compiler=Join-Path ([Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()) 'csc.exe'
$worker=Join-Path $env:RUNNER_TEMP 'NoticeCheck.exe'
& $compiler /nologo /target:exe /r:System.Configuration.dll /main:DispatchTests "/out:$worker" (Join-Path $PSScriptRoot 'Dispatch.cs') (Join-Path $PSScriptRoot 'DispatchTests.cs')
if ($LASTEXITCODE) { throw 'Notice QA compile failed' }

$sqlTool = Get-Command SqlLocalDB.exe -ErrorAction SilentlyContinue
if (-not $sqlTool) {
  $sqlTool = Get-ChildItem (Join-Path $env:ProgramFiles "Microsoft SQL Server") -Recurse -File -Filter SqlLocalDB.exe -ErrorAction SilentlyContinue | Select-Object -First 1
}
if (-not $sqlTool) { throw 'SQL Server LocalDB CLI not installed' }
$sqlExe = if ($sqlTool.Source) { $sqlTool.Source } else { $sqlTool.FullName }
$localReady = $false
for ($attempt = 1; $attempt -le 4; $attempt++) {
  & $sqlExe create InventoryQATemp | Out-Host
  & $sqlExe start InventoryQATemp | Out-Host
  $info = & $sqlExe info InventoryQATemp | Out-String
  if ($info -match 'State:\s+Running') { $localReady = $true; break }
  Start-Sleep -Seconds (3 * $attempt)
}
if (-not $localReady) { throw 'Cannot start isolated LocalDB instance' }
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
    if ($query.StartsWith("SELECT")) { return $cmd.ExecuteScalar() }
    $null=$cmd.ExecuteNonQuery()
  } finally { $conn.Dispose() }
}
$configPath=Join-Path $app 'Web.config'
[xml]$template=Get-Content -Raw $configPath
$meta='metadata=res://*/Models.BusinessDataModel.csdl|res://*/Models.BusinessDataModel.ssdl|res://*/Models.BusinessDataModel.msl;provider=System.Data.SqlClient;provider connection string='
$iis=Join-Path $env:ProgramFiles 'IIS Express/iisexpress.exe'
if (-not (Test-Path $iis)) { throw 'IIS Express not installed' }
$captures=Join-Path $env:GITHUB_WORKSPACE 'qa-screenshots'
New-Item -Type Directory -Force $captures | Out-Null
$captureScript=Join-Path $PSScriptRoot 'Browser.py'
$env:PYTHONPATH=Join-Path $env:GITHUB_WORKSPACE 'tools/inventory-licensing'
function Write-LabConfig($fixture) {
  [xml]$config=$template.OuterXml
  $db="Data Source=(localdb)\InventoryQATemp;Initial Catalog=$($fixture.Db);Integrated Security=True;MultipleActiveResultSets=True;Connect Timeout=20"
  foreach ($entry in $config.SelectNodes('/configuration/connectionStrings/add')) {
    if ($entry.name -eq 'BusinessContext') { $entry.SetAttribute('connectionString',$meta+'"'+$db+'"') }
    elseif ($entry.name -eq 'DefaultConnection') { $entry.SetAttribute('connectionString',$db) }
    else { throw 'Unexpected connection string; not starting app' }
  }
  $config.Save($configPath)
}
function Owner-Screenshot($managed=$false,$invalid='') {
  Write-LabConfig $fixtures[0]
  $ownerPass=[Guid]::NewGuid().ToString('N')
  $salt=[byte[]]::new(32)
  $rng=[Security.Cryptography.RandomNumberGenerator]::Create()
  try { $rng.GetBytes($salt) } finally { $rng.Dispose() }
  $kdf=[Security.Cryptography.Rfc2898DeriveBytes]::new([Text.Encoding]::UTF8.GetBytes($ownerPass),$salt,600000,[Security.Cryptography.HashAlgorithmName]::SHA256)
  try { $hash=$kdf.GetBytes(32) } finally { $kdf.Dispose() }
  @{ Enabled=$true; Username='qa.owner'; Salt=[Convert]::ToBase64String($salt); PasswordHash=[Convert]::ToBase64String($hash); RegistryPublicKey='unused-in-empty-registry' } | ConvertTo-Json -Compress | Set-Content -Encoding UTF8 -LiteralPath $ownerConfig
  $registryTarget=Join-Path $appData 'InventorySubscriptions'
  New-Item -Type Directory -Force $registryTarget | Out-Null
  $env:QA_CONFIG=$ownerConfig
  if ($managed) {
    [xml]$cfg=Get-Content -Raw $configPath
    $connections=$cfg.SelectSingleNode("/configuration/connectionStrings")
    $connections.RemoveAll()
    foreach ($f in $fixtures[0..1]) {
      $db="Data Source=(localdb)\InventoryQATemp;Initial Catalog=$($f.Db);Integrated Security=True;MultipleActiveResultSets=True;Connect Timeout=20"
      $node=$cfg.CreateElement('add')
      $node.SetAttribute('name','Inventory.'+$f.Id)
      $node.SetAttribute('providerName','System.Data.EntityClient')
      $node.SetAttribute('connectionString',$meta+'"'+$db+'"')
      $null=$connections.AppendChild($node)
      $node=$cfg.CreateElement('add')
      $node.SetAttribute('key','Inventory.Users.'+$f.Id)
      $node.SetAttribute('value',$f.Admin)
      $null=$cfg.configuration.appSettings.AppendChild($node)
      $guid=SQL $f.Db "SELECT service_broker_guid FROM sys.databases WHERE database_id=DB_ID()"
      $node=$cfg.CreateElement('add')
      $node.SetAttribute('key','Inventory.Enrollment.'+$f.Id)
      $node.SetAttribute('value',$guid.ToString()) # the marker belongs to this catalog only
      $null=$cfg.configuration.appSettings.AppendChild($node)
    }
    $node=$cfg.CreateElement('add')
    $node.SetAttribute('key','Inventory.LicensingMode')
    $node.SetAttribute('value','Managed')
    $null=$cfg.configuration.appSettings.AppendChild($node)
    if ($invalid -eq 'duplicate') {
      $cfg.SelectSingleNode("//appSettings/add[@key='Inventory.Users.qa-license-02']").SetAttribute('value',$fixtures[0].Admin.ToUpperInvariant())
    } elseif ($invalid -eq 'mismatch') {
      $wrong=SQL $fixtures[2].Db "SELECT service_broker_guid FROM sys.databases WHERE database_id=DB_ID()"
      $cfg.SelectSingleNode("//appSettings/add[@key='Inventory.Enrollment.qa-license-02']").SetAttribute('value',$wrong.ToString())
    }
    $env:QA_INVALID=$invalid
    if (!$invalid) {
      $factor=New-Object byte[] 20
      [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($factor)
      $env:QA_FACTOR=[Convert]::ToBase64String($factor)
      $node=$cfg.CreateElement('add')
      $node.SetAttribute('key','Inventory.OwnerTotp')
      $node.SetAttribute('value',$env:QA_FACTOR)
      $null=$cfg.configuration.appSettings.AppendChild($node)
      [IO.File]::WriteAllBytes((Join-Path $appData 'InventoryOwner.counter'),(New-Object byte[] 8))
    }
    if ($invalid -eq 'provision') {
      $node=$cfg.CreateElement('add')
      $node.SetAttribute('name','InventoryControl')
      $node.SetAttribute('connectionString','Data Source=(localdb)\InventoryQATemp;Initial Catalog=InventoryControlQA;Integrated Security=True')
      $null=$connections.AppendChild($node)
      foreach ($pair in @{'Inventory.Provisioning'='Enabled';'Inventory.ProvisioningServer'='(localdb)\InventoryQATemp'}.GetEnumerator()) {
        $node=$cfg.CreateElement('add')
        $node.SetAttribute('key',$pair.Key)
        $node.SetAttribute('value',$pair.Value)
        $null=$cfg.configuration.appSettings.AppendChild($node)
      }
    }
    $cfg.Save($configPath)
    New-Item -Type Directory -Force (Join-Path $appData 'ManagedInventory') | Out-Null
    $env:QA_A=$fixtures[0].Password
    $env:QA_B=$fixtures[1].Password
  }
  $documents=[Environment]::GetFolderPath('MyDocuments')
  $root=Split-Path $iis
  $candidate=@((Join-Path $documents 'IISExpress/config/applicationhost.config'),(Join-Path $root 'AppServer/applicationhost.config')) | Where-Object { Test-Path $_ } | Select-Object -First 1
  if (-not $candidate) { throw 'IIS Express apphost template missing' }
  [xml]$server=Get-Content -Raw $candidate
  $pools=$server.SelectSingleNode('/configuration/system.applicationHost/applicationPools')
  $pool=$server.CreateElement('add')
  $pool.SetAttribute('name','InventoryQAPool'); $pool.SetAttribute('managedRuntimeVersion','v4.0'); $pool.SetAttribute('managedPipelineMode','Integrated')
  $null=$pools.AppendChild($pool)
  $sites=$server.SelectSingleNode('/configuration/system.applicationHost/sites')
  if (-not $sites) { throw 'IIS Express sites section missing' }
  foreach ($prev in @($sites.SelectNodes('site'))) { $null=$sites.RemoveChild($prev) }
  $site=$server.CreateElement('site'); $site.SetAttribute('name','InventoryQA'); $site.SetAttribute('id','31')
  $ap=$server.CreateElement('application'); $ap.SetAttribute('path','/'); $ap.SetAttribute('applicationPool','InventoryQAPool'); $null=$site.AppendChild($ap)
  $vdir=$server.CreateElement('virtualDirectory'); $vdir.SetAttribute('path','/'); $vdir.SetAttribute('physicalPath',$app); $null=$ap.AppendChild($vdir)
  $bindings=$server.CreateElement('bindings'); $null=$site.AppendChild($bindings)
  $binding=$server.CreateElement('binding'); $binding.SetAttribute('protocol','https'); $binding.SetAttribute('bindingInformation','127.0.0.1:49391:127.0.0.1'); $null=$bindings.AppendChild($binding)
  $null=$sites.AppendChild($site)
  $hostFile=Join-Path $env:RUNNER_TEMP 'inventory-qa-host.config'
  $server.Save($hostFile)
  $cert=$null; $installed=$false; $ownerProcess=$null
  try {
    # The hosted IIS Express binding is orphaned on some images (HTTP.sys 1312).
    # Reuse the Go distribution's public loopback TEST fixture only on a disposable runner.
    # No certificates or keys are minted. Never add it to a trust store.
    if ($env:GITHUB_ACTIONS -ne 'true' -or $env:QA_HOST -ne 'github-hosted') {
        throw 'This harness is only for disposable GitHub-hosted runners.'
    }
    $fixtureDir=Join-Path $env:RUNNER_TEMP 'loopback-fixture'
    New-Item -ItemType Directory -Force $fixtureDir | Out-Null
    $goRoot=go env GOROOT
    $testSource=Join-Path $goRoot 'src/net/http/internal/testcert/testcert.go'
    if (!(Test-Path $testSource)) { throw 'Go HTTP loopback fixture missing' }
    $goCode=(Get-Content -Raw $testSource).Replace('package testcert','package main')
    [IO.File]::WriteAllText((Join-Path $fixtureDir 'fixture.go'),$goCode)
    $main=@'
package main
import ("crypto/tls"; "os"; "os/exec")
func main() {
    if _, err := tls.X509KeyPair(LocalhostCert, LocalhostKey); err != nil { panic("invalid Go test fixture") }
    pem, cert := os.Args[1] + ".pem", os.Args[1] + ".crt"
    if os.WriteFile(pem, LocalhostKey, 0600) != nil { panic("fixture staging") }
    defer os.Remove(pem)
    if os.WriteFile(cert, LocalhostCert, 0600) != nil { panic("certificate staging") }
    defer os.Remove(cert)
    cmd := exec.Command(os.Args[2], "pkcs12", "-export", "-inkey", pem, "-in", cert, "-out", os.Args[1], "-passout", "pass:")
    cmd.Stderr = os.Stderr
    if err := cmd.Run(); err != nil { panic(err) }
}
'@
    [IO.File]::WriteAllText((Join-Path $fixtureDir 'convert.go'),$main)
    $bundle=Join-Path $fixtureDir 'loopback.pfx'
    & go run (Join-Path $fixtureDir 'fixture.go') (Join-Path $fixtureDir 'convert.go') $bundle (Get-Command openssl.exe).Source
    if ($LASTEXITCODE) { throw 'Unable to load public test fixture' }
    $cert=Import-PfxCertificate -FilePath $bundle -CertStoreLocation Cert:\LocalMachine\My
    Remove-Item $fixtureDir -Recurse -Force
    & netsh http add sslcert ipport=127.0.0.1:49391 "certhash=$($cert.Thumbprint)" 'appid={ec9361a2-9a8a-45db-b193-40f272b3046e}' certstorename=MY | Out-Null
    if ($LASTEXITCODE) { throw 'Could not bind the loopback test fixture' }
    $installed=$true
    $serverStdOut=Join-Path $env:RUNNER_TEMP 'owner-iis-output.txt'
    $serverStdErr=Join-Path $env:RUNNER_TEMP 'owner-iis-error.txt'
    $ownerProcess=Start-Process -FilePath $iis -ArgumentList @("/config:`"$hostFile`"",'/siteid:31','/systray:false','/trace:error') -PassThru -RedirectStandardOutput $serverStdOut -RedirectStandardError $serverStdErr
    $env:QA_OWNER=$ownerPass
    if (!$managed) { $env:QA_INVALID='' }
    $mode=if ($managed) {'managed'} else {'owner'}
    python $captureScript $mode (Join-Path $captures ($mode+'.png'))
    if ($LASTEXITCODE) {
      Get-Content $serverStdOut,$serverStdErr -Tail 10 | Where-Object { $_ -match 'HTTP status|Failed to register|Successfully registered|IIS Express is running' }
      throw 'Browser checks failed'
    }
  } finally {
    if ($ownerProcess -and -not $ownerProcess.HasExited) { Stop-Process -Id $ownerProcess.Id -Force; $ownerProcess.WaitForExit() }
    if ($installed) { & netsh http delete sslcert ipport=127.0.0.1:49391 | Out-Null }
    if ($cert) { Remove-Item ("Cert:\LocalMachine\My\"+$cert.Thumbprint) -DeleteKey -ErrorAction SilentlyContinue }
    Remove-Item $ownerConfig,$registryTarget -Recurse -Force -ErrorAction SilentlyContinue
  }
}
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
try {
  python (Join-Path $PSScriptRoot 'provision_test.py')
  if ($LASTEXITCODE) { throw 'Fresh database preflight failed' }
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
    # Per-tenant synthetic catalog row. Same product key, different name and stock.
    SQL $f.Db "INSERT dbo.Supplier (Id,Name,Balance) VALUES (91,'QA Mobile Supplier',0)"
    $qaStock=if ($f.Id -eq 'qa-license-01') { 17 } else { 29 }
    SQL $f.Db "INSERT dbo.Product (Id,Name,PurchasePrice,SalePrice,Stock,PerPack,totalPiece,Saleable,SupplierId,BarCode,ReOrder) VALUES (91,'QA Mobile $($f.Id)',2,4,$qaStock,1,0,1,91,'QA-MOBILE',3)"
    $f.Password=[Guid]::NewGuid().ToString('N').Substring(0,20)
    SQL $f.Db ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Enrollment.sql')))
    SQL $f.Db "INSERT dbo.InventoryEnrollment (Slot,TenantId,AdminLogin,AdminType,AdminRight,DepartmentId) VALUES (1,'$($f.Id)','$($f.Admin)',1,1,1)"
  }
  # Nontransactional sequence injects exactly one failure after the Employee insert.
  SQL $fixtures[0].Db "CREATE TRIGGER dbo.QAExpire ON dbo.InventoryInvite AFTER INSERT AS BEGIN SET NOCOUNT ON; UPDATE dbo.InventoryInvite SET Deadline=DATEADD(minute,-1,SYSUTCDATETIME()) WHERE State='Pending' AND (SELECT COUNT(*) FROM dbo.InventoryInvite)=1; END"
  SQL $fixtures[0].Db 'CREATE SEQUENCE dbo.QAFailure AS int START WITH 1 INCREMENT BY 1'
  SQL $fixtures[0].Db "CREATE TRIGGER dbo.QARollback ON dbo.InventoryEnrollment AFTER UPDATE AS BEGIN SET NOCOUNT ON; DECLARE @n int = NEXT VALUE FOR dbo.QAFailure; IF @n=1 THROW 51000,'QA rollback',1; END"
  # Publish the same project once to one temporary directory for both managed entry points.
  $published=Join-Path $env:RUNNER_TEMP 'managed-published'
  # Mirror deploy-inventory.yml's filesystem publish, without any deployment access.
  $publishUrl=$published+'\'
$dropMissing = Join-Path $env:RUNNER_TEMP 'DropMissingPublishFiles.targets'
@'
<Project xmlns="http://schemas.microsoft.com/developer/msbuild/2003">
  <Target Name="DropMissingPublishFiles" BeforeTargets="BeforeBuild">
    <ItemGroup>
      <_MissingContent Include="@(Content)" Condition="!Exists('%(FullPath)')" />
      <_MissingNone Include="@(None)" Condition="!Exists('%(FullPath)')" />
      <Content Remove="@(_MissingContent)" />
      <None Remove="@(_MissingNone)" />
    </ItemGroup>
    <Message Importance="high" Text="Skipped Content and None items that are not on disk, then published the files that exist." />
  </Target>
</Project>
'@ | Set-Content -LiteralPath $dropMissing -Encoding UTF8

msbuild $project[0].FullName `
  /m `
  /t:Rebuild `
  /p:Configuration=Release `
  /p:Platform=AnyCPU `
  /p:DeployOnBuild=true `
  /p:PublishProfile=ReleaseFileSystem `
  /p:WebPublishMethod=FileSystem `
  /p:PublishDir=$publishUrl `
  /p:publishUrl=$publishUrl `
  /p:DeleteExistingFiles=false `
  /p:ExcludeApp_Data=true `
  /p:PrecompileBeforePublish=false `
  /p:MvcBuildViews=false `
  /p:AutoParameterizationWebConfigConnectionStrings=false `
  /p:TransformWebConfigEnabled=false `
  /p:CustomAfterMicrosoftCommonTargets=$dropMissing `
  /nologo `
  /verbosity:minimal

  if ($LASTEXITCODE) { throw 'QA publish failed' }
  foreach ($file in 'Views/UserManagement/Login.cshtml','Views/SubscriptionAdmin/Login.cshtml','Views/SubscriptionAdmin/Managed.cshtml','bin/MYBUSINESS.dll') {
    if (!(Test-Path (Join-Path $published $file))) { throw "Missing published content $file" }
  }
  $previousApp=$app
  $previousTemplate=$template
  $app=$published
  $appData=Join-Path $app 'App_Data'
  New-Item -Type Directory -Force $appData | Out-Null
  $configPath=Join-Path $app 'Web.config'
  $ownerConfig=Join-Path $appData 'InventoryOwnerPortal.json'
  # LoadFrom locks its files until PowerShell exits. Isolate the probe from both test sites.
  $probeBin=Join-Path $env:RUNNER_TEMP 'inventory-probe-bin'
  Copy-Item (Join-Path $app 'bin') $probeBin -Recurse
  $assembly=[Reflection.Assembly]::LoadFrom((Join-Path $probeBin 'MYBUSINESS.dll'))
  $probe=$assembly.CreateInstance('MYBUSINESS.CustomClasses.Policy')
  $probe.Expiry=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
  if ($probe.Active) { throw 'Expiry must be exclusive' }
  $probe.Expiry+=3600
  if (!$probe.Active) { throw 'Future policy should be active' }
  $probe.Blocked=$true
  if ($probe.Active) { throw 'Block must override expiry' }
  $probe.Blocked=$false
  $probe.Grants='sales.View,sales.Add'
  $probe.Expiry=[DateTimeOffset]::UtcNow.AddDays(-1).ToUnixTimeSeconds()
  if ($probe.Access) { throw 'Old policy must remain expired' }
  $probe.GraceDays=7
  if ($probe.State -ne 'Grace' -or !$probe.Has('sales.Add')) { throw 'Grace failed' }
  $probe.Expiry=[DateTimeOffset]::UtcNow.AddDays(-8).ToUnixTimeSeconds()
  if (!$probe.ReadOnly -or !$probe.Has('sales.View') -or $probe.Has('sales.Add') -or $probe.AllowsMethod('POST') -or $probe.AllowsMethod('PUT') -or !$probe.AllowsMethod('GET')) { throw 'Expiry ceiling failed' }
  $probe.Blocked=$true
  if ($probe.Access) { throw 'Suspension failed' }
  Write-Output 'Policy grace, read-only method and grant ceilings, legacy expiry and suspension PASS'
  foreach ($invalid in 'duplicate','mismatch','existing','unprepared') {
    $policyPath=Join-Path $appData 'ManagedInventory/policy-qa-license-01.bin'
    if ($invalid -eq 'existing') {
      New-Item -Type Directory -Force (Split-Path $policyPath) | Out-Null
      Set-Content -LiteralPath $policyPath -Value 'unreadable history'
    }
    $first=$fixtures[0]
    if ($invalid -eq 'unprepared') { SQL $first.Db 'DELETE FROM dbo.InventoryEnrollment' }
    Owner-Screenshot $true $invalid
    if ($invalid -eq 'existing') { Remove-Item -LiteralPath $policyPath }
    if ($invalid -eq 'unprepared') {
      SQL $first.Db "INSERT dbo.InventoryEnrollment (Slot,TenantId,AdminLogin,AdminType,AdminRight,DepartmentId) VALUES (1,'$($first.Id)','$($first.Admin)',1,1,1)"
    }
    foreach ($f in $fixtures) {
      SQL $f.Db "IF EXISTS(SELECT 1 FROM dbo.Employee) OR EXISTS(SELECT 1 FROM dbo.InventoryEnrollment WHERE Revision<>0) THROW 51000,'Rejected enrollment wrote data',1"
    }
  }
  Owner-Screenshot $true
  foreach ($f in $fixtures[0..1]) {
    SQL $f.Db "IF (SELECT COUNT(*) FROM dbo.InventoryNotice WHERE Kind='Activated')<>1 OR (SELECT COUNT(*) FROM dbo.InventoryInvite WHERE State='Consumed')<>1 OR EXISTS(SELECT 1 FROM dbo.InventoryInvite WHERE Digest IS NOT NULL) OR (SELECT COUNT(*) FROM dbo.InventoryNotice WHERE Status='Pending' AND Kind='ReadOnly')<>1 THROW 51000,'Unexpected notification or replay',1"
    SQL $f.Db "IF (SELECT COUNT(*) FROM dbo.Employee)<>1 OR NOT EXISTS(SELECT 1 FROM dbo.Employee WHERE Login='$($f.Admin)' AND Password='!managed-v1' AND IsActive=1 AND EmployeeTypeId=1 AND RightId=1) THROW 51000,'Wrong employee',1"
  }
  SQL $fixtures[2].Db "IF EXISTS(SELECT 1 FROM dbo.Employee) THROW 51000,'Unexpected write',1"
  SQL $fixtures[0].Db "IF EXISTS(SELECT 1 FROM dbo.InventoryNotice WHERE Kind='Activated' AND Status<>'Cancelled') THROW 51000,'Stale activation',1"
  SQL master 'CREATE DATABASE InventoryControlQA'
  SQL InventoryControlQA ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Provisioning.sql')))
  Owner-Screenshot $true 'provision'
  Owner-Screenshot $false
  # Copying another tenant's verifier cannot confer its login. Role drift also fails closed.
  SQL $fixtures[0].Db "UPDATE dbo.InventoryEnrollment SET Salt=b.Salt,Verifier=b.Verifier FROM InventoryLicenseQA02.dbo.InventoryEnrollment b"
  SQL $fixtures[1].Db "UPDATE dbo.Employee SET RightId=2 WHERE Id=1"
  Owner-Screenshot $true 'binding'
  SQL $fixtures[1].Db "UPDATE dbo.Employee SET RightId=1 WHERE Id=1"

  # A second test build advances only Policy's evaluation time, never the OS or real data.
  # It uses the same ephemeral SQL catalogs and a separate bin copy. No deployment output.
  if ($env:GITHUB_ACTIONS -ne 'true' -or $env:QA_HOST -ne 'github-hosted') { throw 'Hosted QA only' }
  $clockFile=Join-Path $source 'CustomClasses/ManagedInventory.cs'
  $original=[IO.File]::ReadAllBytes($clockFile)
  try {
    $sourceText=[IO.File]::ReadAllText($clockFile)
    $shifted=$sourceText.Replace('End > DateTimeOffset.UtcNow;', 'End > DateTimeOffset.UtcNow.AddDays(45);').Replace('End.AddDays(GraceDays.Value) > DateTimeOffset.UtcNow','End.AddDays(GraceDays.Value) > DateTimeOffset.UtcNow.AddDays(45)')
    if ($sourceText -eq $shifted) { throw 'Missing policy clock' }
    [IO.File]::WriteAllText($clockFile,$shifted,[Text.Encoding]::UTF8)
    msbuild $project[0].FullName /t:Rebuild /p:Configuration=Release /p:MvcBuildViews=false /verbosity:quiet
    if ($LASTEXITCODE) { throw 'Expiry fixture build failed' }
    $qaExpired=Join-Path $env:RUNNER_TEMP 'inventory-expired'
    Copy-Item $app $qaExpired -Recurse
    $app=$qaExpired
    $appData=Join-Path $app 'App_Data'
    $ownerConfig=Join-Path $appData 'InventoryOwnerPortal.json'
    $configPath=Join-Path $app 'Web.config'
    Copy-Item (Join-Path $source 'bin/MYBUSINESS.dll') (Join-Path $app 'bin/MYBUSINESS.dll') -Force
    Owner-Screenshot $true 'expired'
    Remove-Item $published -Recurse -Force
  } finally { [IO.File]::WriteAllBytes($clockFile,$original) }
  & $worker
  if ($LASTEXITCODE) { throw 'Notice QA failed' }
  Remove-Item $previousApp -Recurse -Force
} finally {
  & $sqlExe stop InventoryQATemp -k | Out-Null
  & $sqlExe delete InventoryQATemp | Out-Null
  Remove-Item $app -Recurse -Force -ErrorAction SilentlyContinue
}