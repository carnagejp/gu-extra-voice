# 1回で導入する。利用者のフォルダーに写してから切り替えるので、展開したフォルダーは後で消せる。
param([string]$Game)
. (Join-Path $PSScriptRoot 'common.ps1')
$v = Find-Game $Game
$busy = { Get-Process 'SpaceFreelancer-Win64-Shipping', 'gu_voice', 'gu_voice_engine' -ErrorAction SilentlyContinue }
if (& $busy) { Write-Host 'ゲームが動いています。ゲームを終了すると、自動で続けます。'; while (& $busy) { Start-Sleep -Seconds 2 }; Start-Sleep -Seconds 2 }
$engine = Find-Engine
$app = Join-Path $root 'app'; $here = Split-Path $engine; $bridge = Join-Path $app (Split-Path $PSScriptRoot -Leaf)
if ($PSScriptRoot -ne $bridge) {
  Start-Process -FilePath $engine -ArgumentList 'stop' -WindowStyle Hidden -Wait   # 動いているエンジンは上書きできない
  try {
    [void][IO.Directory]::CreateDirectory($app)
    foreach ($from in $PSScriptRoot, $here) {
      $to = Join-Path $app (Split-Path $from -Leaf); if ($from -eq $to) { continue }
      [void][IO.Directory]::CreateDirectory($to)
      Get-ChildItem -LiteralPath $from -Force | ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination $to -Recurse -Force }
    }
    foreach ($x in 'install.bat', 'uninstall.bat') { $f = Join-Path (Split-Path $PSScriptRoot) $x; if (Test-Path -LiteralPath $f) { Copy-Item -LiteralPath $f $app -Force } }
  } catch { Stop-With "ファイルを写せませんでした: $($_.Exception.Message)`r`nゲームのファイルは変えていません。" }
}
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $bridge 'switch_on.ps1') -Game $v
if ($LASTEXITCODE -ne 0) { exit 1 }
$line = "`"$user\gu_start.exe`" %command%"
Write-Host ''
Write-Host '導入が終わりました。展開したフォルダーは消してもかまいません。'
Write-Host "外すときは $app の uninstall.bat を開いてください。"
Write-Host ''
Write-Host '【任意】ゲームが更新されても自動で付け直すには（Steamから起動しての動作は未確認です）、Steamでゲームを右クリックし、'
Write-Host '「プロパティ」の「起動オプション」に次の1行を貼ってください（すでに何か書いてある場合は消さずに、その前に貼って空白で区切ります）。'
Write-Host "  $line"
Write-Host 'この行を残したまま ExtraVoice のフォルダーを消すと、ゲームが起動しなくなります。消す前に、必ずこの行を外してください。'
if (-not $env:EXTRA_VOICE_HOME) { try { Set-Clipboard -Value $line; Write-Host 'この1行はコピー済みです。そのまま貼り付けられます。' } catch { } }
