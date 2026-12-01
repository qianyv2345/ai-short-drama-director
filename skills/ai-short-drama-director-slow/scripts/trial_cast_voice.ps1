$trialVoiceSpanPattern = '原声\s*(?<from>\d+(?:\.\d+)?)\s*[-–—]\s*(?<to>\d+(?:\.\d+)?)[ \t]*秒'
$trialVerifiedCast = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)

function Get-TrialVisualField($Shot) {
    $text = if ($Shot.Format -eq 'COMPACT') {
        $Shot.Block
    } else {
        ([regex]::Matches($Shot.Block, '(?m)^(?:画面|运镜|光影|整体画面|绝对主体与物理动势|环境场与情绪光影|摄影机调度|时间轴与状态演变)：[^\r\n]*') | ForEach-Object { $_.Value }) -join '；'
    }
    $text = $text -replace '@[\p{L}\p{N}·_.-]+(?:[（(][^()（）\r\n]*[）)])?\s*「[^」]*」', ''
    $text = $text -replace '@[\p{L}\p{N}·_.-]+[（(]原声延续[）)]', ''
    return ($text -replace '「[^」]*」', '')
}

function Get-TrialRolePattern($Roles) {
    $alternatives = @($Roles | Sort-Object Length -Descending | ForEach-Object { [regex]::Escape($_) })
    if ($alternatives.Count -eq 0) { return $null }
    return '(?<at>@?)(?<role>' + ($alternatives -join '|') + ')'
}

