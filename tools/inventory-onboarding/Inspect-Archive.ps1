# Disposable checkout only. Never query application tables or run archived procedures.
$ErrorActionPreference='Stop'
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:QA_HOST -ne 'github-hosted') { throw 'Hosted runner only' }
$archive=Get-ChildItem X:\ -Filter bmsFresh.mdf -Recurse -File | Select-Object -First 1
if (!$archive) { Write-Output 'ARCHIVE missing'; return }
$folder=Join-Path $env:LOCALAPPDATA 'archive-metadata'
New-Item $folder -ItemType Directory | Out-Null
$copy=Join-Path $folder 'schema.mdf'
Copy-Item -LiteralPath $archive.FullName -Destination $copy
function Metadata([string]$database,[string]$query) {
  $db=New-Object System.Data.SqlClient.SqlConnection("Server=(localdb)\InventoryMetadata;Database=$database;Integrated Security=True;Connect Timeout=15")
  try {
    $db.Open()
    $db.add_InfoMessage({param($sender,$info)
      foreach ($notice in $info.Errors) { [Console]::WriteLine(("ARCHIVE engine status "+$notice.Number)) }
    })
    $cmd=$db.CreateCommand()
    $cmd.CommandText=$query
    $r=$cmd.ExecuteReader()
    while ($r.Read()) { [string]$r[0] }
  } finally { $db.Dispose() }
}
try {
  & SqlLocalDB.exe create InventoryMetadata -s | Out-Null
  if ($LASTEXITCODE) { throw 'LocalDB startup' }
  $stage='attach'
  $matched=Get-ChildItem -LiteralPath $archive.Directory.FullName -File -Filter 'bmsFresh*.ldf'
  Write-Output ("ARCHIVE log-count "+@($matched).Count)
  (Get-Item -LiteralPath $copy).IsReadOnly=$false
  if (@($matched).Count -eq 1) {
    $ldf=Join-Path $folder 'schema_log.ldf'
    Copy-Item -LiteralPath $matched.FullName -Destination $ldf
    Metadata master "CREATE DATABASE InventoryArchive ON (FILENAME=N'$copy'),(FILENAME=N'$ldf') FOR ATTACH"
  } else {
  Metadata master "CREATE DATABASE InventoryArchive ON (FILENAME=N'$($copy.Replace("'","''"))') FOR ATTACH_REBUILD_LOG"
  }
  Metadata master 'ALTER DATABASE InventoryArchive SET READ_ONLY WITH ROLLBACK IMMEDIATE'
  $stage='metadata'
  foreach ($proc in 'spPOReport','spSOReport') {
    $source=Metadata InventoryArchive "SELECT definition FROM sys.sql_modules WHERE object_id=OBJECT_ID(N'dbo.$proc','P')"
    if (!$source) { Write-Output "ARCHIVE missing $proc"; continue }
    $clean=$source -replace '(?s)/\*.*?\*/',' ' -replace '(?m)--.*' ,' '
    foreach ($literal in [regex]::Matches($clean,"(?i)SaleType\s*=\s*0\s+THEN\s+'([A-Za-z /-]{0,24})'\s+ELSE\s+'([A-Za-z /-]{0,24})'")) {
      Write-Output ("LABEL "+$proc+" ["+$literal.Groups[1].Value+"] ["+$literal.Groups[2].Value+"]")
    }
    $clean=[regex]::Replace($clean,"'(?:''|[^'])*'",{param($m) if ($m.Value -match "^'(Sale|Purchase|Order|Return|Sale Return|Purchase Return|Cash|Credit|Pack|Piece|[ /-]*)'$") { $m.Value } else { "'[redacted]'" }})
    if ($clean -match '(?i)password|login|secret|credential|openrowset|exec\s|https?://|[a-z0-9]{40,}') { Write-Output "ARCHIVE blocked $proc"; continue }
    foreach ($line in ($clean -split "\r?\n")) { if ($line.Trim()) { Write-Output "DEFINITION $proc $($line.Trim())" } }
  }
  $scope="('Customer','Department','Employee','Location','MyBusinessInfo','Payment','PO','POD','Product','SO','SOD','Supplier')"
  $fields=Metadata InventoryArchive "SELECT CONCAT(t.name,' ',c.name,' ',TYPE_NAME(c.user_type_id),' ',c.max_length,' ',c.precision,' ',c.scale,' ',c.is_nullable,' ',c.is_identity,' ',CASE WHEN d.definition IS NULL THEN '-' WHEN d.definition NOT LIKE '%[^0-9().-]%' THEN d.definition ELSE 'EXPR' END)
    FROM sys.tables t JOIN sys.columns c ON t.object_id=c.object_id LEFT JOIN sys.default_constraints d ON d.object_id=c.default_object_id WHERE t.name IN $scope ORDER BY t.name,c.column_id"
  foreach ($field in $fields) { Write-Output "COLUMN $field" }
  Metadata InventoryArchive "SELECT CONCAT('INDEX ',t.name,' ',i.is_primary_key,' ',i.is_unique,' ',i.type_desc COLLATE DATABASE_DEFAULT,' ',c.name,' ',ic.key_ordinal) FROM sys.tables t JOIN sys.indexes i ON i.object_id=t.object_id JOIN sys.index_columns ic ON ic.object_id=i.object_id AND i.index_id=ic.index_id JOIN sys.columns c ON c.object_id=t.object_id AND c.column_id=ic.column_id WHERE t.name IN $scope"
  Metadata InventoryArchive "SELECT CONCAT('FK ',OBJECT_NAME(parent_object_id),' ',COL_NAME(parent_object_id,parent_column_id),' ',OBJECT_NAME(referenced_object_id),' ',COL_NAME(referenced_object_id,referenced_column_id)) FROM sys.foreign_key_columns WHERE OBJECT_NAME(parent_object_id) IN $scope"
  Metadata InventoryArchive "SELECT CONCAT('EXTRA ',name) FROM sys.tables WHERE name NOT IN $scope"
  Metadata InventoryArchive "SELECT CONCAT('OBJECTS ',type_desc,' ',COUNT(*)) FROM sys.objects WHERE is_ms_shipped=0 GROUP BY type_desc"

} catch {
  foreach ($issue in $_.Exception.GetBaseException().Errors) {
    Write-Output ("ARCHIVE SQL code "+$issue.Number)
    if ($issue.Message -match 'not cleanly shut down|open transactions|no checkpoint|log cannot be rebuilt|cannot be rebuilt|was not shut down cleanly') { Write-Output 'ARCHIVE log reconstruction unavailable' }
  }
  Write-Output "ARCHIVE failed $stage $($_.Exception.GetBaseException().Number)"
  throw 'Disposable metadata verification incomplete'
} finally {
  & SqlLocalDB.exe stop InventoryMetadata -k | Out-Null
  & SqlLocalDB.exe delete InventoryMetadata | Out-Null
  Remove-Item -LiteralPath $folder -Recurse -Force
}