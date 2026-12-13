#!/usr/bin/env pwsh
# Offline GitHub fixture. Exercise pagination and invalidate a stale disposition.
$ErrorActionPreference = 'Stop'
$reader = Join-Path $PSScriptRoot 'Read-PrFeedback.ps1'
$body = 'initial'
$broken = $false
function gh {
    $global:LASTEXITCODE = 0
    switch ("$($args[0]) $($args[1])") {
        'api graphql' {
            if ('--paginate' -notin $args -or '--slurp' -notin $args) { throw 'missing pagination' }
            $pages = foreach ($more in $true,$false) {
                $node = @{ id="thread-$more"; isResolved=$true }
                @{data=@{repository=@{pullRequest=@{reviewThreads=@{nodes=@($node);pageInfo=@{hasNextPage=$more}}}}}}
            }
            ConvertTo-Json -InputObject $pages -Depth 10 -Compress
        }
        'pr view' {
            $sha = 'a' * 40
            @{headRefOid=$sha;isDraft=$true;state='OPEN';baseRefName='main';mergeable='MERGEABLE'} | ConvertTo-Json -Compress
        }
        default {
            if ($args[0] -ne 'api' -or '--paginate' -notin $args) { throw "Unexpected gh call $args" }
            if ($args[1] -like '*/issues/*') {
                if ($broken) { $global:LASTEXITCODE = 1; return }
                @{id=1;body=$body} | ConvertTo-Json -Compress
            }
        }
    }
}
function Inspect-Feedback { & $reader -Pr 7 -Repo fixture/repo -PassThru }
$first = Inspect-Feedback
if ($first.Threads.Count -ne 2 -or $first.Snapshot -cne (Inspect-Feedback).Snapshot) { throw 'unstable or incomplete read' }
$body = 'edited'
$current = Inspect-Feedback
if ($first.Snapshot -ceq $current.Snapshot) { throw 'missed edit' }
$broken = $true
try { Inspect-Feedback; throw 'accepted partial feedback' }
catch { if ($_.Exception.Message -notlike 'Cannot read issues/*') { throw } }
Write-Host 'PR feedback tests passed'
