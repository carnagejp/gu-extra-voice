# 読み辞書の道具。使い方は DICT_README.md。Windows に付属の PowerShell だけで動きます。
#   dict.ps1 add -Word 語 -Reading 読み [-Force]    1語足す（読みが違う語が既にあれば止まる。-Force で替える）
#   dict.ps1 merge ファイル... [-Prefer mine|theirs]  ほかの辞書を my_dict.tsv へ統合
#   dict.ps1 check                                   書き間違い、重複、基本辞書との違いを調べる（書き換えない）
#   dict.ps1 try 文                                   その文がどう読まれるかを見る（書き換えない）
#   dict.ps1 export [-Out ファイル]                    基本辞書と自分の辞書を1つにした写しを作る
#   dict.ps1 open                                    自分の辞書のフォルダーを開く（辞書がなければ作る）
# 自分の辞書は %USERPROFILE%\ExtraVoice\gu に置く（環境変数 EXTRA_VOICE_HOME があれば、その中の gu）。基本辞書はこの道具と同じ場所。
# 終了コード: 0 正常、1 失敗（何も変えていない）、2 済んだが確認が要る（食い違い、書き間違い）
param(
  [Parameter(Position = 0)][string]$Command = 'check',
  [string]$Word, [string]$Reading, [ValidateSet('', 'mine', 'theirs')][string]$Prefer = '', [string]$Out,
  [switch]$Force, [switch]$Ask,
  [Parameter(ValueFromRemainingArguments = $true)][string[]]$Rest
)
$ErrorActionPreference = 'Stop'
$voiceHome = $env:EXTRA_VOICE_HOME; if (-not $voiceHome) { $voiceHome = Join-Path $env:USERPROFILE 'ExtraVoice' }
$Folder = Join-Path $voiceHome 'gu'
$baseFile = Join-Path $PSScriptRoot 'base_dict.tsv'; $myFile = Join-Path $Folder 'my_dict.tsv'; $left = Join-Path $Folder 'conflicts.tsv'
$ord = [StringComparer]::Ordinal # 大文字と小文字は別の語（Brood と BROOD など）
function Same($a, $b) { [string]::Equals([string]$a, [string]$b, [StringComparison]::Ordinal) }
function New-Map { , (New-Object 'Collections.Generic.Dictionary[string,object]' $ord) }

