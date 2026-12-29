# switch_on、switch_back、build_and_test で共通の部分。
$ErrorActionPreference = 'Stop'
function Stop-With($m) { Write-Host $m; exit 1 }
# 版を新しくしても残るもの（辞書、声の割り当て、覚えた場所）と、記録、組み立てたものの置き場所
$root = if ($env:EXTRA_VOICE_HOME) { $env:EXTRA_VOICE_HOME } else { Join-Path $env:USERPROFILE 'ExtraVoice' }
$user = Join-Path $root 'gu'
try { [void][IO.Directory]::CreateDirectory($user) } catch { Stop-With "フォルダーを作れません: $user" }
$memo = Join-Path $user 'bridge_settings.txt'
$utf8 = New-Object Text.UTF8Encoding $false

function Get-Value($file, $key) {
  if (-not $file -or -not (Test-Path -LiteralPath $file)) { return '' }
  foreach ($x in [IO.File]::ReadAllLines($file)) { $i = $x.IndexOf('='); if ($i -gt 0 -and $x.Substring(0, $i).Trim() -eq $key) { return $x.Substring($i + 1).Trim() } }
  ''
}
function Set-Memo($key, $value) {
  $rest = @(); if (Test-Path -LiteralPath $memo) { $rest = @([IO.File]::ReadAllLines($memo) | Where-Object { $_ -notlike "$key=*" }) }
  [IO.File]::WriteAllLines($memo, [string[]]($rest + "$key=$value"), $utf8)
}

# ゲームのフォルダー、その中のどこか、gu_voice.exe そのもの、のどれを渡されても、声のフォルダーを返す
function Find-Voice($p) {
  $p = "$p".Trim().Trim('"').TrimEnd('\'); if (-not $p -or $p.IndexOfAny([IO.Path]::GetInvalidPathChars()) -ge 0) { return '' }
  while ($p) {
    foreach ($x in $p, "$p\Speech\Voice") { if (Test-Path -LiteralPath "$x\gu_voice.exe" -PathType Leaf) { return $x } }
    try { $p = [IO.Path]::GetDirectoryName($p) } catch { return '' }
  }
  ''
}
function Find-Game($given) {
  if ($given) { $given = $given.Trim().Trim('"'); $v = Find-Voice $given; if (-not $v) { Stop-With "ここにはゲームの声のファイルが見つかりません: $given" }; Set-Memo 'game' $v; return $v }
  $v = Get-Value $memo 'game'; if ($v -and (Test-Path -LiteralPath "$v\gu_voice.exe")) { return $v }
  $steam = @()
  foreach ($k in @('HKCU:\Software\Valve\Steam', 'SteamPath'), @('HKLM:\SOFTWARE\WOW6432Node\Valve\Steam', 'InstallPath'), @('HKLM:\SOFTWARE\Valve\Steam', 'InstallPath')) {
    $x = (Get-ItemProperty -Path $k[0] -ErrorAction SilentlyContinue).($k[1]); if ($x) { $steam += $x.Replace('/', '\') }
  }
  $library = @($steam)
  foreach ($s in $steam) {
    $vdf = "$s\steamapps\libraryfolders.vdf"
    if (Test-Path -LiteralPath $vdf) { foreach ($m in [regex]::Matches([IO.File]::ReadAllText($vdf), '"path"\s+"([^"]+)"')) { $library += $m.Groups[1].Value.Replace('\\', '\') } }
  }
  foreach ($s in $library | Select-Object -Unique) {
    $x = "$s\steamapps\common\Galaxy Unwritten\Speech\Voice"
    if (Test-Path -LiteralPath "$x\gu_voice.exe") { Set-Memo 'game' $x; return $x }
  }
  Write-Host 'Galaxy Unwritten の場所が自動では見つかりませんでした。'
  Write-Host 'ゲームのフォルダーをこの画面に落とすか、場所を書いて Enter を押してください（Steamの「管理」の「ローカルファイルを閲覧」で開けます）。'
  for ($i = 0; $i -lt 3; $i++) {
    $v = Find-Voice (Read-Host '場所'); if ($v) { Set-Memo 'game' $v; return $v }
    Write-Host 'そこには Speech\Voice\gu_voice.exe が見つかりません。'
  }
  Stop-With '場所が分からないため、何も変えていません。'
}

# 隣のフォルダーのいちばん新しいエンジン。なければ、最後に動いたエンジン
function Find-Engine {
  $near = Get-ChildItem -LiteralPath (Split-Path $PSScriptRoot) -Directory -Filter 'voice-engine-*' |
    Where-Object { (Test-Path -LiteralPath "$($_.FullName)\voice_engine.exe") -and (Test-Path -LiteralPath "$($_.FullName)\settings.bat") } |
    Sort-Object { $n = $null; if ([version]::TryParse(($_.Name -replace '^voice-engine-', ''), [ref]$n)) { $n } else { [version]'0.0' } } | Select-Object -Last 1
  if ($near) { return "$($near.FullName)\voice_engine.exe" }
  $last = Join-Path $root 'engine_path.txt'
  if (Test-Path -LiteralPath $last) { $x = [IO.File]::ReadAllText($last).Trim(); if ($x -and (Test-Path -LiteralPath $x)) { return $x } }
  Stop-With '音声エンジンが見つかりません。voice-engine のフォルダーをこのフォルダーの隣に置くか、エンジンの start.bat を一度開いてください。何も変えていません。'
}
# 目印のMODの置き場所と、ゲームのMod画面で選んだON/OFFの記録（EXTRA_VOICE_PROFILE は試験用）
function Get-ModDir($v) { Join-Path (Split-Path (Split-Path $v)) 'GalaxyUnwritten\Mods\ExtraVoice' }
function Get-Profile { if ($env:EXTRA_VOICE_PROFILE) { $env:EXTRA_VOICE_PROFILE } else { Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'GalaxyUnwritten\Saved\Mods\profile.json' } }
function Get-Url { $n = Get-Value (Join-Path $root 'engine_settings.txt') 'port'; if (-not $n) { $n = '50031' }; "http://127.0.0.1:$n" }

function Get-Kind($p) {
  if (-not (Test-Path -LiteralPath $p)) { return 'なし' }
  $t = (Get-Item -LiteralPath $p).VersionInfo.FileDescription
  if ($t -like 'gu_voice relay (VOICEVOX*') { '試作' } elseif ($t -like 'gu_voice relay*') { '読み置換' } else { '付属' }
}
function Copy-Checked($a, $b) {
  Copy-Item -LiteralPath $a $b -Force
  if ((Get-FileHash -LiteralPath $a).Hash -ne (Get-FileHash -LiteralPath $b).Hash) { throw "正しく写せませんでした: $b" }
}
function Assert-Ready($v) {
  if (Get-Process 'SpaceFreelancer-Win64-Shipping', 'gu_voice', 'gu_voice_engine' -ErrorAction SilentlyContinue) { Stop-With 'ゲームか音声エンジンが動いています。ゲームを終了してからもう一度実行してください。' }
  $t = "$v\gu_voice_write_test.tmp"
  try { [IO.File]::WriteAllText($t, ''); [IO.File]::Delete($t) }
  catch { Stop-With "ゲームのフォルダーに書き込めません: $v`r`nこの .bat を右クリックし、「管理者として実行」を選ぶと書き込める場合があります。何も変えていません。" }
}
