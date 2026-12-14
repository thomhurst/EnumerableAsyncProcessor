#!/usr/bin/env pwsh
$ErrorActionPreference = 'Stop'
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile(
    (Join-Path $PSScriptRoot 'Start-IssuePrLoop.ps1'), [ref]$null, [ref]$errors)
if ($errors.Count) { throw ($errors -join [Environment]::NewLine) }

# Exercise a PR that changes between the list query and the Redis claim.
$loopMarker = '<!-- issue-pr-loop -->'
foreach ($definition in $ast.EndBlock.Statements) {
    if ($definition -is [Management.Automation.Language.FunctionDefinitionAst]) {
        . ([scriptblock]::Create($definition.Extent.Text))
    }
}

# Exercise the real issue sort without a live survey or starting a worker.
& {
    function Get-MainCandidate { }
    function gh { $global:LASTEXITCODE = 0; '[]' }
    function Get-StrandedBranches { @{} }
    function Get-IssueFingerprint { 'unchanged' }
    function Get-OpenIssues {
        foreach ($number in 1..5) {
            [pscustomobject]@{
                number = $number
                title = @('', 'General', 'Logging', 'Fix .NET unread count', 'Other', 'Blocked')[$number]
                labels = @{ nodes = @(if ($number -eq 2) { @{ name = 'accessibility' } }) }
                assignees = @{ nodes = @() }
                issueDependenciesSummary = @{ blockedBy = [int]($number -eq 5); blocking = 0 }
                subIssuesSummary = @{ total = 0; completed = 0 }
                closedByPullRequestsReferences = @{ nodes = @() }
                comments = @{ totalCount = 0 }
            }
        }
    }
    $surveyStats = @{}
    $script:promoted = [Collections.Generic.HashSet[int]]::new()
    $skill = Join-Path $PSScriptRoot 'SKILL.md'
    $InitialPrompt = "Prioritise .NET unread count, accessibility and #4 and #5.`nCheck logging."
    $focusTerms = Get-FocusTerms $InitialPrompt
    $guided = @(Get-Candidates)
    if (($guided.Number -join ',') -ne '4,3,2,1') { throw "Unexpected prompt order: $($guided.Number)" }
    foreach ($item in $guided[0,1] + @([pscustomobject]@{ Kind = 'triage'; Items = $guided })) {
        if (-not (Get-Prompt $item).Contains($InitialPrompt)) { throw "Missing guidance for $($item.Kind)" }
    }
    foreach ($text in '', 'Check logging.', 'Prefer networking') {
        $focusTerms = Get-FocusTerms $text
        if (((Get-Candidates).Number -join ',') -ne '1,2,3,4') { throw "Unexpected priority for '$text'" }
    }
}
$surveyStats = @{}
$runCompleted = @{}
$script:promoted = [Collections.Generic.HashSet[int]]::new()
$script:lockCalls = @()
$script:item = New-Candidate 'pr' 7 2 'open' $false ''
function Get-Candidates { $script:item }
function Get-Deferrals { @{} }
function Get-ReferenceStates { @{} }
function Get-CurrentFingerprint { $script:fresh }
function Invoke-Locks($Arguments) {
    $script:lockCalls += $Arguments[0]
    @{ ExitCode = 0; Output = '' }
}
$script:fresh = 'merged'
if ($null -ne (Select-Item) -or ($script:lockCalls -join ',') -ne 'acquire,release') {
    throw 'A PR changed under its claim. Release it before dispatch.'
}
$script:fresh = 'open'
if ((Select-Item).Number -ne 7) { throw 'An unchanged PR must still dispatch.' }

$pr = [pscustomobject]@{
    number = 7; state = 'OPEN'; headRefOid = 'head'; mergeable = 'MERGEABLE'
    mergeStateStatus = 'CLEAN'; autoMergeRequest = $null; isDraft = $false
    author = @{ login = 'author' }; statusCheckRollup = @(); labels = @(); comments = @(); reviews = @()
}
$open = Get-PrFingerprint $pr
$pr.state = 'MERGED'
if ($open -eq (Get-PrFingerprint $pr)) { throw 'Closing the PR must invalidate its assignment.' }
$pr.state = 'OPEN'
$pr.autoMergeRequest = @{ enabledAt = '2026-10-01' }
if ($open -eq (Get-PrFingerprint $pr)) { throw 'Arming auto-merge must invalidate its assignment.' }

