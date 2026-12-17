$ErrorActionPreference = 'Stop'
$root = Resolve-Path (Join-Path $PSScriptRoot '../..')
$source = @(Get-ChildItem -LiteralPath $root -Recurse -File -Filter 'SubscriptionRegistry.cs' | Where-Object { $_.Directory.Name -eq 'CustomClasses' })
if ($source.Count -ne 1) { throw 'Could not find the subscription registry source.' }
$verifier = Join-Path $source[0].DirectoryName 'license.cs'
Add-Type -Path @($verifier, $source[0].FullName) -ReferencedAssemblies @('System.dll', 'System.Xml.dll', 'System.Core.dll')
if (-not [MYBUSINESS.CustomClasses.OwnerPortalAccess]::Allows($true,'true',$false,'42',42)) { throw 'Selected owner must be allowed.' }
if ([MYBUSINESS.CustomClasses.OwnerPortalAccess]::Allows($true,'true',$false,'42',41)) { throw 'Another employee must be blocked.' }
if ([MYBUSINESS.CustomClasses.OwnerPortalAccess]::Allows($true,'true',$false,'42',$null)) { throw 'Signed-out users must be blocked.' }
if ([MYBUSINESS.CustomClasses.OwnerPortalAccess]::Allows($false,'true',$false,'42',42)) { throw 'HTTP must be blocked.' }
if ([MYBUSINESS.CustomClasses.OwnerPortalAccess]::Allows($true,'false',$false,'42',42)) { throw 'Disabled portal must be blocked.' }
if ([MYBUSINESS.CustomClasses.OwnerPortalAccess]::Allows($true,'true',$true,'42',42)) { throw 'Customer deployments must be blocked.' }
if ([MYBUSINESS.CustomClasses.OwnerPortalAccess]::Allows($true,'true',$false,'bad',42)) { throw 'Invalid owner setup must be blocked.' }
'Passed: owner-only checks over HTTPS; fails closed for other accounts and customer deployments.'
$issuer = Join-Path $PSScriptRoot 'Issue-License.ps1'
$tmp = Join-Path ([IO.Path]::GetTempPath()) ([Guid]::NewGuid().ToString())
$null = New-Item -ItemType Directory -Path $tmp
$private = Join-Path $tmp 'private.xml'
$public = Join-Path $tmp 'public.xml'
try {
    & $issuer -GenerateKey -PrivateKeyPath $private -PublicKeyPath $public
    $key = Get-Content -Raw -LiteralPath $public
    $now = [DateTimeOffset]::Parse('2027-06-01T00:00:00Z')
    $empty = [MYBUSINESS.CustomClasses.SubscriptionRegistry]::Load($tmp,$key,$now)
    if ($empty.ActiveCount -ne 0 -or $empty.Terms.Count -ne 0) { throw 'Empty registry reported customers.' }

    & $issuer -PrivateKeyPath $private -CustomerId alpha -Months 1 -StartUtc '2027-05-15T00:00:00Z' -OutFile (Join-Path $tmp 'alpha.license')
    & $issuer -PrivateKeyPath $private -CustomerId beta -Months 2 -StartUtc '2027-05-01T00:00:00Z' -OutFile (Join-Path $tmp 'beta.license')
    & $issuer -PrivateKeyPath $private -CustomerId expired -Months 1 -StartUtc '2027-05-01T00:00:00Z' -OutFile (Join-Path $tmp 'expired.license')
    & $issuer -PrivateKeyPath $private -CustomerId future -Months 1 -StartUtc '2027-07-01T00:00:00Z' -OutFile (Join-Path $tmp 'future.license')
    Copy-Item -LiteralPath (Join-Path $tmp 'alpha.license') -Destination (Join-Path $tmp 'other.license')
    'invalid' | Set-Content -LiteralPath (Join-Path $tmp 'invalid.license')

    $registry = [MYBUSINESS.CustomClasses.SubscriptionRegistry]::Load($tmp,$key,$now)
    if ($registry.ActiveCount -ne 2 -or $registry.ExpiredCount -ne 1 -or $registry.UpcomingCount -ne 1 -or $registry.Terms.Count -ne 4 -or $registry.SkippedCount -ne 2) {
        throw 'Expected 2 active, 1 expired, 1 scheduled, and 2 excluded entries.'
    }
    if ($registry.Terms[0].CustomerId -ne 'expired') { throw 'Expected earliest expiration first.' }
    'Passed: empty registry, unique active customers, exact expiry, future starts, sorting and invalid records.'
} finally { Remove-Item -LiteralPath $tmp -Recurse -Force }
