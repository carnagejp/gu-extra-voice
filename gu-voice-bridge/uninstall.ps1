# 声を元に戻し、Mod画面の目印を消す。
param([string]$Game)
. (Join-Path $PSScriptRoot 'common.ps1')
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'switch_back.ps1') @(if ($Game) { '-Game', $Game })
if ($LASTEXITCODE -ne 0) { exit 1 }
if (Test-Path -LiteralPath "$user\gu_start.exe") {
  Write-Host ''
  Write-Host "Steamの起動オプションに gu_start.exe の行を貼っていた場合は、先にその行を消してください。残したまま $root を消すと、ゲームが起動しなくなります。"
}
