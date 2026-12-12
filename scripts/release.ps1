#requires -Version 7.2
[CmdletBinding()]
param(
    [switch]$PackageOnly,
    [string]$Tag
)

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot
Set-Location -LiteralPath $root

function Invoke-Checked([string]$Program, [string[]]$Arguments) {
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) { throw "$Program exited with $LASTEXITCODE" }
}

function Get-InnoCompiler {
    $tools = New-Item -ItemType Directory -Force -Path 'build/tools'
    $dir = Join-Path $tools.FullName 'inno-7.1.1'
    $compiler = Join-Path $dir 'ISCC.exe'
    if (Test-Path -LiteralPath $compiler) { return $compiler }

    $file = Join-Path $tools.FullName 'innosetup-7.1.1-x64.exe'
    $url = 'https://github.com/jrsoftware/issrc/releases/download/is-7_1_1/innosetup-7.1.1-x64.exe'
    Invoke-WebRequest $url -OutFile $file -MaximumRetryCount 2
    if ((Get-FileHash $file).Hash -ne '8a5a6711c3766a6e5fb74f280ba0e3551e719ce94538d901fdbd1f8f9920b3f0') {
        throw 'Invalid Inno Setup installer checksum'
    }
    $params = @('/PORTABLE=1', '/CURRENTUSER', '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/NOICONS', ('/DIR="' + $dir + '"'))
    $process = Start-Process $file -ArgumentList $params -WindowStyle Hidden -Wait -PassThru
    if ($process.ExitCode -ne 0 -or !(Test-Path $compiler)) { throw 'Could not install Inno Setup' }
    return $compiler
}

function Get-EsoraCertificate {
    # 本机复用个人证书库中的签名密钥。GitHub 托管机每次都在新环境中创建密钥。
    $subject = if ($env:GITHUB_ACTIONS -eq 'true') { 'CN=Esora (GitHub Actions)' } else { 'CN=Esora (suzuka-suzuka)' }
    $cert = Get-ChildItem Cert:\CurrentUser\My -CodeSigningCert |
        Where-Object { $_.Subject -eq $subject -and $_.HasPrivateKey -and $_.NotAfter -gt (Get-Date).AddDays(30) } |
        Sort-Object NotAfter -Descending | Select-Object -First 1
    if ($cert) { return $cert }
    $options = @{
        Subject = $subject
        Type = 'CodeSigningCert'
        CertStoreLocation = 'Cert:\CurrentUser\My'
        KeyAlgorithm = 'RSA'
        KeyLength = 3072
        KeyExportPolicy = 'NonExportable'
        HashAlgorithm = 'SHA256'
        NotAfter = (Get-Date).AddYears(3)
    }
    return New-SelfSignedCertificate @options
}

$spec = Get-Content pubspec.yaml -Raw
if ($spec -notmatch '(?m)^version:\s*(\d+\.\d+\.\d+)\+(\d+)\s*$') { throw 'Expected version: x.y.z+build' }
$version = $Matches[1]
$fileVersion = "$version.$($Matches[2])"
if ($Tag -and $Tag -cne "v$version") { throw "Tag $Tag does not match v$version" }
if (!(Get-Content lib/app/version.dart -Raw).Contains("const appVersion = '$version';")) {
    throw 'Update lib/app/version.dart to match pubspec.yaml'
}

if (!$PackageOnly) {
    Invoke-Checked flutter @('pub', 'get', '--enforce-lockfile')
    Invoke-Checked flutter @('analyze', '--no-pub')
    Invoke-Checked flutter @('test', '--no-pub', '--reporter', 'expanded')
    Invoke-Checked flutter @('build', 'windows', '--release', '--no-pub')
}

$release = Join-Path $root 'build/windows/x64/runner/Release'
$exe = Get-Item -LiteralPath "$release/esora.exe"
if ($exe.VersionInfo.FileVersionRaw.ToString() -ne $fileVersion) { throw 'Executable version mismatch' }
$compiler = Get-InnoCompiler
$signTool = Get-ChildItem "$([Environment]::GetFolderPath('ProgramFilesX86'))\Windows Kits\10\bin\*\x64\signtool.exe" |
    Sort-Object { [version]$_.Directory.Parent.Name } -Descending | Select-Object -First 1
if (!$signTool) { throw 'Install Windows SDK signing tools' }
$cert = Get-EsoraCertificate
Write-Host "Signer $($cert.Subject) SHA-256 $($cert.GetCertHashString('SHA256'))"

# 在单独的目录签名，保留 Flutter 原始构建结果。
$bundle = (New-Item -ItemType Directory -Path "build/bundle-$([guid]::NewGuid())").FullName
foreach ($name in 'esora.exe', 'data', 'LICENSE', 'licenses') {
    Copy-Item -LiteralPath "$release/$name" -Destination $bundle -Recurse
}
# 部分 Flutter 构建只把原生资源清单写到 data/flutter_assets 里。
if (Test-Path -LiteralPath "$release/native_assets.json") {
    Copy-Item -LiteralPath "$release/native_assets.json" -Destination $bundle
}
Copy-Item "$release/*.dll" -Destination $bundle
foreach ($name in 'data/app.so', 'data/icudtl.dat', 'data/flutter_assets/NOTICES.Z', 'flutter_windows.dll',
    'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll') {
    if (!(Test-Path -LiteralPath "$bundle/$name")) { throw "Missing $name" }
}

$dist = (New-Item -ItemType Directory -Force -Path "build/dist/v$version").FullName
$base = "Esora-v$version-windows-x64"
$zip = "$dist/$base.zip"
$setup = "$dist/$base-setup.exe"
Invoke-Checked $signTool.FullName @('sign', '/fd', 'SHA256', '/sha1', $cert.Thumbprint, "$bundle\esora.exe")
$signCommand = '$q' + $signTool.FullName + '$q sign /fd SHA256 /sha1 ' + $cert.Thumbprint + ' $f'
Invoke-Checked $compiler @('--no-ide-signtools', "--signtool=esora=$signCommand", "--output-dir=$dist",
    "--define=AppVersion=$version", "--define=FileVersion=$fileVersion", "--define=BundleDir=$bundle",
    'installer/esora.iss')

foreach ($path in "$bundle/esora.exe", $setup) {
    $sig = Get-AuthenticodeSignature -LiteralPath $path
    if ($sig.SignerCertificate.Thumbprint -ne $cert.Thumbprint -or $sig.Status -eq 'HashMismatch') {
        throw "Invalid signature on $path"
    }
}
if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip }
[IO.Compression.ZipFile]::CreateFromDirectory($bundle, $zip)

$checksums = foreach ($path in $setup, $zip) {
    '{0}  {1}' -f (Get-FileHash -LiteralPath $path).Hash.ToLowerInvariant(), (Split-Path $path -Leaf)
}
[IO.File]::WriteAllText("$dist/SHA256SUMS.txt", ($checksums -join "`n") + "`n", [Text.Encoding]::ASCII)
$checksums
Write-Host "Output: $dist"

$buildDir = (Resolve-Path -LiteralPath "$root/build").Path
if ((Split-Path $bundle) -eq $buildDir -and (Split-Path $bundle -Leaf) -match '^bundle-[0-9a-f-]{36}$') {
    Remove-Item -LiteralPath $bundle -Recurse -Force
}
