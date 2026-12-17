# Run in Windows PowerShell 5.1 on a trusted, operator-only machine.
[CmdletBinding(DefaultParameterSetName='Issue')]
param(
    [Parameter(Mandatory,ParameterSetName='GenerateKey')][switch]$GenerateKey,
    [Parameter(Mandatory)][string]$PrivateKeyPath,
    [Parameter(Mandatory,ParameterSetName='GenerateKey')][string]$PublicKeyPath,
    [Parameter(Mandatory,ParameterSetName='Issue')][ValidatePattern('^[A-Za-z0-9][A-Za-z0-9_-]{0,63}$')][string]$CustomerId,
    [Parameter(Mandatory,ParameterSetName='Issue')][ValidateSet(1,2,3,6,12)][int]$Months,
    [Parameter(ParameterSetName='Issue')][string]$StartUtc,
    [Parameter(ParameterSetName='Issue')][string]$RenewFromLicense,
    [Parameter(Mandatory,ParameterSetName='Issue')][string]$OutFile
)
$ErrorActionPreference = 'Stop'
function Write-NewFile([string]$Path, [string]$Value) {
    $absolute = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    $stream = [IO.File]::Open($absolute, [IO.FileMode]::CreateNew)
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes($Value)
        $stream.Write($bytes, 0, $bytes.Length)
    } finally { $stream.Dispose() }
}
$rsa = [Security.Cryptography.RSACryptoServiceProvider]::new(3072, [Security.Cryptography.CspParameters]::new(24))
$rsa.PersistKeyInCsp = $false
try {
    if ($GenerateKey) {
        Write-NewFile $PrivateKeyPath ($rsa.ToXmlString($true))
        Write-NewFile $PublicKeyPath ($rsa.ToXmlString($false))
        return
    }
    $rsa.FromXmlString((Get-Content -LiteralPath $PrivateKeyPath -Raw))
    if ($rsa.PublicOnly -or $rsa.KeySize -lt 2048) { throw 'A valid private signing key is required.' }
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $start = [DateTimeOffset]::UtcNow
    if ($StartUtc) {
        $start = [DateTimeOffset]::ParseExact($StartUtc, "yyyy-MM-dd'T'HH:mm:ss'Z'", $culture, [Globalization.DateTimeStyles]::AssumeUniversal)
    }
    $expires = $start.AddMonths($Months)
    if ($RenewFromLicense) {
        if ($StartUtc) { throw 'Use StartUtc or RenewFromLicense, not both.' }
        $previous = (Get-Content -LiteralPath $RenewFromLicense -Raw).Trim().Split('.')
        if ($previous.Count -ne 2) { throw 'Invalid previous license.' }
        $oldClaims = [Convert]::FromBase64String($previous[0])
        $oldSignature = [Convert]::FromBase64String($previous[1])
        if (-not $rsa.VerifyData($oldClaims, [Security.Cryptography.CryptoConfig]::MapNameToOID('SHA256'), $oldSignature)) {
            throw 'Previous license signature is invalid.'
        }
        $fields = [Text.Encoding]::UTF8.GetString($oldClaims).Split('|')
        if ($fields.Count -ne 4 -or $fields[0] -cne 'inventory-license-v1' -or $fields[1] -cne $CustomerId) {
            throw 'Previous license belongs to a different customer or product.'
        }
        $oldStart = [DateTimeOffset]::FromUnixTimeSeconds([long]$fields[2])
        $oldExpiry = [DateTimeOffset]::FromUnixTimeSeconds([long]$fields[3])
        if ($oldExpiry -le $oldStart) { throw 'Invalid previous license dates.' }
        if ($oldExpiry -gt $start) {
            $start = $oldStart
            $expires = $oldExpiry.AddMonths($Months)
        }
    }
    $startsSeconds = $start.ToUnixTimeSeconds().ToString($culture)
    $expiresSeconds = $expires.ToUnixTimeSeconds().ToString($culture)
    $claims = [Text.Encoding]::UTF8.GetBytes("inventory-license-v1|$CustomerId|$startsSeconds|$expiresSeconds")
    $signature = $rsa.SignData($claims, [Security.Cryptography.CryptoConfig]::MapNameToOID('SHA256'))
    Write-NewFile $OutFile ("{0}.{1}" -f [Convert]::ToBase64String($claims), [Convert]::ToBase64String($signature))
    Write-Output ("{0}: active from {1:u} until {2:u} (exclusive)" -f $CustomerId, $start.UtcDateTime, $expires.UtcDateTime)
} finally { $rsa.Dispose() }