$pr.statusCheckRollup = @([pscustomobject]@{ name = 'ci'; status = 'IN_PROGRESS' })
$review = Get-PrFingerprint $pr -ReviewWait
$pr.statusCheckRollup = @([pscustomobject]@{ name = 'ci'; conclusion = 'SUCCESS' })
if ($review -ne (Get-PrFingerprint $pr -ReviewWait)) { throw 'Passing checks must not wake a review wait.' }
$pr.statusCheckRollup[0].conclusion = 'FAILURE'
if ($review -eq (Get-PrFingerprint $pr -ReviewWait)) { throw 'A failed check must wake a review wait.' }

$ParkedAuditHours = 24
$AuditDays = 90
$script:records = @{}
function Invoke-Locks($Arguments) {
    $script:records[$Arguments[2]] = $Arguments
    @{ ExitCode = 0; Output = '' }
}
$entries = @(foreach ($id in 1..3) {
    [pscustomobject]@{ Number = $id; LockName = "audit-$id"; Fingerprint = 'same'; Count = 3; Order = [int]($id -eq 3) }
})
foreach ($suffix in 'skipped #2 (locked)', 'audited #1; skipped #2', 'audited #1 #1; skipped #3', 'audited #1 #2; skipped #99') {
    Save-TriageAudits $entries "triaged: no changes; $suffix"
    foreach ($entry in $entries) {
        if ((Split-Deferral $script:records[$entry.LockName][4]).Count -ne 3) { throw "Unconfirmed audit advanced for $suffix" }
    }
}
$script:records = @{}
Save-TriageAudits $entries 'triaged: no changes; audited #1 #3; skipped #2'
if ($script:records['audit-1'][-1] -ne 8 * 86400) { throw 'The weekly parked audit needs a day of retention beyond its due date.' }
# A lock-skipped item keeps its record, so it stays due and returns once its lock is released.
if ($script:records.ContainsKey('audit-2')) { throw 'A lock-skipped audit item must stay due until its lock is released.' }
if ($script:records['audit-3'][-1] -ne 91 * 86400) { throw 'A 90-day audit needs 91 days of retention.' }

$summary = [pscustomobject]@{ id = 'summary'; body = 'Review pending'; createdAt = '2026-12-01T00:00:00Z' }
$pr.comments = @($summary)
$script:item | Add-Member ReviewFingerprint (Get-PrFingerprint $pr -ReviewWait) -Force
$deferrals = @{ 'pr-7' = "$($script:item.ReviewFingerprint)|wait=review" }
if (-not (Test-Deferred $script:item $deferrals @{})) { throw 'The unchanged review wait must remain deferred.' }
$summary.body = 'Review complete'
$script:item.ReviewFingerprint = Get-PrFingerprint $pr -ReviewWait
if (Test-Deferred $script:item $deferrals @{}) { throw 'An edited reviewer verdict must wake the waiting PR.' }

# Changed evidence and expiry each independently make a parked audit eligible.
$pr.labels = @(@{ name = 'on-hold' })
$script:lastIssues = @()
$script:lastPrs = @($pr)
$parkedLabels = @('on-hold')
$TriageBatch = 1
$script:savedAudit = Get-PrFingerprint $pr -ReviewWait
$script:auditUntil = [DateTimeOffset]::UtcNow.AddDays(1).ToUnixTimeSeconds()
function Get-Deferrals { @{ 'audit-7' = "$($script:savedAudit)|until=$script:auditUntil|n=3" } }
function Get-QueueableCount { 0 }
function Invoke-Locks { @{ ExitCode = 0; Output = '' } }
if (Get-TriageItem) { throw 'An unchanged audit before expiry should stay parked.' }
$script:auditUntil = 1
if ((Get-TriageItem).Items[0].Count -ne 3) { throw 'An expired audit must retain its backoff count.' }
$script:auditUntil = [DateTimeOffset]::UtcNow.AddDays(1).ToUnixTimeSeconds()
$pr.headRefOid = 'revised'
$changed = Get-TriageItem
if ($null -eq $changed -or $changed.Items[0].Count -ne 0) { throw 'Changed evidence must restart the audit interval immediately.' }