# 文字コードは UTF-8、UTF-16（印付き）、Shift_JIS を見分ける。中継と同じ。
function Read-Dict($path) {
  $b = [IO.File]::ReadAllBytes($path); $enc = 'UTF-8'
  if ($b.Length -ge 2 -and $b[0] -eq 0xFF -and $b[1] -eq 0xFE) { $t = [Text.Encoding]::Unicode.GetString($b, 2, $b.Length - 2); $enc = 'UTF-16' }
  else {
    $skip = 0; if ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF) { $skip = 3 }
    try { $t = (New-Object Text.UTF8Encoding $false, $true).GetString($b, $skip, $b.Length - $skip) }
    catch { $t = [Text.Encoding]::GetEncoding(932).GetString($b); $enc = 'Shift_JIS' }
  }
  $lines = New-Object 'Collections.Generic.List[string]'
  foreach ($x in ($t -split "`r`n|`n|`r")) { $lines.Add($x) }
  while ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq '') { $lines.RemoveAt($lines.Count - 1) }
  $map = New-Map; $bad = @(); $dup = @()
  for ($i = 0; $i -lt $lines.Count; $i++) {
    $l = $lines[$i]; if ($l.Trim() -eq '' -or $l.StartsWith('#')) { continue }
    $f = $l.Split("`t")
    if ($f.Length -lt 2 -or $f[0] -eq '' -or $f[1] -eq '') { $bad += [pscustomobject]@{ Line = $i + 1; Text = $l }; continue }
    if ($map.ContainsKey($f[0])) { $dup += [pscustomobject]@{ Line = $i + 1; Word = $f[0]; Reading = $f[1]; First = $map[$f[0]] }; continue }
    $memo = ''; if ($f.Length -ge 3) { $memo = $f[2] }
    $map.Add($f[0], [pscustomobject]@{ Word = $f[0]; Reading = $f[1]; Memo = $memo; Line = $i + 1 })
  }
  [pscustomobject]@{ Path = $path; Encoding = $enc; Lines = $lines; Map = $map; Bad = $bad; Dup = $dup }
}
function Read-Base { if (Test-Path -LiteralPath $baseFile) { Read-Dict $baseFile } else { throw "基本辞書がありません: $baseFile" } }
function Read-Mine {
  if (Test-Path -LiteralPath $myFile) { return Read-Dict $myFile }
  $l = New-Object 'Collections.Generic.List[string]'
  $l.Add('# 自分用の読み辞書。1行に「元の言葉<タブ>読ませ方」。保存すると次のセリフから効きます。')
  $l.Add('# 基本辞書と同じ言葉は、こちらが優先されます。書き方は DICT_README.md。')
  [pscustomobject]@{ Path = $myFile; Encoding = 'UTF-8'; Lines = $l; Map = (New-Map); Bad = @(); Dup = @() }
}
# 書く前の版は backup に残す。途中で落ちても壊れた辞書は残らない。
function Save-Mine($lines) {
  New-Item -ItemType Directory -Force $Folder | Out-Null
  $tmp = "$myFile.tmp"
  [IO.File]::WriteAllText($tmp, ([string]::Join("`r`n", $lines.ToArray()) + "`r`n"), (New-Object Text.UTF8Encoding $true))
  try {
    if (Test-Path -LiteralPath $myFile) {
      $bk = Join-Path $Folder 'backup'; New-Item -ItemType Directory -Force $bk | Out-Null
      [IO.File]::Replace($tmp, $myFile, (Join-Path $bk ('my_dict_' + (Get-Date).ToString('yyyyMMdd_HHmmss_fff') + '.tsv')))
    } else { [IO.File]::Move($tmp, $myFile) }
  } catch { Remove-Item -LiteralPath $tmp -ErrorAction SilentlyContinue; throw "my_dict.tsv に書けません。Excel などで開いていたら閉じてください。($($_.Exception.Message))" }
}
function Row($w, $r, $memo) { if ($memo) { "$w`t$r`t$memo" } else { "$w`t$r" } }
function Set-Row($my, $w, $r, $memo) {
  if ($my.Map.ContainsKey($w)) { $e = $my.Map[$w]; if (-not $memo) { $memo = $e.Memo }; $my.Lines[$e.Line - 1] = Row $w $r $memo; $e.Reading = $r; $e.Memo = $memo }
  else { $my.Lines.Add((Row $w $r $memo)); $my.Map.Add($w, [pscustomobject]@{ Word = $w; Reading = $r; Memo = $memo; Line = $my.Lines.Count }) }
}
function Now-Reading($base, $my, $w) {
  if ($my.Map.ContainsKey($w)) { return $my.Map[$w].Reading }
  if ($base.Map.ContainsKey($w)) { return $base.Map[$w].Reading }
  $null
}
function Where-From($my, $w) { if ($my.Map.ContainsKey($w)) { '自分の辞書' } else { '基本辞書' } }
function Bad-Word($w, $r) {
  if ($w -eq '' -or $r -eq '') { return '元の言葉と読ませ方の両方が要ります。' }
  if ("$w$r" -match "[`t`r`n]") { return 'タブと改行は使えません。' }
  if ($w.StartsWith('#')) { return '# で始まる言葉は、覚え書きの行になるため使えません。' }
  ''
}