function Test-TrialCastAndVoice([string]$CastPath, $Shots, $Segments) {
    $contract = @{}
    $rosters = @{}
    $pool = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    $spans = [Collections.Generic.List[object]]::new()
    if ($CastPath) {
        $spec = ConvertFrom-Json -InputObject (Read-StrictUtf8 $CastPath)
        if ($spec.shots -isnot [array]) { throw 'VisibleCastPath requires a shots array.' }
        foreach ($item in $spec.shots) {
            if (-not $item.id -or $contract.ContainsKey($item.id) -or $item.visible -isnot [array]) { throw 'Invalid or duplicate cast shot id, or missing visible array.' }
            if ($null -ne $item.reaction_only -and $item.reaction_only -isnot [array]) { throw 'reaction_only must be an array.' }
            foreach ($role in $item.visible) {
                if ($role -isnot [string] -or $role -notmatch '^[\p{L}\p{N}·_.-]{1,64}$') { throw 'Invalid visible role token.' }
                $null = $pool.Add($role)
                $null = $trialVerifiedCast.Add($role)
            }
            foreach ($role in @($item.reaction_only | Where-Object { $_ })) {
                if ($item.visible -cnotcontains $role) { throw 'reaction_only must be a subset of visible.' }
            }
            $contract[$item.id] = $item
        }
        foreach ($key in $contract.Keys) {
            if (-not @($Shots | Where-Object { $_.BaseId -ceq $key }).Count) { Add-Failure "CAST_UNKNOWN_SHOT: $key" }
        }
    }
    for ($index = 0; $index -lt $Segments.Count; $index++) {
        $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        $head = ($Segments[$index].Slice -split '(?m)^【镜头时间轴】',2)[0]
        $list = [regex]::Match($head, '(?ms)^【人物】(?<body>.*?)(?=^【|^#|\z)').Groups['body'].Value
        foreach ($row in ($list -split '\r?\n')) {
            $token = [regex]::Match($row.Trim(), '^(?<at>@?)(?<role>[\p{L}\p{N}·_.-]{1,64})[（(：:\s]')
            if (-not $token.Success) { continue }
            $name = $token.Groups['role'].Value
            if (-not $token.Groups['at'].Value) { Add-Failure "CAST_ROSTER_AT: $name"; continue }
            $null = $names.Add($name)
            $null = $pool.Add($name)
        }
        $rosters[$index] = $names
        if ($CastPath) {
            $expected = @($Shots | Where-Object { $_.Segment -eq $index -and $contract.ContainsKey($_.BaseId) } | ForEach-Object { $contract[$_.BaseId].visible })
            foreach ($role in $names) {
                if ($expected -cnotcontains $role) { Add-Failure "CAST_ROSTER_SCOPE: segment $($index+1) $role" }
            }
        }
    }
    $pattern = Get-TrialRolePattern $pool
    foreach ($shot in $Shots) {
        $item = if ($contract.ContainsKey($shot.BaseId)) { $contract[$shot.BaseId] } else { $null }
        $visual = Get-TrialVisualField $shot
        $visibleMentions = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
        if ($pattern) {
            foreach ($hit in [regex]::Matches($visual,$pattern)) {
                $role = $hit.Groups['role'].Value
                if (-not $hit.Groups['at'].Value) {
                    Add-Failure "CAST_BARE_ROLE: $($shot.Label) $role"
                    continue
                }
                $prior = $visual.Substring(0,$hit.Index)
                $after = $visual.Substring($hit.Index+$hit.Length)
                if ($item -and $item.reaction_only -ccontains $role) {
                    $action = [regex]::Match($after,'^[^；;。，,！？@\r\n]{0,32}').Value
                    $positive = $action -replace '(?:不要|没有|不得|未|不)(?:再|要|做)?(?:跟读|复述|对口型|代说|替说|开口|说话口型)', ''
                    if ($positive -match '跟读|复述|对口型|代说|替说|同步念出|开口(?:说出|念出)') {
                        Add-Failure "REACTION_LIPSYNC: $($shot.Label) $role"
                    }
                }
                if ($prior -notmatch '画外(?:方向|的|传来|声源)?\s*$' -and $after -notmatch '^(?:[（(]\s*)?(?:不出画|未入画|不入画|不在画内|仅画外|在画外|画外声|画外[）)])') {
                    $null = $visibleMentions.Add($role)
                }
            }
        }
        if ($CastPath -and -not $item) { Add-Failure "CAST_MISSING_SHOT: $($shot.Label)" }
        if ($item) {
            foreach ($role in $visibleMentions) {
                if ($item.visible -cnotcontains $role) { Add-Failure "CAST_VISUAL_SCOPE: $($shot.Label) $role" }
            }
            foreach ($role in $item.visible) {
                if (-not $rosters[$shot.Segment].Contains($role)) { Add-Failure "CAST_ROSTER_MISSING: $($shot.Label) $role" }
                if (-not $visibleMentions.Contains($role)) { Add-Failure "CAST_VISUAL_MISSING: $($shot.Label) $role" }
            }
        }
        foreach ($line in @(Get-ShotDialogue $shot)) {
            if (-not $line.Role) { Add-Failure "VOICE_SPEAKER_AT: $($shot.Label)" }
            if ($line.Text.Contains('@') -or $line.Text.Contains('＠')) { Add-Failure "VOICE_QUOTED_AT: $($shot.Label)" }
            if ($item -and $line.Kind -ceq '对白' -and $item.reaction_only -ccontains $line.Role) { Add-Failure "REACTION_ASSIGNED_DIALOGUE: $($shot.Label) $($line.Role)" }
            $span = [regex]::Match($line.Delivery,$trialVoiceSpanPattern)
            if (-not $span.Success) { continue }
            $from = [double]$span.Groups['from'].Value
            $to = [double]$span.Groups['to'].Value
            if (-not (Test-HalfSecond $from) -or -not (Test-HalfSecond $to) -or $from -lt $shot.Start -or $from -ge $shot.End -or $to -le $from -or $to -gt $shot.SegmentSeconds) {
                Add-Failure "VOICE_SPAN_RANGE: $($shot.Label)"
                continue
            }
            if ([regex]::Matches($line.Text,'[\p{IsCJKUnifiedIdeographs}]').Count / ($to-$from) -gt 6.0) { Add-Warning "Dialogue rate above 6 chars/s in declared span: $($shot.Label)" }
            $spans.Add([pscustomobject]@{ Owner=$line.Role; Text=$line.Text; Kind=$line.Kind; Segment=$shot.Segment; Next=$shot.End; End=$to })
        }
    }
    foreach ($span in $spans) {
        foreach ($shot in $Shots) {
            if ($shot.Segment -ne $span.Segment -or $shot.Start -lt $span.Next -or $shot.Start -ge $span.End) { continue }
            $voice = (Get-VoiceField $shot) -replace '「[^」]*」',''
            if ($voice -cnotmatch ('@'+[regex]::Escape($span.Owner)+'[（(]原声延续[）)]')) { Add-Failure "VOICE_CONTINUATION_MISSING: $($shot.Label) $($span.Owner)" }
            foreach ($utterance in @(Get-ShotDialogue $shot)) {
                if ($utterance.Role -ceq $span.Owner -and $utterance.Kind -ceq $span.Kind -and $utterance.Text -ceq $span.Text) { Add-Failure "VOICE_REPLAY: $($shot.Label)" }
            }
        }
    }
    foreach ($shot in $Shots) {
        $field = (Get-VoiceField $shot) -replace '「[^」]*」',''
        foreach ($mark in [regex]::Matches($field,'@(?<owner>[\p{L}\p{N}·_.-]+)[（(]原声延续[）)]')) {
            $links = @($spans | Where-Object { $_.Owner -ceq $mark.Groups['owner'].Value -and $_.Segment -eq $shot.Segment -and $_.Next -le $shot.Start -and $shot.Start -lt $_.End })
            if ($links.Count -ne 1) { Add-Failure "VOICE_ORPHAN_CONTINUATION: $($shot.Label)" }
        }
    }
    $level = if ($CastPath) { 'SCOPED_CONTRACT' } else { 'ROSTER_ONLY' }
    Write-Output "TRIAL_CAST=$level DECLARED_AUDIO_SPANS=$($spans.Count) VISUAL_AND_AUDIO_REVIEW=MANUAL"
}
