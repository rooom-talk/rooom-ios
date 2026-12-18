param(
    [Parameter(Mandatory=$true)][ValidatePattern('^[0-9a-f]{40}$')][string]$ApprovedSha,
    [Parameter(Mandatory=$true)][int]$PullRequest,
    [switch]$CheckOnly
)
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$repo='rooom-talk/rooom-ios'
if ((& git -C $root remote get-url origin).Trim() -ne 'https://github.com/rooom-talk/rooom-ios.git') { throw 'Unexpected repository' }
if ((& git -C $root rev-parse HEAD).Trim() -ne $ApprovedSha) { throw 'Pinned TEST checkout changed' }
$credentialLines="protocol=https`nhost=github.com`n`n" | & git -C $root -c credential.interactive=never credential fill
if ($LASTEXITCODE -ne 0) { throw 'Existing GitHub authentication unavailable' }
$credential=@{}
foreach($line in $credentialLines){$pair=$line -split '=',2;if($pair.Length -eq 2){$credential[$pair[0]]=$pair[1]}}
if (!$credential.username -or !$credential.password) { throw 'Existing GitHub authentication unavailable' }
$headers=@{Accept='application/vnd.github+json';Authorization='Basic '+[Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($credential.username+':'+$credential.password))}
function Read-GitHub([string]$path){Invoke-RestMethod -Headers $headers -Uri ('https://api.github.com/repos/'+$repo+'/'+$path)}
if ((Read-GitHub 'branches/test').commit.sha -ne $ApprovedSha) { throw 'TEST HEAD changed' }
$pr=Read-GitHub ('pulls/'+$PullRequest)
if (!$pr.merged -or $pr.merge_commit_sha -ne $ApprovedSha -or $pr.base.ref -ne 'test' -or $pr.head.repo.full_name -ne $repo) { throw 'Not the reviewed merged TEST PR' }
if ((Read-GitHub ('git/commits/'+$ApprovedSha)).tree.sha -ne (Read-GitHub ('git/commits/'+$pr.head.sha)).tree.sha) { throw 'Merged content differs from reviewed PR' }
$testedSha='8661fbd6063c942c9715e8346cbc0cfa7bacda1d'
$run=Read-GitHub 'actions/runs/50213546271'
if ($run.head_sha -ne $testedSha -or $run.conclusion -ne 'success') { throw 'Unsigned TEST picker verification is not successful' }
foreach($file in @('ios/App/App/SceneDelegate.swift','ios/App/App/AppDelegate.swift','ios/App/App.xcodeproj/project.pbxproj','capacitor.config.json','package.json','package-lock.json')) {
    $candidate=Read-GitHub ('contents/'+$file+'?ref='+$ApprovedSha)
    $tested=Read-GitHub ('contents/'+$file+'?ref='+$testedSha)
    if ($candidate.sha -ne $tested.sha) { throw ('Native source differs from tested candidate: '+$file) }
}
$workflow=Read-GitHub ('contents/.github/workflows/test.yml?ref='+$ApprovedSha)
$expected=(& git -C $root rev-parse ($ApprovedSha+':.github/workflows/test.yml')).Trim()
if ($workflow.sha -ne $expected) { throw 'Workflow content differs from reviewed checkout' }
& git -C $root diff --quiet $ApprovedSha -- '.github/workflows/test.yml' 'scripts/request-test15-picker.ps1'
if ($LASTEXITCODE -ne 0) { throw 'Local request or workflow modified' }
if ($CheckOnly) { Write-Host 'TEST 1.5 PICKER PREFLIGHT PASS. No signing, workflow dispatch or Apple upload.'; return }
if ((Read-GitHub 'branches/test').commit.sha -ne $ApprovedSha) { throw 'TEST changed during preflight' }
$request=@{ref='test';inputs=@{approved_sha=$ApprovedSha}} | ConvertTo-Json -Depth 4
Invoke-RestMethod -Headers $headers -Uri ('https://api.github.com/repos/'+$repo+'/actions/workflows/test.yml/dispatches') -Method Post -ContentType 'application/json' -Body $request | Out-Null
Write-Host 'Requested TEST 1.5 next build: com.rooom.talk.test, TEST2 generation 2. This signs and uploads to App Store Connect/TestFlight. No production Store publication.'
