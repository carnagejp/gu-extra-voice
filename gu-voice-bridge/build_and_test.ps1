# 中継をこのPCで組み立て、ゲームの代わりに1行だけ読ませて確かめます。ゲームのフォルダーには書き込みません。
param([string]$Game)
. (Join-Path $PSScriptRoot 'common.ps1')
$v = Find-Game $Game
$csc = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
if (-not (Test-Path -LiteralPath $csc)) { Stop-With ".NET Framework 4 が見つからないため、組み立てられません: $csc" }
$engine = Find-Engine
Write-Host '音声エンジンを起動しています。'
& $engine start; if ($LASTEXITCODE -ne 0) { Stop-With '音声エンジンが起動しません。上の説明か、記録のファイルを見てください。' }
$out = Join-Path $user 'build'; [void][IO.Directory]::CreateDirectory($out)
$mine = Join-Path $out 'gu_voice.exe'; if (Test-Path -LiteralPath $mine) { Remove-Item -LiteralPath $mine }
& $csc /nologo /codepage:65001 /optimize+ /target:winexe /platform:x64 /nowarn:414 /r:System.Web.Extensions.dll /r:System.Windows.Forms.dll "/out:$mine" "$PSScriptRoot\relay_voicevox.cs" "$PSScriptRoot\invite.cs"
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $mine)) { Stop-With '組み立てに失敗しました。' }
& $csc /nologo /codepage:65001 /optimize+ /target:winexe /platform:x64 "/out:$user\gu_start.exe" "$PSScriptRoot\gu_start.cs"
if ($LASTEXITCODE -ne 0) { Stop-With '付け直しの道具を組み立てられませんでした。' }
$real = "$v\gu_voice.exe"; if ((Get-Kind $real) -ne '付属') { $real = "$v\gu_voice_engine.exe" }
Copy-Item -LiteralPath $real (Join-Path $out 'gu_voice_engine.exe') -Force
Get-ChildItem -LiteralPath $v -Filter *.dll | ForEach-Object { Copy-Item -LiteralPath $_.FullName $out -Force }
$log = Join-Path $out 'log'
$lines = "dir=$log", "dict=$PSScriptRoot\dict\base_dict.tsv", "mydict=$user\my_dict.tsv", "voices=$PSScriptRoot\voices.tsv", "myvoices=$user\my_voices.tsv", "lines=$PSScriptRoot\lines.tsv", "url=$(Get-Url)", "engine=$engine", 'wav=1', 'keep=20', 'invite=0'
[IO.File]::WriteAllLines((Join-Path $out 'gu_voice_bridge.cfg'), [string[]]$lines, $utf8)
try { [Console]::InputEncoding = New-Object Text.UTF8Encoding $false } catch { } # no BOM before the first line
$si = New-Object Diagnostics.ProcessStartInfo $mine, "--model `"$v`" -t 4"
$si.UseShellExecute = $false; $si.CreateNoWindow = $true; $si.RedirectStandardInput = $true; $si.RedirectStandardOutput = $true
try { $p = [Diagnostics.Process]::Start($si) } catch { Write-Host "起動できません: $($_.Exception.Message)"; exit 1 }
function Read-Bytes($n) {
  $b = New-Object byte[] $n; $got = 0
  while ($got -lt $n) {
    $t = $p.StandardOutput.BaseStream.ReadAsync($b, $got, $n - $got)
    if (-not $t.Wait(30000)) { throw '30秒待っても返事がありません。' }
    if ($t.Result -le 0) { throw '途中で終了しました。' }
    $got += $t.Result
  }
  , $b
}
function Read-Answer {
  $h = Read-Bytes 20
  if ([Text.Encoding]::ASCII.GetString($h, 0, 4) -ne 'GUV1') { throw '返事の形が違います。' }
  $n = [BitConverter]::ToUInt32($h, 12); if ($n -gt 0) { [void](Read-Bytes ([int]$n * 2)) }
  [pscustomobject]@{ Id = [BitConverter]::ToUInt32($h, 4); Rate = [BitConverter]::ToUInt32($h, 8); Samples = $n; State = [BitConverter]::ToUInt32($h, 16) }
}
$ok = $false
try {
  $a = Read-Answer; Write-Host '中継を試しています。'
  Start-Sleep -Seconds 4   # 中継がエンジンに気づくまで待つ
  $line = "say`t1`tja`tF3`t-`t0.00`t1.10`t0.00`t8`t7`t進入を許可します。出港時は周囲の交通にご注意ください。`n"
  $b = (New-Object Text.UTF8Encoding $false).GetBytes($line)
  $p.StandardInput.BaseStream.Write($b, 0, $b.Length); $p.StandardInput.BaseStream.Flush()
  $sum = 0; do { $a = Read-Answer; $sum += $a.Samples } while ($a.State -eq 0)
  $ok = $a.State -eq 1 -and $sum -gt 10000
} catch { Write-Host "失敗: $($_.Exception.Message)" }
try { $p.StandardInput.Close() } catch { }
if (-not $p.WaitForExit(8000)) { $p.Kill() }
$last = Get-ChildItem -LiteralPath $log -Filter *.tsv -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -Last 1
if ($last) { $c = (Get-Content -LiteralPath $last.FullName -Encoding UTF8 | Select-Object -Last 1).Split("`t"); Write-Host "読んだ声: $($c[11])、最初の音まで $($c[12]) ミリ秒"; if ($c[11] -like '付属*') { Write-Host '自作エンジンではなく、ゲーム付属のエンジンが読みました。エンジンの voice_engine.log を見てください。'; $ok = $false } }
if ($ok) { Write-Host '確認できました。'; exit 0 } else { Write-Host '確認できませんでした。'; exit 1 }
