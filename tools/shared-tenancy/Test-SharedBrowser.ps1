$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Data

if (-not $env:RUNNER_TEMP) { $env:RUNNER_TEMP = $env:TEMP }
if (-not $env:GITHUB_WORKSPACE) { $env:GITHUB_WORKSPACE = (Get-Location).Path }
if (-not (Get-Command openssl.exe -ErrorAction SilentlyContinue) -and (Test-Path 'C:\Program Files\Git\usr\bin\openssl.exe')) {
  $env:PATH = 'C:\Program Files\Git\usr\bin;' + $env:PATH
}

subst X: (Get-Location).Path | Out-Null
$project = @(Get-ChildItem X:\ -Recurse -File -Filter MYBUSINESS.csproj)
if ($project.Count -ne 1) { throw 'Expected exactly one Inventory web application' }
$source = $project[0].Directory.FullName
$msbuildCmd = Get-Command msbuild -ErrorAction SilentlyContinue
$msbuild = if ($msbuildCmd) { $msbuildCmd.Source } else { 'C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\MSBuild\Current\Bin\MSBuild.exe' }
& $msbuild $project[0].FullName /m /p:Configuration=Release /p:MvcBuildViews=false /nologo /verbosity:minimal
if ($LASTEXITCODE) { throw 'Shared browser rebuild failed' }
$app = Join-Path $env:RUNNER_TEMP 'inventory-shared-qa-web'
if (Test-Path $app) { Remove-Item $app -Recurse -Force }
New-Item -ItemType Directory -Force $app | Out-Null
Get-ChildItem -LiteralPath $source -Force | Where-Object { $_.Name -ne 'App_Data' } |
  Copy-Item -Destination $app -Recurse
$appData = Join-Path $app 'App_Data'
New-Item -Type Directory -Force $appData | Out-Null

$sqlTool = Get-Command SqlLocalDB.exe -ErrorAction SilentlyContinue
if (-not $sqlTool) {
  $sqlTool = Get-ChildItem (Join-Path $env:ProgramFiles 'Microsoft SQL Server') -Recurse -File -Filter SqlLocalDB.exe -ErrorAction SilentlyContinue | Select-Object -First 1
}
if (-not $sqlTool) { throw 'SQL Server LocalDB CLI not installed' }
$sqlExe = if ($sqlTool.Source) { $sqlTool.Source } else { $sqlTool.FullName }
$localReady = $false
for ($attempt = 1; $attempt -le 4; $attempt++) {
  & $sqlExe create SharedBrowserQA | Out-Host
  & $sqlExe start SharedBrowserQA | Out-Host
  $info = & $sqlExe info SharedBrowserQA | Out-String
  if ($info -match 'State:\s+Running') { $localReady = $true; break }
  Start-Sleep -Seconds (3 * $attempt)
}
if (-not $localReady) { throw 'Cannot start isolated LocalDB instance' }