function Do-Add {
  if (-not $Ask) {
    $why = Bad-Word $Word $Reading; if ($why) { throw $why }
    $base = Read-Base; $my = Read-Mine; $old = Now-Reading $base $my $Word
    if ($null -ne $old -and (Same $old $Reading)) { Write-Host "同じ読みで登録済みです（$(Where-From $my $Word)）: $Word → $old"; return 0 }
    if ($null -ne $old -and -not $Force) { Write-Host "読みが食い違うので足していません（$(Where-From $my $Word)）: $Word 今=$old 新=$Reading。替えるときは -Force を付けてください。"; return 2 }
    Set-Row $my $Word $Reading ''; Save-Mine $my.Lines; Write-Host "登録しました: $Word → $Reading"; return 0
  }
  Write-Host '読み方を直したい言葉を足します。何も入れずに Enter を押すと終わります。'
  while ($true) {
    Write-Host ''; $w = (Read-Host '元の言葉（ゲームの画面のとおり）').Trim(); if ($w -eq '') { return 0 }
    $base = Read-Base; $my = Read-Mine; $old = Now-Reading $base $my $w
    if ($null -ne $old) { Write-Host "今の読み（$(Where-From $my $w)）: $old" }
    $r = (Read-Host '読ませ方（ひらがなかカタカナ）').Trim(); if ($r -eq '') { Write-Host 'やめました。'; continue }
    $why = Bad-Word $w $r; if ($why) { Write-Host $why; continue }
    if ($null -ne $old -and (Same $old $r)) { Write-Host '同じ読みで登録済みです。'; continue }
    if ($null -ne $old -and (Read-Host "「$old」から「$r」に替えますか (y/n)") -ne 'y') { Write-Host '変えていません。'; continue }
    if ($w.Length -eq 1 -and (Read-Host '1文字の言葉は、その字を含むほかの言葉も全部変わります。足しますか (y/n)') -ne 'y') { Write-Host '足していません。'; continue }
    Set-Row $my $w $r ''; Save-Mine $my.Lines; Write-Host "登録しました: $w → $r（次のセリフから効きます）"
  }
}

function Do-Merge {
  $files = @($Rest | Where-Object { $_ })
  if ($files.Count -eq 0 -and $Ask) {
    Add-Type -AssemblyName System.Windows.Forms
    $d = New-Object Windows.Forms.OpenFileDialog; $d.Title = '統合する辞書を選んでください'; $d.Filter = '辞書 (*.tsv;*.txt)|*.tsv;*.txt|すべて|*.*'; $d.Multiselect = $true
    if ($d.ShowDialog() -eq 'OK') { $files = @($d.FileNames) }
  }
  if ($files.Count -eq 0) { throw '統合するファイルがありません。' }
  $base = Read-Base; $my = Read-Mine; $keep = @(); $all = $Prefer; $new = 0; $changed = 0; $same = 0; $skipped = 0
  foreach ($file in $files) {
    $p = (Resolve-Path -LiteralPath $file).ProviderPath
    if ($p -eq $myFile -or $p -eq $baseFile) { throw "この辞書は統合先そのものです: $p" }
    $in = Read-Dict $p
    if ($in.Map.Count -eq 0) { throw "読める行がありません。「元の言葉<タブ>読ませ方」の形か確かめてください: $p" }
    Write-Host "$(Split-Path $p -Leaf): $($in.Map.Count) 語（$($in.Encoding)）"
    foreach ($x in $in.Bad) { $skipped++; Write-Host "  形が違うため飛ばした行 $($x.Line): $($x.Text)" }
    foreach ($x in $in.Dup) { if (-not (Same $x.Reading $x.First.Reading)) { $skipped++; Write-Host "  同じ言葉が2回あるため先の行を使用 $($x.Line)行: $($x.Word) 使用=$($x.First.Reading) 不使用=$($x.Reading)" } }
    $head = $false
    foreach ($e in $in.Map.Values) {
      $old = Now-Reading $base $my $e.Word
      if ($null -eq $old) {
        if (-not $head) { $my.Lines.Add("# $((Get-Date).ToString('yyyy-MM-dd')) $(Split-Path $p -Leaf) から統合"); $head = $true }
        Set-Row $my $e.Word $e.Reading $e.Memo; $new++; continue
      }
      if (Same $old $e.Reading) { $same++; continue }
      $use = $all
      if ($use -eq '' -and $Ask) {
        Write-Host ''; Write-Host "食い違い: $($e.Word)"; Write-Host "  1 今のまま   $old（$(Where-From $my $e.Word)）"; Write-Host "  2 相手に替える $($e.Reading)"
        Write-Host '  3 残りも全部今のまま   4 残りも全部相手に替える'
        do { $a = Read-Host '番号' } until ($a -in '1', '2', '3', '4')
        if ($a -eq '3') { $all = 'mine' } elseif ($a -eq '4') { $all = 'theirs' }
        if ($a -in '2', '4') { $use = 'theirs' } else { $use = 'mine' }
      }
      if ($use -eq 'theirs') { Set-Row $my $e.Word $e.Reading $e.Memo; $changed++ }
      else { $keep += [pscustomobject]@{ Word = $e.Word; Old = $old; New = $e.Reading; Chosen = ($use -eq 'mine') } }
    }
  }
  if ($new + $changed -gt 0) { Save-Mine $my.Lines }
  Write-Host ''; Write-Host "追加 $new、読みを変更 $changed、同じなので何もしない $same、食い違いで今のまま $($keep.Count)、使わなかった行 $skipped"
  $open = @($keep | Where-Object { -not $_.Chosen })
  if ($open.Count -gt 0) {
    $o = @('# 食い違ったため統合していない語。元の言葉<タブ>相手の読み<タブ>前の読み', '# 替えたい行だけ残して保存し、dict.ps1 merge "このファイルの場所" -Prefer theirs で反映できます。')
    foreach ($x in $open) { $o += "$($x.Word)`t$($x.New)`t前の読み: $($x.Old)"; Write-Host "  $($x.Word): 今=$($x.Old) 相手=$($x.New)" }
    New-Item -ItemType Directory -Force $Folder | Out-Null
    [IO.File]::WriteAllText($left, ([string]::Join("`r`n", $o) + "`r`n"), (New-Object Text.UTF8Encoding $true))
    Write-Host "食い違いの一覧: $left"
    return 2
  }
  if ($skipped -gt 0) { return 2 }
  0
}

