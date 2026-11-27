[CmdletBinding(DefaultParameterSetName = "Sign")]
param(
    [Parameter(Mandatory, ParameterSetName = "Sign")]
    [string]$Path,

    [Parameter(Mandatory, ParameterSetName = "Check")]
    [switch]$CheckConfiguration
)

$ErrorActionPreference = "Stop"

$thumbprint = $env:GOJI_SIGN_CERT_THUMBPRINT
$signingLibrary = $env:GOJI_ARTIFACT_SIGNING_DLIB
$signingMetadata = $env:GOJI_ARTIFACT_SIGNING_METADATA
$signingArgs = @()

if ($signingLibrary -or $signingMetadata) {
    if ($thumbprint -or -not $signingLibrary -or -not $signingMetadata) {
        throw "Configure either GOJI_SIGN_CERT_THUMBPRINT or both Artifact Signing paths."
    }

    $signingArgs = @(
        "/dlib", (Get-Item -LiteralPath $signingLibrary).FullName,
        "/dmdf", (Get-Item -LiteralPath $signingMetadata).FullName
    )
    $timestampUrl = "http://timestamp.acs.microsoft.com"
} elseif ($thumbprint) {
    $thumbprint = ($thumbprint -replace "\s", "").ToUpperInvariant()
    if ($thumbprint -notmatch "^[A-F0-9]{40}$") {
        throw "GOJI_SIGN_CERT_THUMBPRINT must contain a certificate thumbprint."
    }

    $certificate = Get-Item -LiteralPath "Cert:\CurrentUser\My\$thumbprint" -ErrorAction SilentlyContinue
    if (-not $certificate -or -not $certificate.HasPrivateKey) {
        throw "No signing certificate with a private key was found in Cert:\CurrentUser\My."
    }

    $signingArgs = @("/sha1", $thumbprint)
    $timestampUrl = "http://timestamp.digicert.com"
} else {
    throw "Windows release signing is not configured. Set GOJI_SIGN_CERT_THUMBPRINT or the Artifact Signing paths."
}

if ($env:GOJI_SIGNTOOL_PATH) {
    $signTool = (Get-Item -LiteralPath $env:GOJI_SIGNTOOL_PATH).FullName
} else {
    $signTool = (Get-Command signtool.exe -CommandType Application -ErrorAction Stop).Source
}

if ($CheckConfiguration) {
    return
}

$target = Get-Item -LiteralPath $Path
if ($target.PSIsContainer) {
    $binaries = Get-ChildItem -LiteralPath $target.FullName -Recurse -File |
        Where-Object Extension -in ".exe", ".dll", ".sys"
} else {
    $binaries = @($target)
}

foreach ($binary in $binaries) {
    $signature = Get-AuthenticodeSignature -LiteralPath $binary.FullName
    if ($signature.Status -eq "Valid") {
        continue
    }
    if ($signature.Status -ne "NotSigned") {
        throw "Invalid existing signature on $($binary.FullName): $($signature.Status)."
    }

    Write-Host "Signing $($binary.Name)"
    & $signTool sign /fd SHA256 /tr $timestampUrl /td SHA256 @signingArgs $binary.FullName
    if ($LASTEXITCODE -ne 0) {
        throw "SignTool failed for $($binary.FullName) (exit code $LASTEXITCODE)."
    }

    $signature = Get-AuthenticodeSignature -LiteralPath $binary.FullName
    if ($signature.Status -ne "Valid" -or -not $signature.TimeStamperCertificate) {
        throw "Signature or timestamp verification failed for $($binary.FullName): $($signature.Status)."
    }
}