function SQL($db, $query) {
  $conn = [System.Data.SqlClient.SqlConnection]::new("Data Source=(localdb)\SharedBrowserQA;Initial Catalog=$db;Integrated Security=True;MultipleActiveResultSets=True;Connect Timeout=20")
  try {
    $conn.Open()
    foreach ($batch in [regex]::Split($query, '(?im)^\s*GO\s*$')) {
      if ([string]::IsNullOrWhiteSpace($batch)) { continue }
      $cmd = $conn.CreateCommand()
      $cmd.CommandText = $batch
      $cmd.CommandTimeout = 60
      $null = $cmd.ExecuteNonQuery()
    }
  } finally { $conn.Dispose() }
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

SQL master "IF DB_ID('InventorySharedBrowser') IS NOT NULL BEGIN ALTER DATABASE InventorySharedBrowser SET SINGLE_USER WITH ROLLBACK IMMEDIATE; DROP DATABASE InventorySharedBrowser; END"
foreach ($leftover in @(
  (Join-Path $env:USERPROFILE 'InventorySharedBrowser.mdf'),
  (Join-Path $env:USERPROFILE 'InventorySharedBrowser_log.ldf')
)) { Remove-Item $leftover -Force -ErrorAction SilentlyContinue }
SQL master 'CREATE DATABASE InventorySharedBrowser'
SQL InventorySharedBrowser ([IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\inventory-onboarding\FreshInventory.sql')))
$defaultPass = 'DefaultAdmin#2026'
$encoded = Encrypt-Legacy $defaultPass
SQL InventorySharedBrowser "INSERT dbo.MyBusinessInfo(Id,BizName) VALUES(1,N'Default Biz')"
SQL InventorySharedBrowser "INSERT dbo.Supplier(Id,Name) VALUES(1,'Default Supplier')"
SQL InventorySharedBrowser "INSERT dbo.Product(Id,Name,PurchasePrice,SalePrice,Stock,PerPack,totalPiece,Saleable,SupplierId) VALUES(1,'Default Product',1,2,5,1,5,1,1)"
SQL InventorySharedBrowser "INSERT dbo.Employee(Id,Login,Password,EmployeeTypeId,DepartmentId,IsActive) VALUES(1,'default-admin','$encoded',1,1,1)"
SQL InventorySharedBrowser ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Migrate-SharedTenancy.sql')))
SQL InventorySharedBrowser ([IO.File]::ReadAllText((Join-Path $PSScriptRoot 'Enable-SharedTenancy.sql')))

$configPath = Join-Path $app 'Web.config'
[xml]$config = Get-Content -Raw $configPath
$meta = 'metadata=res://*/Models.BusinessDataModel.csdl|res://*/Models.BusinessDataModel.ssdl|res://*/Models.BusinessDataModel.msl;provider=System.Data.SqlClient;provider connection string='
$db = 'Data Source=(localdb)\SharedBrowserQA;Initial Catalog=InventorySharedBrowser;Integrated Security=True;MultipleActiveResultSets=True;Connect Timeout=20'
foreach ($entry in $config.SelectNodes('/configuration/connectionStrings/add')) {
  if ($entry.name -eq 'BusinessContext') { $entry.SetAttribute('connectionString', $meta + '"' + $db + '"') }
  elseif ($entry.name -eq 'DefaultConnection') { $entry.SetAttribute('connectionString', $db) }
  else { throw 'Unexpected connection string; not starting app' }
}
$node = $config.CreateElement('add')
$node.SetAttribute('key', 'Inventory.LicensingMode')
$node.SetAttribute('value', 'Shared')
$null = $config.configuration.appSettings.AppendChild($node)
$config.Save($configPath)

$ownerPass = [Guid]::NewGuid().ToString('N')
$salt = [byte[]]::new(32)
$rng = [Security.Cryptography.RandomNumberGenerator]::Create()
try { $rng.GetBytes($salt) } finally { $rng.Dispose() }
$kdf = [Security.Cryptography.Rfc2898DeriveBytes]::new([Text.Encoding]::UTF8.GetBytes($ownerPass), $salt, 600000, [Security.Cryptography.HashAlgorithmName]::SHA256)
try { $hash = $kdf.GetBytes(32) } finally { $kdf.Dispose() }
$ownerConfig = Join-Path $appData 'InventoryOwnerPortal.json'
@{ Enabled = $true; Username = 'qa.owner'; Salt = [Convert]::ToBase64String($salt); PasswordHash = [Convert]::ToBase64String($hash); RegistryPublicKey = 'unused-in-empty-registry' } |
  ConvertTo-Json -Compress | Set-Content -Encoding UTF8 -LiteralPath $ownerConfig

$iis = Join-Path $env:ProgramFiles 'IIS Express/iisexpress.exe'
if (-not (Test-Path $iis)) { throw 'IIS Express not installed' }
$documents = [Environment]::GetFolderPath('MyDocuments')
$root = Split-Path $iis
$candidate = @((Join-Path $documents 'IISExpress/config/applicationhost.config'), (Join-Path $root 'AppServer/applicationhost.config')) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $candidate) { throw 'IIS Express apphost template missing' }
[xml]$server = Get-Content -Raw $candidate
$pools = $server.SelectSingleNode('/configuration/system.applicationHost/applicationPools')
$pool = $server.CreateElement('add')
$pool.SetAttribute('name', 'InventorySharedQAPool'); $pool.SetAttribute('managedRuntimeVersion', 'v4.0'); $pool.SetAttribute('managedPipelineMode', 'Integrated')
$null = $pools.AppendChild($pool)
$sites = $server.SelectSingleNode('/configuration/system.applicationHost/sites')
foreach ($prev in @($sites.SelectNodes('site'))) { $null = $sites.RemoveChild($prev) }
$site = $server.CreateElement('site'); $site.SetAttribute('name', 'InventorySharedQA'); $site.SetAttribute('id', '32')
$ap = $server.CreateElement('application'); $ap.SetAttribute('path', '/'); $ap.SetAttribute('applicationPool', 'InventorySharedQAPool'); $null = $site.AppendChild($ap)
$vdir = $server.CreateElement('virtualDirectory'); $vdir.SetAttribute('path', '/'); $vdir.SetAttribute('physicalPath', $app); $null = $ap.AppendChild($vdir)
$bindings = $server.CreateElement('bindings'); $null = $site.AppendChild($bindings)
$binding = $server.CreateElement('binding'); $binding.SetAttribute('protocol', 'https'); $binding.SetAttribute('bindingInformation', '127.0.0.1:49391:127.0.0.1'); $null = $bindings.AppendChild($binding)
$null = $sites.AppendChild($site)
$hostFile = Join-Path $env:RUNNER_TEMP 'inventory-shared-host.config'
$server.Save($hostFile)

$captures = Join-Path $env:GITHUB_WORKSPACE 'qa-screenshots'
New-Item -Type Directory -Force $captures | Out-Null
$cert = $null; $installed = $false; $process = $null
try {
  $fixtureDir = Join-Path $env:RUNNER_TEMP 'loopback-fixture-shared'
  New-Item -ItemType Directory -Force $fixtureDir | Out-Null
  $goRoot = go env GOROOT
  $testSource = Join-Path $goRoot 'src/net/http/internal/testcert/testcert.go'
  if (!(Test-Path $testSource)) { throw 'Go HTTP loopback fixture missing' }
  $goCode = (Get-Content -Raw $testSource).Replace('package testcert', 'package main')
  [IO.File]::WriteAllText((Join-Path $fixtureDir 'fixture.go'), $goCode)
  $main = @'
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
  [IO.File]::WriteAllText((Join-Path $fixtureDir 'convert.go'), $main)
  $bundle = Join-Path $fixtureDir 'loopback.pfx'
  & go run (Join-Path $fixtureDir 'fixture.go') (Join-Path $fixtureDir 'convert.go') $bundle (Get-Command openssl.exe).Source
  if ($LASTEXITCODE) { throw 'Unable to load public test fixture' }
  $cert = Import-PfxCertificate -FilePath $bundle -CertStoreLocation Cert:\LocalMachine\My
  Remove-Item $fixtureDir -Recurse -Force
  & netsh http add sslcert ipport=127.0.0.1:49391 "certhash=$($cert.Thumbprint)" 'appid={ec9361a2-9a8a-45db-b193-40f272b3046e}' certstorename=MY | Out-Null
  if ($LASTEXITCODE) { throw 'Could not bind the loopback test fixture' }
  $installed = $true
  $serverStdOut = Join-Path $env:RUNNER_TEMP 'shared-iis-output.txt'
  $serverStdErr = Join-Path $env:RUNNER_TEMP 'shared-iis-error.txt'
  $process = Start-Process -FilePath $iis -ArgumentList @("/config:`"$hostFile`"", '/siteid:32', '/systray:false', '/trace:error') -PassThru -RedirectStandardOutput $serverStdOut -RedirectStandardError $serverStdErr
  $env:QA_OWNER = $ownerPass
  $env:QA_DEFAULT = $defaultPass
  $browserLog = Join-Path $env:RUNNER_TEMP 'shared-browser-python.txt'
  cmd /c "python -u `"$(Join-Path $PSScriptRoot 'Browser-Shared.py')`" `"$(Join-Path $captures 'shared-owner-create.png')`" > `"$browserLog`" 2>&1"
  Get-Content $browserLog
  if ($LASTEXITCODE) {
    Get-Content $serverStdOut, $serverStdErr -Tail 20
    throw 'Shared browser checks failed'
  }
} finally {
  if ($process -and -not $process.HasExited) { Stop-Process -Id $process.Id -Force; $process.WaitForExit() }
  if ($installed) { & netsh http delete sslcert ipport=127.0.0.1:49391 | Out-Null }
  if ($cert) { Remove-Item ("Cert:\LocalMachine\My\" + $cert.Thumbprint) -DeleteKey -ErrorAction SilentlyContinue }
  & $sqlExe stop SharedBrowserQA -k | Out-Null
  & $sqlExe delete SharedBrowserQA | Out-Null
  Remove-Item $app -Recurse -Force -ErrorAction SilentlyContinue
}