function Do-Check {
  $base = Read-Base; $my = Read-Mine; $bad = 0
  Write-Host "基本辞書 $($base.Map.Count) 語、自分の辞書 $($my.Map.Count) 語（$myFile）"
  foreach ($d in $base, $my) {
    $name = Split-Path $d.Path -Leaf
    if ($d.Encoding -ne 'UTF-8') { Write-Host "[お知らせ] $name は $($d.Encoding) です。読めますが、UTF-8 での保存をおすすめします。" }
    foreach ($x in $d.Bad) { $bad++; Write-Host "[直す] $name $($x.Line)行: タブで区切られていないか、片方が空です: $($x.Text)" }
    foreach ($x in $d.Dup) {
      if (Same $x.Reading $x.First.Reading) { Write-Host "[お知らせ] $name $($x.Line)行: $($x.Word) は $($x.First.Line)行と同じなので消して構いません。" }
      else { $bad++; Write-Host "[直す] $name $($x.Line)行: $($x.Word) が2回あります。効くのは $($x.First.Line)行の「$($x.First.Reading)」で、「$($x.Reading)」は使われません。" }
    }
  }
  foreach ($e in $my.Map.Values) {
    $w = $e.Word
    if ($w.Length -eq 1) { Write-Host "[注意] $($e.Line)行: 「$w」は1文字なので、その字を含むほかの言葉も変わります。" }
    if ($w -ne $w.Trim() -or $e.Reading -ne $e.Reading.Trim()) { Write-Host "[注意] $($e.Line)行: 「$w」→「$($e.Reading)」の端に空白があります。わざとでなければ消してください。" }
    if ($w.StartsWith('"') -or $e.Reading.StartsWith('"')) { Write-Host "[注意] $($e.Line)行: 引用符で始まっています。Excel が付けたものなら消してください: $w" }
    if ($base.Map.ContainsKey($w)) {
      $b = $base.Map[$w].Reading
      if (Same $b $e.Reading) { Write-Host "[お知らせ] $($e.Line)行: $w は基本辞書と同じ読みなので消して構いません。" }
      else { Write-Host "[食い違い] $w 自分=$($e.Reading)（こちらが効く） 基本=$b" }
    }
  }
  if ($bad -gt 0) { Write-Host "直したほうがよい行が $bad 件あります。"; return 2 }
  Write-Host '書き間違いはありません。'; 0
}

