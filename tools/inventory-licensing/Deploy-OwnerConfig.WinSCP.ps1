# Upload only the validated owner verifier using the Inventory FTPS account.
$ErrorActionPreference = 'Stop'
$stage = 'prepare'
$work = Join-Path $env:RUNNER_TEMP ('inventory-owner-' + [Guid]::NewGuid().ToString('N'))
$session = $null
$handler = $null
$http = $null
try {
  [void][IO.Directory]::CreateDirectory($work)
  $env:OWNER_VERIFIER_TEMP = Join-Path $work 'verifier.json'
  @'
import importlib.util, os, pathlib
try:
    spec = importlib.util.spec_from_file_location("validator", "tools/inventory-licensing/Deploy-OwnerConfig.py")
    validator = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(validator)
    validator.check_destination(os.environ["FTP_SERVER"], os.environ["FTP_USERNAME"])
    if not os.environ.get("FTP_PASSWORD"):
        raise ValueError()
    payload = validator.checked_bytes(os.environ["INVENTORY_OWNER_PORTAL_CONFIG"])
    pathlib.Path(os.environ["OWNER_VERIFIER_TEMP"]).write_bytes(payload)
except Exception:
    raise SystemExit("Owner configuration or scoped credentials did not validate")
'@ | python -
  if ($LASTEXITCODE -ne 0) { throw 'Invalid owner configuration or destination' }
  Remove-Item Env:INVENTORY_OWNER_PORTAL_CONFIG
  $stage = 'install supported FTPS client'
  nuget install WinSCP -Version 6.7.2 -OutputDirectory (Join-Path $work 'tools') -NonInteractive -Source https://api.nuget.org/v3/index.json -Verbosity quiet
  if ($LASTEXITCODE -ne 0) { throw 'WinSCP package download failed' }
  $dll = Get-ChildItem (Join-Path $work 'tools') -Recurse -Filter WinSCPnet.dll | Where-Object { $_.Directory.Name -eq 'netstandard2.0' } | Select-Object -First 1
  $exe = Get-ChildItem (Join-Path $work 'tools') -Recurse -Filter WinSCP.exe | Select-Object -First 1
  if (-not $dll -or -not $exe) { throw 'WinSCP package incomplete' }
  Add-Type -Path $dll.FullName
  $stage = 'open certificate-verified explicit FTPS'
  $options = [WinSCP.SessionOptions]::new()
  $options.Protocol = [WinSCP.Protocol]::Ftp
  $options.HostName = 'win8083.site4now.net'
  $options.PortNumber = 21
  $options.UserName = 'inventoryftp'
  $options.Password = $env:FTP_PASSWORD
  $options.FtpSecure = [WinSCP.FtpSecure]::Explicit
  $options.FtpMode = [WinSCP.FtpMode]::Passive
  $options.Timeout = [TimeSpan]::FromSeconds(60)
  $session = [WinSCP.Session]::new()
  $session.ExecutablePath = $exe.FullName
  $session.Timeout = [TimeSpan]::FromMinutes(2)
  $session.Open($options)
  Remove-Item Env:FTP_PASSWORD
  $transfer = [WinSCP.TransferOptions]::new()
  $transfer.TransferMode = [WinSCP.TransferMode]::Binary
  $transfer.ResumeSupport.State = [WinSCP.TransferResumeSupportState]::Off
  $stage = 'check private directory'
  foreach ($dir in @('/App_Data', '/App_Data/InventorySubscriptions')) {
    if (-not $session.FileExists($dir)) { $session.CreateDirectory($dir) }
  }
  $nonce = [Guid]::NewGuid().ToString('N')
  $probeName = "owner-access-probe-$nonce.txt"
  $probeLocal = Join-Path $work 'probe.txt'
  $probeRemote = "/App_Data/$probeName"
  Set-Content -LiteralPath $probeLocal -Value 'Non-sensitive protected directory probe' -Encoding ascii
  $session.PutFiles($probeLocal, $probeRemote, $false, $transfer).Check()
  try {
    $handler = [Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $false
    $http = [Net.Http.HttpClient]::new($handler)
    $http.Timeout = [TimeSpan]::FromSeconds(20)
    $response = $http.GetAsync("https://digitaldivetech-001-site6.gtempurl.com/App_Data/$probeName").GetAwaiter().GetResult()
    try {
      $status = [int]$response.StatusCode
      if ($status -notin @(403,404)) { throw 'App_Data did not directly deny probe access' }
      Write-Output "App_Data probe verified: HTTP $status."
    } finally { $response.Dispose() }
  } finally { $session.RemoveFiles($probeRemote).Check() }
  $stage = 'upload and compare protected verifier'
  $dest = '/App_Data/InventoryOwnerPortal.json'
  $temp = "/App_Data/owner-$nonce.tmp"
  $backup = "/App_Data/owner-$nonce.bak"
  $expected = (Get-FileHash -LiteralPath $env:OWNER_VERIFIER_TEMP -Algorithm SHA256).Hash
  function Same-Remote($remote, $localName) {
    $local = Join-Path $work $localName
    $session.GetFiles($remote,$local,$false,$transfer).Check()
    return (Get-FileHash -LiteralPath $local -Algorithm SHA256).Hash -eq $expected
  }
  $previous = $session.FileExists($dest)
  if ($previous -and (Same-Remote $dest 'existing.json')) {
    Write-Output 'Protected owner configuration already matches and is verified.'
    return
  }
  try {
    $session.PutFiles($env:OWNER_VERIFIER_TEMP,$temp,$false,$transfer).Check()
    if (-not (Same-Remote $temp 'temporary.json')) { throw 'Staged file did not match' }
    $stage = 'publish and verify protected verifier'
    if ($previous) { $session.MoveFile($dest,$backup) }
    $published = $false
    try {
      $session.MoveFile($temp,$dest)
      $published = $true
      if (-not (Same-Remote $dest 'published.json')) { throw 'Published file did not match' }
    } catch {
      if ($published) { $session.RemoveFiles($dest).Check() }
      if ($previous -and -not $session.FileExists($dest)) { $session.MoveFile($backup,$dest) }
      throw
    }
    if ($previous) { $session.RemoveFiles($backup).Check() }
  } finally {
    if ($session.FileExists($temp)) { $session.RemoveFiles($temp).Check() }
  }
  Write-Output 'Protected owner configuration verified. No application files changed.'
} catch {
  [Console]::Error.WriteLine("Owner activation failed at stage: $stage. Exception type: $($_.Exception.GetType().Name)")
  exit 1
} finally {
  if ($http) { $http.Dispose() }
  elseif ($handler) { $handler.Dispose() }
  if ($session) { $session.Dispose() }
  Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
