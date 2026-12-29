# 切り替える前の状態に戻します。
param([string]$Game)
. (Join-Path $PSScriptRoot 'common.ps1')
$v = Find-Game $Game; Write-Host "ゲーム: $v"
Assert-Ready $v
$exe = "$v\gu_voice.exe"; $eng = "$v\gu_voice_engine.exe"; $prev = "$v\gu_voice_before_bridge.exe"; $cfg = "$v\gu_voice_bridge.cfg"
if ((Get-Kind $exe) -ne '試作') { Write-Host '自作エンジンの中継は入っていません。何も変えていません。'; exit 0 }
try {
  if ((Get-Kind $prev) -eq '読み置換') { Copy-Checked $prev $exe; Remove-Item -LiteralPath $prev; $to = '前に入れていた読み置換の中継' }
  elseif ((Get-Kind $eng) -eq '付属') { Copy-Checked $eng $exe; Remove-Item -LiteralPath $eng; $to = 'ゲーム付属の音声エンジン' }
  else { Stop-With '控えがありません。Steamの「ゲームファイルの整合性を確認」で元に戻せます。' }
  if (Test-Path -LiteralPath $cfg) { Remove-Item -LiteralPath $cfg }
  $mod = Get-ModDir $v   # 自分で置いた2つのファイルだけを消す
  if ((Test-Path -LiteralPath "$mod\mod.json") -and [IO.File]::ReadAllText("$mod\mod.json").Contains('"extra-voice"')) {
    foreach ($x in 'mod.json', 'README.md') { if (Test-Path -LiteralPath "$mod\$x") { Remove-Item -LiteralPath "$mod\$x" } }
    if (-not (Get-ChildItem -LiteralPath $mod -Force)) { Remove-Item -LiteralPath $mod }
  }
} catch { Stop-With "戻せませんでした: $($_.Exception.Message)`r`nSteamの「ゲームファイルの整合性を確認」で元に戻せます。" }
Write-Host "$to に戻しました。自分の辞書と設定は $root に残してあります。"
