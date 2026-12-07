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
$app = Start-Process (Join-Path $release 'neighbor_send.exe') -WorkingDirectory $release -PassThru
try {
    $ready = $false
    for ($attempt = 0; $attempt -lt 30; $attempt++) {
        if ($app.HasExited) { throw 'Windows application exited during launch verification' }
        try {
            $info = Invoke-RestMethod 'http://127.0.0.1:53318/neighbor/v1/info' -TimeoutSec 2 -NoProxy
            $owner = Get-NetTCPConnection -LocalPort 53318 -State Listen -ErrorAction Stop
            if ($info.app -eq 'neighbor-send' -and $owner.OwningProcess -contains $app.Id) {
                $ready = $true
                break
            }
        } catch { Start-Sleep -Seconds 1 }
    }
    if (-not $ready) { throw 'Windows application did not start its receiving service' }
    Write-Host 'Windows native application launched and its receiving API responded.'
} finally {
    if (-not $app.HasExited) { Stop-Process -Id $app.Id -Force }
}
# Bundle Microsoft's official runtime installer beside the app; the user may
# need it on a fresh Windows machine. Never auto-change firewall policy.
Invoke-WebRequest 'https://aka.ms/vs/17/release/vc_redist.x64.exe' -OutFile (Join-Path $release 'vc_redist.x64.exe')
Compress-Archive -Path "$release\*" -DestinationPath 'dist\neighbor-send-windows-x64.zip' -Force
Write-Host '已生成 dist\neighbor-send-windows-x64.zip。解压完整目录后运行 neighbor_send.exe。'
