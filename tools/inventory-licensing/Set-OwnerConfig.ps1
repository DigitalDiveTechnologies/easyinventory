# Run on a trusted Windows computer with .NET Framework 4.8 and authenticated GitHub CLI.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[a-zA-Z0-9_.@+-]{1,128}$')][string]$OwnerUsername,
    [Parameter(Mandatory)][string]$RegistryPublicKeyPath
)
$ErrorActionPreference = 'Stop'
if ($OwnerUsername -ieq 'admin') { throw 'Use a separate owner username, not the shared admin.' }
$publicKey = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $RegistryPublicKeyPath).ProviderPath)
$readerSettings = New-Object System.Xml.XmlReaderSettings
$readerSettings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
$reader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($publicKey), $readerSettings)
try {
    $doc = New-Object System.Xml.XmlDocument
    $doc.XmlResolver = $null
    $doc.Load($reader)
    $root = $doc.DocumentElement
    if ($root.Name -cne 'RSAKeyValue' -or $root.SelectNodes('*').Count -ne 2 -or
        $root.SelectNodes('Modulus').Count -ne 1 -or $root.SelectNodes('Exponent').Count -ne 1 -or
        [Convert]::FromBase64String($root.SelectSingleNode('Modulus').InnerText).Length -lt 256) {
        throw 'Select the issuer RSA public key, never the private key.'
    }
} finally { $reader.Dispose() }

$null = Get-Command gh -ErrorAction Stop
$password = Read-Host 'New owner password (at least 16 characters)' -AsSecureString
$confirmation = Read-Host 'Type the new owner password again' -AsSecureString
$first = [IntPtr]::Zero
$second = [IntPtr]::Zero
$kdf = $null
$rng = $null
try {
    if ($password.Length -lt 16 -or $password.Length -gt 256) { throw 'Use a password between 16 and 256 characters.' }
    $first = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($password)
    $second = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($confirmation)
    $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($first)
    if ($plain -cne [Runtime.InteropServices.Marshal]::PtrToStringBSTR($second)) { throw 'Passwords did not match.' }
    $salt = New-Object byte[] 32
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    $rng.GetBytes($salt)
    $kdf = [Security.Cryptography.Rfc2898DeriveBytes]::new($plain, $salt, 600000, [Security.Cryptography.HashAlgorithmName]::SHA256)
    $configuration = [ordered]@{
        Enabled = $true
        Username = $OwnerUsername
        Salt = [Convert]::ToBase64String($salt)
        PasswordHash = [Convert]::ToBase64String($kdf.GetBytes(32))
        RegistryPublicKey = $publicKey
    } | ConvertTo-Json -Compress
    if (($configuration | ConvertFrom-Json).RegistryPublicKey -isnot [string]) {
        throw 'Owner registry key must serialize as a string.'
    }
    $configuration | gh secret set INVENTORY_OWNER_PORTAL_CONFIG --repo DigitalDiveTechnologies/easyinventory
    if ($LASTEXITCODE -ne 0) { throw 'GitHub secret was not saved.' }
    Write-Output 'Owner verifier saved to GitHub Actions secrets. The real password was not uploaded.'
    Write-Output 'After the private owner login and activation workflow are merged: gh workflow run inventory-owner-config.yml --repo DigitalDiveTechnologies/easyinventory --ref main'
} finally {
    if ($kdf) { $kdf.Dispose() }
    if ($rng) { $rng.Dispose() }
    if ($first -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($first) }
    if ($second -ne [IntPtr]::Zero) { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($second) }
    $plain = $null
    $configuration = $null
    $password.Dispose()
    $confirmation.Dispose()
}
