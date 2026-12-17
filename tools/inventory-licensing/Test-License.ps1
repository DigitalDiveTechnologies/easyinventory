$ErrorActionPreference = 'Stop'
$issuer = Join-Path $PSScriptRoot 'Issue-License.ps1'
$root = Resolve-Path (Join-Path $PSScriptRoot '../..')
$source = @(Get-ChildItem -LiteralPath $root -Recurse -File -Filter 'license.cs' | Where-Object { $_.Directory.Name -eq 'CustomClasses' })
if ($source.Count -ne 1) { throw 'Could not find the single app license source.' }
Add-Type -Path $source[0].FullName -ReferencedAssemblies @('System.dll', 'System.Xml.dll')
$tmp = Join-Path ([IO.Path]::GetTempPath()) ([Guid]::NewGuid().ToString())
$null = New-Item -ItemType Directory -Path $tmp
$private = Join-Path $tmp 'private.xml'
$public = Join-Path $tmp 'public.xml'
function Check([bool]$actual, [bool]$expected, [string]$name) {
    if ($actual -ne $expected) { throw "Failed: $name" }
    Write-Output "Passed: $name"
}
try {
    & $issuer -GenerateKey -PrivateKeyPath $private -PublicKeyPath $public
    $key = Get-Content -Raw -LiteralPath $public
    $start = [DateTimeOffset]::Parse('2027-01-31T00:00:00Z')
    foreach ($months in @(1,2,3,6,12)) {
        $path = Join-Path $tmp "$months.txt"
        & $issuer -PrivateKeyPath $private -CustomerId 'customer-a' -Months $months -StartUtc '2027-01-31T00:00:00Z' -OutFile $path
        $token = Get-Content -Raw -LiteralPath $path
        $end = $start.AddMonths($months)
        Check ([MYBUSINESS.CustomClasses.License]::IsActive($token,'customer-a',$key,$start.AddSeconds(-1))) $false "$months months: before activation"
        Check ([MYBUSINESS.CustomClasses.License]::IsActive($token,'customer-a',$key,$start)) $true "$months months: activation"
        Check ([MYBUSINESS.CustomClasses.License]::IsActive($token,'customer-a',$key,$end.AddSeconds(-1))) $true "$months months: last second"
        Check ([MYBUSINESS.CustomClasses.License]::IsActive($token,'customer-a',$key,$end)) $false "$months months: expiration"
        Check ([MYBUSINESS.CustomClasses.License]::IsActive($token,'customer-b',$key,$start)) $false "$months months: other customer"
        $parts = $token.Split('.')
        $sig = [Convert]::FromBase64String($parts[1])
        $sig[0] = $sig[0] -bxor 1
        $tampered = $parts[0] + '.' + [Convert]::ToBase64String($sig)
        Check ([MYBUSINESS.CustomClasses.License]::IsActive($tampered,'customer-a',$key,$start)) $false "$months months: tampering"
    }
    $activePath = Join-Path $tmp 'active.txt'
    $renewedPath = Join-Path $tmp 'renewed.txt'
    $activeStart = [DateTimeOffset]::FromUnixTimeSeconds([DateTimeOffset]::UtcNow.AddDays(-1).ToUnixTimeSeconds())
    & $issuer -PrivateKeyPath $private -CustomerId 'customer-a' -Months 1 -StartUtc ($activeStart.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'")) -OutFile $activePath
    & $issuer -PrivateKeyPath $private -CustomerId 'customer-a' -Months 2 -RenewFromLicense $activePath -OutFile $renewedPath
    $renewed = Get-Content -Raw -LiteralPath $renewedPath
    $renewedEnd = $activeStart.AddMonths(1).AddMonths(2)
    Check ([MYBUSINESS.CustomClasses.License]::IsActive($renewed,'customer-a',$key,$activeStart)) $true 'renewal preserves existing start'
    Check ([MYBUSINESS.CustomClasses.License]::IsActive($renewed,'customer-a',$key,$renewedEnd.AddSeconds(-1))) $true 'renewal extends existing expiry'
    Check ([MYBUSINESS.CustomClasses.License]::IsActive($renewed,'customer-a',$key,$renewedEnd)) $false 'renewed term expires on time'
    Check ([MYBUSINESS.CustomClasses.License]::IsActive('','customer-a',$key,$start)) $false 'missing token'
    Check ([MYBUSINESS.CustomClasses.License]::IsActive('not.a-license','customer-a',$key,$start)) $false 'malformed token'
} finally { Remove-Item -LiteralPath $tmp -Recurse -Force }