function Do-Try {
  $s = $Rest -join ' '; if ($s -eq '') { throw '文を入れてください。' }
  $base = Read-Base; $my = Read-Mine; $rows = New-Map
  foreach ($e in $my.Map.Values) { $rows[$e.Word] = $e.Reading }
  foreach ($e in $base.Map.Values) { if (-not $rows.ContainsKey($e.Word)) { $rows[$e.Word] = $e.Reading } }
  $max = 0; foreach ($k in $rows.Keys) { if ($k.Length -gt $max) { $max = $k.Length } }
  $o = New-Object Text.StringBuilder; $used = @(); $i = 0
  while ($i -lt $s.Length) { # 中継と同じ: 左から順に、いちばん長い言葉を使う
    $hit = $null
    for ($n = [Math]::Min($max, $s.Length - $i); $n -ge 1; $n--) { $k = $s.Substring($i, $n); if ($rows.ContainsKey($k)) { $hit = $k; break } }
    if ($null -ne $hit) { [void]$o.Append($rows[$hit]); $used += "  $hit → $($rows[$hit])（$(Where-From $my $hit)）"; $i += $hit.Length } else { [void]$o.Append($s[$i]); $i++ }
  }
  Write-Host "読み: $o"; foreach ($u in $used) { Write-Host $u }
  if ($used.Count -eq 0) { Write-Host '  辞書の言葉は含まれていません。' }
  0
}

function Do-Export {
  $base = Read-Base; $my = Read-Mine; if ($my.Map.Count -eq 0) { throw '自分の辞書に言葉がまだありません。' }
  if (-not $Out) { New-Item -ItemType Directory -Force $Folder | Out-Null; $script:Out = Join-Path $Folder ('merged_' + (Get-Date).ToString('yyyyMMdd_HHmmss') + '.tsv') }
  $target = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Out)
  if ($target -eq $myFile -or $target -eq $baseFile) { throw '元の辞書には書き出せません。別の名前にしてください。' }
  $lines = New-Object 'Collections.Generic.List[string]' (, $base.Lines); $add = New-Object 'Collections.Generic.List[string]'; $rep = 0
  foreach ($e in $my.Map.Values) {
    if ($base.Map.ContainsKey($e.Word)) { $b = $base.Map[$e.Word]; if (-not (Same $b.Reading $e.Reading)) { $lines[$b.Line - 1] = Row $e.Word $e.Reading $e.Memo; $rep++ } }
    else { $add.Add((Row $e.Word $e.Reading $e.Memo)) }
  }
  if ($add.Count -gt 0) {
    $at = $lines.FindIndex([Predicate[string]] { param($x) $x.StartsWith('# ====') }) # 自動で作る部分より上に入れる
    if ($at -lt 0) { $at = $lines.Count }
    $add.Insert(0, "# $((Get-Date).ToString('yyyy-MM-dd')) 自分の辞書から"); $lines.InsertRange($at, $add)
  }
  [IO.File]::WriteAllText($target, ([string]::Join("`r`n", $lines.ToArray()) + "`r`n"), (New-Object Text.UTF8Encoding $false))
  Write-Host "1つにまとめました（足した語 $([Math]::Max(0, $add.Count - 1))、基本から変えた読み $rep）: $target"; 0
}

function Do-Open {
  if (-not (Test-Path -LiteralPath $myFile)) { Save-Mine (Read-Mine).Lines }
  Write-Host "自分の辞書: $myFile"; if ($Ask) { Start-Process explorer.exe "/select,`"$myFile`"" }; 0
}

try {
  $code = switch ($Command) {
    'add' { Do-Add } 'merge' { Do-Merge } 'check' { Do-Check } 'try' { Do-Try } 'export' { Do-Export } 'open' { Do-Open }
    default { throw "知らない命令です: $Command（add、merge、check、try、export、open）" }
  }
  exit [int]($code | Select-Object -Last 1)
} catch { Write-Host "失敗: $($_.Exception.Message)"; exit 1 }
