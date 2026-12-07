$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)
function Invoke-Flutter {
    & flutter @args
    if ($LASTEXITCODE -ne 0) { throw "Flutter command failed: $args" }
}
Invoke-Flutter --version
Invoke-Flutter pub get
Invoke-Flutter analyze
Invoke-Flutter test --reporter expanded
Invoke-Flutter build windows --release
$release = Join-Path $PWD 'build\windows\x64\runner\Release'
New-Item -ItemType Directory -Force 'dist' | Out-Null
Copy-Item 'docs\Windows运行说明.txt' $release
# Bundle Microsoft's official runtime installer beside the app; the user may
# need it on a fresh Windows machine. Never auto-change firewall policy.
Invoke-WebRequest 'https://aka.ms/vs/17/release/vc_redist.x64.exe' -OutFile (Join-Path $release 'vc_redist.x64.exe')
Compress-Archive -Path "$release\*" -DestinationPath 'dist\neighbor-send-windows-x64.zip' -Force
Write-Host '已生成 dist\neighbor-send-windows-x64.zip。解压完整目录后运行 neighbor_send.exe。'