$stopFile = New-TemporaryFile
try {
    $requestTime = $stopFile.LastWriteTimeUtc
    if (-not (Test-StopRequested $stopFile $requestTime.AddMinutes(-1))) { throw 'An active worker missed the stop request.' }
    if (Test-StopRequested $stopFile $requestTime.AddMinutes(1)) { throw 'A new worker consumed an old stop request.' }
    (Get-Item -LiteralPath $stopFile).LastWriteTimeUtc = $requestTime.AddHours(-1)
    $workerStarted = [datetime]::UtcNow.AddSeconds(-1)
    Request-LoopStop $stopFile
    if (-not (Test-StopRequested $stopFile $workerStarted)) { throw 'Request-LoopStop must stop every running worker.' }
}
finally { Remove-Item -LiteralPath $stopFile }

if (((Get-ReasonReferences 'blocked by #12; run #45983690868' 7) -join ',') -ne '12') {
    throw 'Workflow run IDs must not become issue references.'
}

# A child closing is no new evidence for its parent; a new child, or the last open one closing, is.
$parent = [pscustomobject]@{ lastEditedAt = $null; labels = @{ nodes = @() }; assignees = @{ nodes = @() }; comments = @{ nodes = @() }
    closedByPullRequestsReferences = @{ nodes = @() }; issueDependenciesSummary = @{ blockedBy = 0 }; subIssuesSummary = @{ total = 2; completed = 0 } }
$before = Get-IssueFingerprint $parent
$parent.subIssuesSummary = @{ total = 2; completed = 1 }
if ((Get-IssueFingerprint $parent) -ne $before) { throw 'A child closing must not make its parent due again.' }
$parent.subIssuesSummary = @{ total = 2; completed = 2 }
if ((Get-IssueFingerprint $parent) -eq $before) { throw 'The last child closing must make its parent due again.' }
$before = Get-IssueFingerprint $parent
$parent.subIssuesSummary = @{ total = 3; completed = 2 }
if ((Get-IssueFingerprint $parent) -eq $before) { throw 'A new child must make its parent due again.' }

# An open PR on an issue's branch owns that issue's work even when it does not close it.
$script:lastPrs = @([pscustomobject]@{ number = 31; headRefName = 'issue-30-partial' })
$noClosingPr = [pscustomobject]@{ number = 30; closedByPullRequestsReferences = @{ nodes = @() } }
if (-not (Test-HasOpenPr $noClosingPr)) { throw 'An issue whose branch has an open PR must be worked under the PR lock.' }
$noClosingPr.number = 3
if (Test-HasOpenPr $noClosingPr) { throw 'An issue-3 branch prefix must not match issue-30.' }
$script:lastPrs = @()

# A deferral keeps its reason in its own record, so the next unit sees it only while the
# item is unchanged; any other result drops the record.
$script:item = New-Candidate 'issue' 50 6 'changed' $false ''
function Invoke-Locks($Arguments) {
    $script:lockCalls += , $Arguments
    @{ ExitCode = 0; Output = '' }
}
function Get-Deferrals { @{ 'issue-50' = 'old|until=1|n=1|reason=deferred #50 [human]: a | b' } }
if ($null -ne (Select-Item).PreviousReason) { throw 'A changed item must not receive a stale deferral reason.' }
$script:item = New-Candidate 'issue' 50 6 'old' $false ''
if ((Select-Item).PreviousReason -ne 'deferred #50 [human]: a | b') { throw 'An unchanged item must receive its deferral reason.' }
function Get-Deferrals { @{} }
$DeferSeconds = 21600
$deferCategories = @('human', 'upstream', 'credentials', 'locked')
$MaxDeferSeconds = 259200
$script:fresh = 'fp'
$script:lockCalls = @()
Save-UnitOutcome $script:item "deferred #50 [human]: needs `"a`"`n decision"
$recorded = Split-Deferral $script:lockCalls[-1][4]
if ($script:lockCalls[-1][0] -ne 'defer' -or $recorded.Fingerprint -ne 'fp' -or $recorded.Reason -ne "deferred #50 [human]: needs 'a' decision") {
    throw 'A deferral must record its reason with its fingerprint.'
}
function Get-Deferrals { @{ 'issue-50' = 'fp|until=1|n=2|reason=deferred #50 [human]: earlier' } }
$script:lockCalls = @()
Save-UnitOutcome $script:item ''
if ((Split-Deferral $script:lockCalls[-1][4]).Reason -ne 'deferred #50 [human]: earlier') { throw 'A crash says nothing about the item, so it keeps the earlier reason.' }
$script:fresh = 'moved'
Save-UnitOutcome $script:item ''
if ($null -ne (Split-Deferral $script:lockCalls[-1][4]).Reason) { throw 'A crash on a changed item must not carry a stale reason.' }
$script:fresh = 'fp'
function Get-Deferrals { @{} }
$script:lockCalls = @()
Save-UnitOutcome $script:item 'opened #60 closing #61'
if (($script:lockCalls | ForEach-Object { $_ -join ' ' }) -join ';' -ne 'undefer -LockName issue-50') { throw 'Progress must drop the deferral and its reason.' }
if ((Get-DeferCategory 'deferred #50 [human]: x') -ne 'human') { throw 'A deferral names its category.' }

