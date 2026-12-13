# 生成 Android 正式版签名密钥，并写好 android/key.properties（这个文件不进仓库）。
# 密码只在这个窗口里输入，脚本不显示、不保存到别处。Windows PowerShell 5.1 和 PowerShell 7 都能跑。
[CmdletBinding()]
param(
    [string]$KeyStore = 'D:\dev\esora-signing\esora-release.jks',
    [string]$Alias = 'esora',
    [string]$JavaHome = $(if ($env:JAVA_HOME) { $env:JAVA_HOME } else { 'D:\java' })
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$props = Join-Path $root 'android\key.properties'
$keytool = Join-Path $JavaHome 'bin\keytool.exe'

if (Test-Path -LiteralPath $KeyStore) {
    throw "已经有 $KeyStore 了，不要覆盖：换了签名，已经装了 Esora 的手机就收不到更新。"
}
if (Test-Path -LiteralPath $props) { throw "已经有 $props 了。" }
if (-not (Test-Path -LiteralPath $keytool)) { throw "找不到 $keytool，用 -JavaHome 指定 JDK 目录。" }

function Read-Secret([string]$Prompt) {
    $secure = Read-Host -Prompt $Prompt -AsSecureString
    $ptr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
    finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
}

# .properties 文件按 ISO-8859-1 读：反斜杠要转义，非 ASCII 字符写成 \uXXXX。
function ConvertTo-PropertyValue([string]$Value) {
    $out = New-Object System.Text.StringBuilder
    foreach ($ch in $Value.ToCharArray()) {
        $code = [int]$ch
        if ($ch -eq '\') { [void]$out.Append('\\') }
        elseif ($code -lt 32 -or $code -gt 126) { [void]$out.Append(('\u{0:x4}' -f $code)) }
        else { [void]$out.Append($ch) }
    }
    $text = $out.ToString()
    if ($text.StartsWith(' ')) { $text = '\' + $text }
    return $text
}

Write-Host ''
Write-Host '给 Esora 的 Android 正式版生成签名密钥。'
Write-Host "密钥文件：$KeyStore"
Write-Host '密钥文件和密码都要备份好：丢了以后就没法给已经装了 Esora 的手机发更新。'
Write-Host ''
while ($true) {
    $password = Read-Secret '设一个签名密码（至少 6 位，输入时不显示）'
    if ($password.Length -lt 6) { Write-Host '太短了，至少 6 位。'; continue }
    $again = Read-Secret '再输一遍'
    if ($password -ceq $again) { break }
    Write-Host '两次不一样，重新输入。'
}

New-Item -ItemType Directory -Force -Path (Split-Path -Parent $KeyStore) | Out-Null
$env:ESORA_SIGNING_PASSWORD = $password
try {
    & $keytool -genkeypair -keystore $KeyStore -storetype PKCS12 -alias $Alias `
        -keyalg RSA -keysize 4096 -validity 10000 -dname 'CN=Esora, O=Esora' `
        -storepass:env ESORA_SIGNING_PASSWORD -keypass:env ESORA_SIGNING_PASSWORD
    if ($LASTEXITCODE -ne 0) { throw "keytool 出错了（退出码 $LASTEXITCODE）。" }
}
finally {
    Remove-Item Env:ESORA_SIGNING_PASSWORD -ErrorAction SilentlyContinue
}

$escaped = ConvertTo-PropertyValue $password
$lines = @(
    '# Android 正式版签名（scripts/new-android-key.ps1 生成）。不要提交，不要发给别人。'
    ('storeFile=' + ($KeyStore -replace '\\', '/'))
    ('storePassword=' + $escaped)
    ('keyAlias=' + $Alias)
    ('keyPassword=' + $escaped)
)
# 注释里的中文也转成 \uXXXX，整个文件只有 ASCII。
$ascii = $lines | ForEach-Object { if ($_.StartsWith('#')) { '#' + (ConvertTo-PropertyValue $_.Substring(1)) } else { $_ } }
[IO.File]::WriteAllLines($props, [string[]]$ascii, [Text.Encoding]::ASCII)

Write-Host ''
Write-Host '好了。'
Write-Host "  密钥文件：$KeyStore"
Write-Host "  签名配置：$props"
Write-Host '请妥善备份密钥文件和密码，不要将它们提交到仓库。'
