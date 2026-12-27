#requires -Version 7.2
param([Parameter(Mandatory)][string]$Installer)

$ErrorActionPreference = 'Stop'
$setup = Get-Item -LiteralPath $Installer
$zip = $setup.FullName -replace '-setup\.exe$', '.zip'
$signer = (Get-AuthenticodeSignature $setup.FullName).SignerCertificate
if (!$signer -or !(Test-Path -LiteralPath $zip)) { throw 'Missing signer or matching ZIP' }

# 安装和卸载都会写当前用户的卸载记录，不干扰已安装的副本。
$key = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{85524E41-B348-4429-8C77-91C3E667DF09}_is1'
if (Test-Path -LiteralPath $key) { throw 'Esora is already installed for this user' }
$id = "Esora test $([guid]::NewGuid())"
$dir = Join-Path ([IO.Path]::GetTempPath()) $id
$group = Join-Path ([Environment]::GetFolderPath('Programs')) 'Esora'
if (Test-Path -LiteralPath "$group\絵空 Esora.lnk") { throw 'Existing Esora shortcut' }
$flags = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART')
$log = Join-Path (Split-Path $PSScriptRoot) 'build/installer-test.log'
$installFlags = $flags + @('/MERGETASKS="!desktopicon"', ('/DIR="' + $dir + '"'), ('/LOG="' + $log + '"'))
$uninstaller = "$dir\unins000.exe"
$portable = "$dir portable"
try {
    foreach ($pass in 1, 2) {
        $installArgs = if ($pass -eq 1) { $installFlags } else { $installFlags + '/ESORAUPDATE=1' }
        $p = Start-Process -FilePath $setup.FullName -ArgumentList $installArgs -WindowStyle Hidden -Wait -PassThru
        if ($p.ExitCode -ne 0) { throw "Install exited with $($p.ExitCode)" }
        if (!(Test-Path -LiteralPath $key) -or !(Test-Path -LiteralPath "$group\絵空 Esora.lnk")) {
            Get-Content -LiteralPath $log -Tail 32
            throw "Missing uninstall registration or shortcut: $key, $group"
        }
        foreach ($path in "$dir\esora.exe", $uninstaller) {
            $sig = Get-AuthenticodeSignature -LiteralPath $path
            if ($sig.SignerCertificate.Thumbprint -ne $signer.Thumbprint -or $sig.Status -eq 'HashMismatch') {
                throw "Unexpected signature on $path"
            }
        }
        $archive = [IO.Compression.ZipFile]::OpenRead($zip)
        try {
            foreach ($entry in $archive.Entries) {
                if (!$entry.Name) { continue }
                $stream = $entry.Open()
                try { $expected = (Get-FileHash -InputStream $stream).Hash } finally { $stream.Dispose() }
                if ((Get-FileHash -LiteralPath (Join-Path $dir $entry.FullName)).Hash -ne $expected) {
                    throw "Content mismatch: $($entry.FullName)"
                }
            }
            Write-Host "Install pass $pass verified $($archive.Entries.Count) entries and signed executables"
        } finally { $archive.Dispose() }
        foreach ($package in 'flutter_scene', 'flutter_vrm') {
            $oldAssets = Join-Path $dir "data\flutter_assets\packages\$package"
            if (Test-Path -LiteralPath $oldAssets) { throw "Obsolete assets after install pass $pass - $package" }
            if ($pass -eq 1) {
                New-Item -ItemType Directory -Path $oldAssets -Force | Out-Null
                Set-Content -LiteralPath "$oldAssets\old.shaderbundle" -Value 'old version'
            }
        }
        if ($pass -eq 1) { Set-Content -LiteralPath "$dir\LICENSE" -Value 'test replacement' }
    }
    # 安装版和免安装版并存。更新后者不能转成安装版或改写前者的卸载位置。
    [IO.Compression.ZipFile]::ExtractToDirectory($zip, $portable)
    Set-Content -LiteralPath "$portable\LICENSE" -Value 'test replacement'
    $portableArgs = $flags + @('/ESORAUPDATE=1', ('"/DIR=' + $portable + '"'))
    $p = Start-Process -FilePath $setup.FullName -ArgumentList $portableArgs -WindowStyle Hidden -Wait -PassThru
    $registered = (Get-ItemProperty -LiteralPath $key).InstallLocation.TrimEnd('\')
    if ($p.ExitCode -ne 0 -or $registered -ne $dir -or (Test-Path -LiteralPath "$portable\unins000.exe") -or
        (Get-FileHash -LiteralPath "$portable\LICENSE").Hash -ne (Get-FileHash -LiteralPath "$dir\LICENSE").Hash) {
        throw 'Portable update failed or changed the installed copy'
    }
    Write-Host 'Portable update verified'
} finally {
    if ((Test-Path -LiteralPath $portable) -and
        (Resolve-Path -LiteralPath $portable).Path -eq (Join-Path ([IO.Path]::GetTempPath()) "$id portable")) {
        Remove-Item -LiteralPath $portable -Recurse -Force
    }
    if (Test-Path -LiteralPath $uninstaller) {
        $p = Start-Process -FilePath $uninstaller -ArgumentList $flags -WindowStyle Hidden -Wait -PassThru
        if ($p.ExitCode -ne 0) { throw "Uninstall exited with $($p.ExitCode)" }
    }
}
if ((Test-Path -LiteralPath $key) -or (Test-Path -LiteralPath $dir) -or (Test-Path -LiteralPath "$group\絵空 Esora.lnk")) {
    throw 'Incomplete uninstall'
}
Write-Host 'Uninstall verified'
