# 今の中継の控えを取り、自作エンジンの中継に切り替えます。
param([string]$Game)
. (Join-Path $PSScriptRoot 'common.ps1')
$v = Find-Game $Game; Write-Host "ゲーム: $v"
Assert-Ready $v
$exe = "$v\gu_voice.exe"; $eng = "$v\gu_voice_engine.exe"; $prev = "$v\gu_voice_before_bridge.exe"; $cfg = "$v\gu_voice_bridge.cfg"
$kind = Get-Kind $exe
if ($kind -ne '付属' -and (Get-Kind $eng) -ne '付属') { Stop-With 'ゲーム付属の音声エンジンが見つかりません。Steamの「ゲームファイルの整合性を確認」で戻してから、もう一度実行してください。何も変えていません。' }

$engine = Find-Engine; Write-Host "音声エンジン: $engine"
# モデルを用意する（初回だけ時間がかかる）。前の版のエンジンが動いていたら止める
& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path (Split-Path $engine) 'get_models.ps1'); if ($LASTEXITCODE -ne 0) { Stop-With '何も変えていません。' }
Start-Process -FilePath $engine -ArgumentList 'stop' -WindowStyle Hidden -Wait

# 前の版で使っていた自分の辞書と声の割り当てを、利用者のフォルダーへ引き継ぐ
$my = Join-Path $user 'my_dict.tsv'; $myVoices = Join-Path $user 'my_voices.tsv'
$old = Get-Value $cfg 'mydict'
if ($old -and $old -ne $my -and (Test-Path -LiteralPath $old)) {
  if (-not (Test-Path -LiteralPath $my)) { Copy-Item -LiteralPath $old $my; Write-Host "前の版から自分の辞書を引き継ぎました: $old" }
  else {
    Write-Host '前の版の自分の辞書を、今の辞書に統合します。'
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'dict\dict.ps1') merge $old   # 2 は、読みの食い違いがあったという意味
    if (0, 2 -notcontains $LASTEXITCODE) { Stop-With '前の辞書を統合できませんでした。何も切り替えていません。' }
  }
}
if (-not (Test-Path -LiteralPath $myVoices)) {
  $text = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'my_voices_template.tsv'))
  $old = Get-Value $cfg 'voices'
  if ($old -and (Test-Path -LiteralPath $old) -and (Get-Value $cfg 'url') -like '*:50031') {
    $rows = { param($f) [IO.File]::ReadAllLines($f) | Where-Object { $_ -and $_ -notlike '#*' } | ForEach-Object { $_.TrimEnd() } }
    $base = @(& $rows (Join-Path $PSScriptRoot 'voices.tsv')) + @(& $rows (Join-Path $PSScriptRoot 'voices_0.5.tsv'))   # 0.5までの配布元の表と同じ行は、変えたものではない
    $changed = @(& $rows $old | Where-Object { $base -notcontains $_ })
    if ($changed) { $text += ($changed -join "`r`n") + "`r`n"; Write-Host "前の版から、変えてあった声の割り当て $($changed.Count) 行を引き継ぎました。" }
  }
  [IO.File]::WriteAllText($myVoices, $text, $utf8)
}

& powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'build_and_test.ps1') -Game $v
if ($LASTEXITCODE -ne 0) { Stop-With '中継が動かないため、切り替えません。ゲームのファイルは変えていません。' }
try {
  # 付属のものは gu_voice_engine.exe として残す。ゲームの更新で新しくなっていたら、控えも新しくする
  if ($kind -eq '付属') {
    Copy-Checked $exe $eng
    # 前に使っていた読み置換の中継の控えが残っていると、switch_back がそちらへ戻してしまうので、名前を変えて残す
    if (Test-Path -LiteralPath $prev) { Move-Item -LiteralPath $prev "$v\gu_voice_before_bridge_$(Get-Date -Format yyyyMMdd_HHmmss).exe" }
  } elseif ($kind -eq '読み置換') { Copy-Checked $exe $prev }
  $lines = "dir=$user\log", "dict=$PSScriptRoot\dict\base_dict.tsv", "mydict=$my", "voices=$PSScriptRoot\voices.tsv", "myvoices=$myVoices", "lines=$PSScriptRoot\lines.tsv", "profile=$(Get-Profile)", "url=$(Get-Url)", "engine=$engine", 'wav=1', 'keep=200', "invite=$(if ((Get-Value $memo 'invite') -eq '0') { 0 } else { 1 })"
  [IO.File]::WriteAllLines($cfg, [string[]]$lines, $utf8)
  Copy-Checked (Join-Path $user 'build\gu_voice.exe') $exe
} catch { Stop-With "切り替えの途中で失敗しました: $($_.Exception.Message)`r`nswitch_back.bat で元に戻せます。" }
# ゲームのMod画面に出す目印のMOD。置けなくても声は切り替わる
try {
  $mod = Get-ModDir $v; [void][IO.Directory]::CreateDirectory($mod)
  foreach ($x in Get-ChildItem -LiteralPath (Join-Path $PSScriptRoot 'mod\ExtraVoice') -File) { Copy-Checked $x.FullName (Join-Path $mod $x.Name) }
  Write-Host 'ゲームのMod画面の「エキストラボイス」で、ON/OFFを選べます。'
} catch { Write-Host "Mod画面の目印を置けませんでした（声は使えます）: $($_.Exception.Message)" }
Write-Host '切り替えました。このままゲームを始めてください。音声エンジンは自動で起動し、使い終わると自動で止まります。'