# A cancelled or superseded run hands the wait to the newest run of the same workflow on the same head.
$script:runs = @{ 'view 111' = '{"headSha":"abc","workflowDatabaseId":9}'; 'list abc 9' = '[{"status":"in_progress"}]' }
function gh {
    $global:LASTEXITCODE = 0
    $key = if ($args[1] -eq 'view') { "view $($args[2])" } else { "list $($args[$args.IndexOf('--commit') + 1]) $($args[$args.IndexOf('--workflow') + 1])" }
    if (-not $script:runs.ContainsKey($key)) { $global:LASTEXITCODE = 1; return }
    $script:runs[$key]
}
$runCompleted = @{}
if (Test-RunCompleted '111') { throw 'A wait on a cancelled run must follow the newest run for its head.' }
$script:runs['list abc 9'] = '[{"status":"completed"}]'
$runCompleted = @{}
if (-not (Test-RunCompleted '111')) { throw 'A wait ends when the newest run for its head completes.' }
$runCompleted = @{}
if (-not (Test-RunCompleted '404')) { throw 'A run that cannot be read cannot be waited on.' }
Remove-Item Function:gh

Write-Host 'Issue/PR loop dispatch tests passed.'

function Assert-Equal($Actual, $Expected, [string]$Message) {
    if (($Actual | ConvertTo-Json -Compress -Depth 10) -ne ($Expected | ConvertTo-Json -Compress -Depth 10)) {
        throw "$Message. Expected '$Expected', got '$Actual'."
    }
}


function Invoke-Locks($Arguments) { @{ ExitCode = 0; Output = $script:busy } }
$TriageBatch = 1
$pool = @(@{Kind='pr'; Number=1}, @{Kind='issue'; Number=2})
$script:busy = "pr-1`nissue-2"
Assert-Equal @(Select-FreeAuditItems $pool).Count 0 'No worker for a busy batch'
$script:busy = 'pr-1'
Assert-Equal (Select-FreeAuditItems $pool).Number 2 'Replace busy items before limiting the batch'

