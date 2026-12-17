param([Parameter(Mandatory = $true)][string]$AssemblyPath)
$ErrorActionPreference = 'Stop'
[void][Reflection.Assembly]::LoadFrom((Resolve-Path -LiteralPath $AssemblyPath).Path)
$path = Join-Path ([IO.Path]::GetTempPath()) ('owner-test-' + [Guid]::NewGuid().ToString('N') + '.json')
$rng = [Security.Cryptography.RandomNumberGenerator]::Create()
$salt = New-Object byte[] 32
$random = New-Object byte[] 32
$rng.GetBytes($salt)
$rng.GetBytes($random)
$rng.Dispose()
$password = [Convert]::ToBase64String($random)
$hash = [Security.Cryptography.Rfc2898DeriveBytes]::new(
    [Text.Encoding]::UTF8.GetBytes($password), $salt, 600000, [Security.Cryptography.HashAlgorithmName]::SHA256)
$config = @{
    Enabled = $true
    Username = 'fixture-owner'
    Salt = [Convert]::ToBase64String($salt)
    PasswordHash = [Convert]::ToBase64String($hash.GetBytes(32))
    RegistryPublicKey = 'fixture-public-key-placeholder'
}
$hash.Dispose()
try {
    if ([MYBUSINESS.CustomClasses.OwnerPortalCredentials]::Load($path)) { throw 'Absent file must disable portal.' }
    Set-Content -LiteralPath $path -Value ($config | ConvertTo-Json -Compress) -Encoding UTF8
    $loaded = [MYBUSINESS.CustomClasses.OwnerPortalCredentials]::Load($path)
    if (!$loaded -or !$loaded.Verify($config.Username, $password)) { throw 'Valid owner credentials failed.' }
    if ($loaded.Verify('different-user', $password)) { throw 'Wrong username accepted.' }
    if ($loaded.Verify($config.Username, $password + ' ')) { throw 'Wrong password accepted.' }
    $config.Enabled = $false
    Set-Content -LiteralPath $path -Value ($config | ConvertTo-Json -Compress) -Encoding UTF8
    if ([MYBUSINESS.CustomClasses.OwnerPortalCredentials]::Load($path)) { throw 'Disabled config accepted.' }
    Set-Content -LiteralPath $path -Value '{"invalid":' -Encoding UTF8
    if ([MYBUSINESS.CustomClasses.OwnerPortalCredentials]::Load($path)) { throw 'Malformed config accepted.' }
    Write-Output 'Owner credential checks passed.'
}
finally {
    Remove-Item -LiteralPath $path -ErrorAction SilentlyContinue
}
