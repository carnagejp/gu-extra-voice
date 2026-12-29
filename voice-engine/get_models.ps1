# 設定に合わせて、足りない音声モデルを用意します。前の版のものがあれば使い、なければダウンロードして中身を確かめます。
$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
$home1 = if ($env:EXTRA_VOICE_HOME) { $env:EXTRA_VOICE_HOME } else { Join-Path $env:USERPROFILE 'ExtraVoice' }
$model = ''; $clear = ''
foreach ($file in (Join-Path $PSScriptRoot 'settings.txt'), (Join-Path $home1 'engine_settings.txt')) {
  if (-not (Test-Path -LiteralPath $file)) { continue }
  $base = Split-Path $file
  foreach ($line in Get-Content -LiteralPath $file -Encoding UTF8) {
    if ($line -notmatch '^\s*(model|clear-model)\s*=\s*(.*?)\s*$') { continue }
    $value = $Matches[2]; $key = $Matches[1]
    if ($value -and $value -notmatch '^([A-Za-z]:|\\)') { $value = Join-Path $base $value }
    if ($key -eq 'model') { $model = $value } else { $clear = $value }
  }
}
if (-not $model) {
  $model = Join-Path $home1 'models\pdd2.gguf'
  if (-not (Test-Path -LiteralPath $model) -and (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'models\pdd2.gguf'))) { exit 0 }
}
$list = @(, @($model, 'Irodori-TTS-v5-Small-PDD-2step-GGUF/resolve/main/Irodori-TTS-1.3B-PDD-2step-v5-Q8_0.gguf', 'de80a83609274d9808ea59ddcafdf5ec6208b5e7c73aa273493a7b4250f59976', 1759669920, 'pdd2.gguf'))
if ($clear) { $list += , @($clear, 'Irodori-TTS-v5-Small-MF-GGUF/resolve/main/Irodori-TTS-1.3B-MF-v5-Q8_0.gguf', '4f490910588f6ca63165a397c822f7435d438830bbcbb68b36682c96b163d507', 1647491296, 'mf.gguf') }
try {
  foreach ($m in $list) {
    $to = $m[0]; if (Test-Path -LiteralPath $to) { continue }
    $dir = Split-Path $to; [void][IO.Directory]::CreateDirectory($dir)
    # 隣にある前の版のフォルダーに同じモデルがあれば、それを使う
    $old = Get-ChildItem -LiteralPath (Split-Path $PSScriptRoot) -Directory -Filter 'voice-engine-*' -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.FullName "models\$($m[4])" } |
      Where-Object { (Test-Path -LiteralPath $_) -and (Get-Item -LiteralPath $_).Length -eq $m[3] } | Select-Object -First 1
    $part = "$to.part"; if (Test-Path -LiteralPath $part) { Remove-Item -LiteralPath $part }
    $drive = New-Object IO.DriveInfo ([IO.Path]::GetPathRoot([IO.Path]::GetFullPath($to)))
    if ($drive.AvailableFreeSpace -lt $m[3] + 200MB) { throw "$($drive.Name) の空きが足りません（約2GB必要です）。engine_settings.txt の model で、別のドライブに置けます。" }
    if ($old) { Write-Host "前の版のモデルを写しています: $old"; Copy-Item -LiteralPath $old $part }
    else { Write-Host "$($m[4]) をダウンロードしています（約1.7GB。数分かかります）。"; Invoke-WebRequest -UseBasicParsing "https://huggingface.co/sakasegawa/$($m[1])" -OutFile $part }
    if ((Get-FileHash -LiteralPath $part -Algorithm SHA256).Hash -ne $m[2]) { Remove-Item -LiteralPath $part; throw 'モデルの中身が違います。もう一度実行してください。' }
    Move-Item -LiteralPath $part $to; Write-Host "モデルを用意しました: $to"
  }
} catch { Write-Host "モデルを用意できませんでした: $($_.Exception.Message)"; exit 1 }
exit 0