$repoSlug = 'test/repo'
# A live driver owns the file only for the duration of its scan. Simulate
# interruption before the success marker and then a second driver's arrival.
$fixture = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N')))
try {
    $unitsFile = Join-Path $fixture 'units.jsonl'
    $reportSlug = $repoSlug
    $since = [datetime]::MinValue
    $run = @{ Usage = @{ input_tokens = 30 } }
    $script:lastPrs = @()
    $issue = New-Candidate 'issue' 123 6 'abc' $false
    Write-UnitRecord 'a' $issue 'opened #50 closing #45' '' 0 24
    Write-UnitRecord 'b' $issue 'waiting #123: run 12345678' '' 0 11
    $rows = @(Get-LoopRecords $unitsFile)
    Assert-Equal $rows[0].number 123 'Keep the assignment separate from delivery'
    Assert-Equal $rows[0].deliveryPr 50 'Identify the delivered PR'
    Assert-Equal $rows[0].closingIssue 45 'Identify the actual child'
    Assert-Equal $rows[0].usage.input_tokens 30 'Preserve provider usage'
    Assert-Equal $rows[1].deliveryPr $null 'An issue waiting on a workflow is not a PR'
    $automatedReviewers = @('github-actions', 'chatgpt-codex-connector', 'coderabbitai', 'greptile-apps')
    $script:lastPrs = @([pscustomobject]@{ number = 77; headRefOid = 'h'
            reviews = @(@{ author = @{ login = 'chatgpt-codex-connector' } }, @{ author = @{ login = 'greptile-apps' } })
            comments = @(@{ author = @{ login = 'github-actions' } }, @{ author = @{ login = 'coderabbitai' } }, @{ author = @{ login = 'author' } }) })
    Write-UnitRecord 'c' (New-Candidate 'pr' 77 2 'abc' $false '') 'pushed fixes to #77: x' '' 0 5
    Assert-Equal @(Get-LoopRecords $unitsFile)[2].reviewRounds 4 'Review rounds count every automated reviewer'
    $scriptDir = New-Item -ItemType Directory -Path (Join-Path $fixture 'scripts')
    $sweep = Join-Path $scriptDir 'sweep.ps1'
    $log = Join-Path $fixture 'sweep.log'
    $notice = 'Preserving dirty worktree issue-1 : /fixture (uncommitted tracked changes)'
    Set-Content $sweep @("Write-Host '$notice'", 'Write-Host "sweep: removed 0 registered worktrees"')
    $failed = New-Item -ItemType Directory -Path (Join-Path $fixture 'failed')
    $broken = Join-Path $scriptDir 'broken.ps1'
    Set-Content $broken 'exit 1'
    Invoke-LoopMaintenance $failed $broken (Join-Path $failed 'first.log') 'test/repo' 3>$null
    Invoke-LoopMaintenance $failed $sweep (Join-Path $failed 'second.log') 'test/repo'
    Assert-Equal @(Get-Content (Join-Path $failed 'maintenance.jsonl')).Count 1 'A completed failure also consumes one maintenance interval'
    $active = [IO.File]::Open((Join-Path $fixture 'issue-pr-loop.maintenance'), 'OpenOrCreate', 'ReadWrite', 'None')
    try {
        Invoke-LoopMaintenance $fixture $sweep $log 'test/repo'
        Assert-Equal (Test-Path $log) $false 'A concurrent driver must yield to ongoing maintenance'
    } finally { $active.Dispose() }
    $job = Start-ThreadJob -ScriptBlock ${function:Invoke-LoopMaintenance} -ArgumentList $fixture.FullName,$sweep,$log,'test/repo'
    Receive-Job $job -Wait -AutoRemoveJob
    Assert-Equal (Test-Path $log) $true 'A dropped handle permits immediate recovery'
    if (-not (Test-Path (Join-Path $fixture 'issue-pr-loop.recovery'))) { throw "Incomplete sweep: $(Get-Content $log)" }
    Assert-Equal (Get-Content (Join-Path $fixture 'issue-pr-loop.recovery')) $notice 'Publish preserved work for the next survey'
    Invoke-LoopMaintenance $fixture $sweep $log 'test/repo'
    Assert-Equal @(Get-Content (Join-Path $fixture 'maintenance.jsonl')).Count 1 'Share a completed scan across drivers'
} finally { Remove-Item -LiteralPath $fixture -Recurse -Force }

# An unavailable open-PR inventory must stop cleanup before local mutation.
function Test-OpenInventoryFailure {
    function gh {
        $global:LASTEXITCODE = [int]('open' -in $args)
        '[]'
    }
    function git { throw 'Reached local cleanup with unknown PR ownership' }
    $errors = [IO.StringWriter]::new()
    $original = [Console]::Error
    try {
        [Console]::SetError($errors)
        & (Join-Path $PSScriptRoot 'Remove-MergedWorktrees.ps1') -Repo fixture/repo -WhatIf
    } finally { [Console]::SetError($original) }
    Assert-Equal ([bool]($errors.ToString() -match 'could not list open PRs')) $true 'Keep active PR worktrees on inventory failure'
}
Test-OpenInventoryFailure
