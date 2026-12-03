param([string]$Source, [string]$Output)
$ErrorActionPreference='Stop'
$tokens=$null;$parseErrors=$null
[Management.Automation.Language.Parser]::ParseFile($Source,[ref]$tokens,[ref]$parseErrors) | Out-Null
if($parseErrors.Count){throw ($parseErrors | Out-String)}
. $Source -LibraryOnly
$scratch=Join-Path ([IO.Path]::GetTempPath()) ('rdcl-update-fixture-'+[guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $scratch | Out-Null
$passed=New-Object Collections.Generic.List[string]
function Assert($Value,[string]$Message){if(!$Value){throw $Message}}
function Check([string]$Name,[scriptblock]$Body){& $Body;$passed.Add($Name)}
function Reject([scriptblock]$Body){$failed=$false;try{& $Body}catch{$failed=$true};Assert $failed 'Expected rejection'}
try {
  $script:root = $scratch
  $marker = Join-Path $scratch 'manual-update-requested'
  Check 'A fresh manual request wakes the worker only once' {
    Assert (!(Take-ManualUpdateRequest)) 'Missing marker should not wake the worker'
    [IO.File]::WriteAllBytes($marker, [byte[]]@())
    Assert (Take-ManualUpdateRequest) 'Fresh marker did not wake the worker'
    Assert (!(Take-ManualUpdateRequest)) 'Marker was not consumed'
  }
  Check 'Stale or nonempty manual requests are consumed without waking the worker' {
    [IO.File]::WriteAllBytes($marker, [byte[]]@())
    [IO.File]::SetLastWriteTimeUtc($marker, [DateTime]::UtcNow.AddMinutes(-3))
    Assert (!(Take-ManualUpdateRequest)) 'Stale marker woke the worker'
    Assert (!(Test-Path -LiteralPath $marker)) 'Stale marker was not consumed'
    [IO.File]::WriteAllText($marker, 'unsupported')
    Assert (!(Take-ManualUpdateRequest)) 'Unexpected marker contents woke the worker'
    Assert (!(Test-Path -LiteralPath $marker)) 'Unexpected marker was not consumed'
  }
  & {
    $script:CorePath='C:\Fixture\Exantas Support.exe'
    $script:journalPath=Join-Path $scratch 'tray-journal.json'
    $script:barrier=[Threading.EventWaitHandle]::new($false,'ManualReset')
    $shell=[pscustomobject]@{SessionId=7;ExecutablePath=(Join-Path $env:windir 'explorer.exe')}
    $tray=[pscustomobject]@{SessionId=7;ExecutablePath=$script:CorePath;CommandLine='"C:\Fixture\Exantas Support.exe" --tray'}
    $desktops=@()
    $trays=@()
    $launches=[Collections.Generic.List[string]]::new()
    $diagnostics=[Collections.Generic.List[string]]::new()
    $failLaunch=$false
    function Get-CimInstance($ClassName,$Filter) {
      Assert ($ClassName -ceq 'Win32_Process') 'Unexpected CIM query'
      if($Filter -ceq "Name='explorer.exe'"){return $desktops}
      Assert ($Filter -ceq "Name='Exantas Support.exe'") 'Unexpected target'
      return $trays
    }
    function Invoke-UpdateCore($Operation,$Arguments) {
      Assert ($Operation -ceq '--office-update-restore-tray') 'Unexpected launch operation'
      $launches.Add([string]$Arguments[0])
      if($failLaunch){throw 'synthetic_session_transition'}
    }
    function Write-UpdateDiagnostic($Code){$diagnostics.Add($Code)}
    function Retire-PreviousUpdateAttempt {}
    function Initialize-IndependentRecovery([switch]$Promote) {}
    try {
      Check 'Successful update opens the tray when it was previously absent' {
        $script:journal=@{phase='verifying';tray_was_running=$false;tray_sessions=@()}
        $desktops=@($shell,$shell,[pscustomobject]@{SessionId=0;ExecutablePath=$shell.ExecutablePath})
        Complete-UpdateJob 'complete'
        Assert (($launches -join ',') -ceq '7') 'Expected one launch in the logged-in session'
        Assert (!$script:journal['tray_started_after_update']) 'Launch request is not process confirmation'
      }
      Check 'No desktop defers startup through a journal reload until sign-in' {
        $launches.Clear()
        $script:journal=@{phase='complete';tray_was_running=$false;tray_sessions=@()}
        $desktops=@()
        Write-UpdateState $script:journalPath $script:journal
        Start-UpdateTrayInUserSessions
        Assert (!$launches.Count) 'Launched a tray without a user'
        $script:journal=Get-Content -LiteralPath $script:journalPath -Raw | ConvertFrom-Json
        $desktops=@($shell)
        Start-UpdateTrayInUserSessions
        Assert (($launches -join ',') -ceq '7') 'Did not launch after sign-in'
      }
      Check 'An existing user tray is confirmed without a duplicate launch' {
        $desktops=@($shell)
        $trays=@($tray)
        $launches.Clear()
        Start-UpdateTrayInUserSessions
        Assert (!$launches.Count) 'Launched a duplicate tray'
        $script:journal=Get-Content -LiteralPath $script:journalPath -Raw | ConvertFrom-Json
        Assert ($script:journal.tray_started_after_update -eq $true) 'Confirmation was not persisted'
        $trays=@()
        Start-UpdateTrayInUserSessions
        Assert (!$launches.Count) 'Relaunched a confirmed tray'
      }
      Check 'A temporary session launch failure remains retryable' {
        $script:journal=@{phase='complete';tray_was_running=$false}
        $desktops=@($shell)
        $failLaunch=$true
        Start-UpdateTrayInUserSessions
        Assert (($diagnostics -join ',') -ceq 'tray_start_deferred') 'Missing bounded failure diagnostic'
        Assert (!$script:journal['tray_started_after_update']) 'Failure completed tray startup'
        $failLaunch=$false
        Start-UpdateTrayInUserSessions
        Assert (($launches -join ',') -ceq '7,7') 'Deferred launch was not retried'
      }
      Check 'A rolled back update does not start a tray that was absent' {
        $script:journal=@{phase='verifying';tray_was_running=$false}
        $launches.Clear()
        Complete-UpdateJob 'rolled_back'
        Start-UpdateTrayInUserSessions
        Assert (!$launches.Count) 'Rollback started a previously absent tray'
      }
    } finally {
      $script:barrier.Dispose()
      $script:journal=$null
    }
  }
  & {
    $script:CorePath='C:\Fixture\Exantas Support.exe'
    $script:ServiceName='Fixture service'
    $state=@{ scans=0;stopped=@();reused=$false;hidden=$false }
    $created=[DateTime]::UtcNow
    function Stop-Service($Name) { Assert ($Name -ceq 'Fixture service') 'Wrong service' }
    function Get-Service($Name) {
      $service=[pscustomobject]@{}
      $service | Add-Member -MemberType ScriptMethod -Name WaitForStatus -Value {param($status,$timeout) if ($status -ne 'Stopped'){throw 'Unexpected status'}}
      return $service
    }
    function Get-CimInstance($ClassName,$Filter) {
      Assert ($ClassName -ceq 'Win32_Process') 'Unexpected CIM class'
      $target=[pscustomobject]@{ProcessId=42;CreationDate=$created;ExecutablePath=$null}
      if ($Filter -ceq "Name='Exantas Support.exe'") {
        $state.scans++
        if ($state.scans -eq 1 -or $state.hidden) { return $target }
        return
      }
      Assert ($Filter -ceq 'ProcessId=42') 'Unexpected process lookup'
      if ($state.reused) {
        $target.CreationDate=$created.AddSeconds(1)
        $target.ExecutablePath=$script:CorePath
      }
      return $target
    }
    function Stop-Process($Id,[switch]$Force) { $state.stopped+= $Id }
    function Start-Sleep($Milliseconds) {
      Assert ($Milliseconds -eq 250) 'Expected a bounded poll interval'
      if ($state.hidden) { throw 'fixture_poll_boundary' }
    }
    Check 'A terminating service child with an unreadable executable path can disappear' {
      Stop-UpdateProcesses
      Assert ($state.scans -eq 2 -and !$state.stopped.Count) 'Expected a retry without stopping an unidentified process'
    }
    Check 'PID reuse does not transfer permission to stop a process' {
      $state.scans=0; $state.reused=$true
      Stop-UpdateProcesses
      Assert ($state.scans -eq 2 -and !$state.stopped.Count) 'A different creation time must prevent a stop'
    }
    Check 'A live unidentified process prevents replacement' {
      $state.scans=0; $state.reused=$false; $state.hidden=$true
      $thrown=$false
      try {Stop-UpdateProcesses} catch {
        Assert ($_.Exception.Message -ceq 'fixture_poll_boundary') 'Expected to wait for unverified process metadata'
        $thrown=$true
      }
      Assert ($thrown -and !$state.stopped.Count) 'The worker allowed replacement or stopped an unidentified process'
    }
  }
  Check 'Installation ACL trusts exact Windows servicing SID and blocks other writers' {
    $fixture=Join-Path $scratch 'acl-installation'
    New-Item -ItemType Directory -Path $fixture | Out-Null
    function Get-Acl {param([string]$LiteralPath) return [pscustomobject]@{Access=$script:fixtureRules}}
    $trusted='S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464'
    $cases=@(
      @{sid='S-1-5-18';rights='FullControl';inherited=$false;accept=$true},
      @{sid='S-1-5-32-544';rights='FullControl';inherited=$false;accept=$true},
      @{sid=$trusted;rights='FullControl';inherited=$true;accept=$true},
      @{sid=$trusted;rights='FullControl';inherited=$false;accept=$true},
      @{sid='S-1-1-0';rights='ReadAndExecute';inherited=$true;accept=$true},
      @{sid='S-1-1-0';rights='Modify';inherited=$true;accept=$false},
      @{sid='S-1-5-32-545';rights='Write';inherited=$false;accept=$false},
      @{sid='S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478465';rights='FullControl';inherited=$true;accept=$false}
    )
    foreach($case in $cases) {
      $script:fixtureRules=@([pscustomobject]@{
        IdentityReference=[Security.Principal.SecurityIdentifier]::new($case.sid)
        FileSystemRights=[Security.AccessControl.FileSystemRights]$case.rights
        AccessControlType=[Security.AccessControl.AccessControlType]::Allow
        PropagationFlags=[Security.AccessControl.PropagationFlags]::None
        IsInherited=$case.inherited
      })
      if($case.accept){Assert-ProtectedInstallation $fixture}else{Reject {Assert-ProtectedInstallation $fixture}}
    }
    # A trusted servicing rule must never hide a second untrusted writer.
    $script:fixtureRules+= [pscustomobject]@{
      IdentityReference=[Security.Principal.SecurityIdentifier]::new($trusted)
      FileSystemRights=[Security.AccessControl.FileSystemRights]::FullControl
      AccessControlType=[Security.AccessControl.AccessControlType]::Allow
      PropagationFlags=[Security.AccessControl.PropagationFlags]::None
      IsInherited=$true
    }
    Reject {Assert-ProtectedInstallation $fixture}
  }
  Check 'Startup diagnostics reject untrusted root before writing' {
    $script:root=Join-Path $scratch 'untrusted-diagnostic'
    New-Item -ItemType Directory -Path $script:root | Out-Null
    Reject {Write-UpdateDiagnostic 'install_directory_not_protected'}
    Assert (!(Test-Path (Join-Path $script:root 'update.jsonl'))) 'Untrusted root received diagnostics'
  }
  Check 'Startup diagnostics retain only bounded codes and rotate logs' {
    $script:root=Join-Path $scratch 'diagnostic'
    New-Item -ItemType Directory -Path $script:root | Out-Null
    function Assert-PrivateUpdateDirectory {param([string]$Root) Assert ($Root -eq $script:root) 'Wrong fixture root'}
    Write-UpdateDiagnostic 'install_directory_not_protected'
    Write-UpdateDiagnostic 'https://private.invalid/?token=synthetic-secret'
    $log=Join-Path $script:root 'update.jsonl'
    $rows=@(Get-Content -LiteralPath $log | ForEach-Object {$_|ConvertFrom-Json})
    Assert ($rows.Count -eq 2 -and $rows[0].code -ceq 'install_directory_not_protected' -and $rows[1].code -ceq 'update_startup_failed') 'Startup code sanitization failed'
    Assert ((Get-Content -Raw -LiteralPath $log) -notmatch 'synthetic-secret') 'Diagnostic leaked raw exception'
    [IO.File]::WriteAllText($log,('x'*1048577))
    Write-UpdateDiagnostic 'recovery_setup_failed'
    Assert ((Get-Item -LiteralPath "$log.previous").Length -eq 1048577) 'Diagnostic rotation failed'
    Assert ((Get-Content -Raw -LiteralPath $log | ConvertFrom-Json).code -ceq 'recovery_setup_failed') 'Rotated diagnostic missing'
  }
  Check 'Atomic journal replacement preserves readable current state' {
    $path=Join-Path $scratch 'state.json';Write-UpdateState $path @{phase='offered'};Write-UpdateState $path @{phase='replacing'}
    Assert ((Get-Content -Raw $path | ConvertFrom-Json).phase -eq 'replacing') 'Journal replacement failed'
  }
  Check 'A user-owned folder cannot become the trusted machine update root' {Reject {Assert-PrivateUpdateDirectory $scratch}}
  foreach($bad in @('../x','C:/x','data\x','CON.txt','nul','a//b','x.','x:stream')) {
    $invalidPath=$bad
    Check "Reject unsafe path $invalidPath" {Assert (!(Test-SafeRuntimePath $invalidPath)) 'Unsafe path accepted'}
  }
  $old=Join-Path $scratch 'old';$new=Join-Path $scratch 'new';$installed=Join-Path $scratch 'installed';$backup=Join-Path $scratch 'backup'
  foreach($dir in @($old,$new,$installed,$backup)){New-Item -ItemType Directory -Path $dir | Out-Null}
  foreach($dir in @($old,$new)){[IO.File]::WriteAllText((Join-Path $dir 'rustdesk.exe'),$(if($dir -eq $old){'old-executable'}else{'new-executable'}));[IO.File]::WriteAllText((Join-Path $dir 'librustdesk.dll'),$(if($dir -eq $old){'old-core'}else{'new-core'}))}
  $oldFiles=@(Get-RuntimeInventory $old);$newFiles=@(Get-RuntimeInventory $new)
  Check 'Verified copy and immutable backup retain exact previous bytes' {
    Copy-VerifiedRuntime $old $installed $oldFiles;Copy-VerifiedRuntime $installed $backup $oldFiles
    Assert-RuntimeInventory $backup $oldFiles -Exact
    Copy-VerifiedRuntime $new $installed $newFiles;Assert-RuntimeInventory $installed $newFiles -Exact
  }
  Check 'Corrupt payload is rejected before replacing any installed bytes' {
    [IO.File]::WriteAllText((Join-Path $new 'librustdesk.dll'),'corrupt')
    Reject {Copy-VerifiedRuntime $new $installed $newFiles}
    Assert-RuntimeInventory $installed $newFiles -Exact
  }
  Check 'Extra payload files and duplicate Windows names are rejected' {
    [IO.File]::WriteAllText((Join-Path $old 'extra.dll'),'unexpected')
    Reject {Assert-RuntimeInventory $old $oldFiles -Exact}
    Reject {Assert-RuntimeInventory $backup @($oldFiles[0],$oldFiles[0])}
  }
  Check 'Locked destination fails without corrupting retained backup' {
    $locked=[IO.File]::Open((Join-Path $installed 'librustdesk.dll'),[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite,[IO.FileShare]::None)
    try{Reject {Copy-VerifiedRuntime $backup $installed $oldFiles}}finally{$locked.Dispose()}
    Assert-RuntimeInventory $backup $oldFiles -Exact
  }
  Check 'Partial replacement restores old bytes and preserves unrelated local data' {
    [IO.File]::WriteAllText((Join-Path $installed 'local-settings.txt'),'preserve-customer-data')
    [IO.File]::WriteAllText((Join-Path $installed 'rustdesk.exe'),'partial-update')
    Copy-VerifiedRuntime $backup $installed $oldFiles
    Assert-RuntimeInventory $installed $oldFiles
    Assert ([IO.File]::ReadAllText((Join-Path $installed 'local-settings.txt')) -eq 'preserve-customer-data') 'Unrelated data changed'
  }
  Check 'Atomic replacement preserves data behind an unrelated hardlink alias' {
    $alias=Join-Path $scratch 'unrelated-hardlink.exe';$target=Join-Path $installed 'rustdesk.exe'
    New-Item -ItemType HardLink -Path $alias -Target $target | Out-Null
    $before=[IO.File]::ReadAllText($alias)
    $source=Join-Path $scratch 'replacement.exe';[IO.File]::WriteAllText($source,'new-replacement-bytes')
    Copy-UpdateFile $source $target
    Assert ([IO.File]::ReadAllText($alias) -ceq $before) 'Hardlink alias data was modified'
    Assert ([IO.File]::ReadAllText($target) -ceq 'new-replacement-bytes') 'Target entry was not replaced'
    Copy-VerifiedRuntime $backup $installed $oldFiles
  }
  Check 'Manual-reset barrier stays set across observers and grants no world modification' {
    $script:journal=$null
    $eventName='Local\rdcl-update-fixture-'+[guid]::NewGuid().ToString('N')
    $ownerSid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $event=Open-UpdateBarrier $eventName $ownerSid
    try {
      Assert (!$event.WaitOne(0)) 'New idle barrier is set'
      $event.Set()|Out-Null;Assert ($event.WaitOne(0)) 'Barrier did not set';Assert ($event.WaitOne(0)) 'Barrier reset after one observer'
      $event.Reset()|Out-Null;Assert (!$event.WaitOne(0)) 'Barrier did not reset'
      foreach($rule in $event.GetAccessControl().Access) {
        if($rule.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -eq 'S-1-1-0') {
          Assert (($rule.EventWaitHandleRights -band [Security.AccessControl.EventWaitHandleRights]::Modify) -eq 0) 'World may clear barrier'
        }
      }
      Reject {Open-UpdateBarrier $eventName 'S-1-5-18'}
    } finally {$event.Dispose()}
  }
  Check 'Lost action response reuses the persisted action identity' {
    $script:journalPath=Join-Path $scratch 'action.json'
    $script:journal=@{job=@{id=[guid]::NewGuid().ToString();fence=[guid]::NewGuid().ToString()};release=@{sha256='a'*64};pending_action=$null}
    $script:ids=New-Object Collections.Generic.List[string]
    function Invoke-OfficeUpdate($Endpoint,$Body){$script:ids.Add($Body.action_id);throw 'simulated_connection_lost'}
    Reject {Send-UpdateAction 'permit' @{idle=$true}}
    $script:journal=Get-Content -Raw $script:journalPath | ConvertFrom-Json
    Reject {Send-UpdateAction 'permit' @{idle=$true}}
    Assert ($script:ids.Count -eq 2 -and $script:ids[0] -eq $script:ids[1]) 'Lost response generated a second command'
  }
  Check 'Confirmed action clears the durable pending request' {
    function Invoke-OfficeUpdate($Endpoint,$Body){return [pscustomobject]@{job=[pscustomobject]@{id=$Body.job_id;fence=$Body.fence;state='installing'}}}
    Send-UpdateAction 'permit' @{idle=$true} | Out-Null
    Assert ($null -eq $script:journal.pending_action) 'Pending action not cleared'
  }
  Check 'Independent recovery host is verified; existing unrelated task is never overwritten' {
    $script:root=Join-Path $scratch 'recovery';New-Item -ItemType Directory $script:root|Out-Null
    $script:installRoot=$installed;$script:CorePath=Join-Path $installed 'rustdesk.exe'
    $script:machine=@{host_path='';installation_id=[guid]::NewGuid().ToString()}
    $script:taskRegistered=0
    function Get-ScheduledTask {return $null}
    function New-ScheduledTaskAction {param($Execute,$Argument);return @{Execute=$Execute;Arguments=$Argument}}
    function New-ScheduledTaskTrigger {param([switch]$AtStartup);return @{Boot=$true}}
    function New-ScheduledTaskPrincipal {param($UserId,$LogonType,$RunLevel);return @{UserId=$UserId}}
    function New-ScheduledTaskSettingsSet {param($ExecutionTimeLimit,[switch]$StartWhenAvailable,$MultipleInstances,$RestartCount,$RestartInterval);return @{}}
    function Register-ScheduledTask {param($TaskName,$Action,$Trigger,$Principal,$Settings,$Description);$script:taskRegistered++}
    Initialize-IndependentRecovery
    $firstHost=$script:machine.host_path
    Assert (Test-Path $firstHost) 'Verified recovery host missing'
    Assert ($script:taskRegistered -eq 1) 'Owned recovery task was not prepared'
    $before=(Get-FileHash $firstHost -Algorithm SHA256).Hash
    [IO.File]::WriteAllText((Join-Path $installed 'rustdesk.exe'),'next-verified-executable')
    Initialize-IndependentRecovery -Promote
    Assert ($script:machine.host_path -ne $firstHost) 'Host slot was overwritten in place'
    Assert ((Get-FileHash $firstHost -Algorithm SHA256).Hash -eq $before) 'Previous recovery host lost'
    $selected=$script:machine.host_path
    function Get-ScheduledTask {return [pscustomobject]@{Description='unrelated-existing-task';Principal=@{UserId='SYSTEM'};Actions=@()}}
    Reject {Initialize-IndependentRecovery}
    Assert ($script:machine.host_path -eq $selected) 'Unrelated task changed host selection'
  }
  Check 'Changed inactive recovery files block cleanup and preserve the active host' {
    $inactive=Join-Path $script:root 'host-a\rustdesk.exe'
    [IO.File]::WriteAllText($inactive,'unexpected-changed-file')
    $active=$script:machine.host_path
    Reject {Initialize-IndependentRecovery -Promote}
    Assert ($script:machine.host_path -eq $active) 'Active recovery host changed on failed cleanup'
    Assert ([IO.File]::ReadAllText($inactive) -eq 'unexpected-changed-file') 'Changed bytes were removed'
  }
  Check 'Lost permit reply reports the unchanged old runtime without starting another installation' {
    $script:root=$scratch;$script:installRoot=$installed
    Copy-VerifiedRuntime $backup $installed $oldFiles
    $script:journalPath=Join-Path $scratch 'lost-permit.json'
    $job=[pscustomobject]@{id=[guid]::NewGuid().ToString();fence=[guid]::NewGuid().ToString();state='installing';old_version='3.1.2'}
    $script:journal=@{job=$job;phase='backed_up';pending_action=$null;release=@{sha256='a'*64};old_files=$oldFiles;new_files=$newFiles}
    $script:barrier=New-Object psobject
    $script:barrier|Add-Member ScriptMethod Set {return $true};$script:barrier|Add-Member ScriptMethod Reset {return $true}
    $script:actions=New-Object Collections.Generic.List[string]
    function Get-UpdateReport {return @{version='3.1.2';idle=$true;service_running=$true;identity_preserved=$true;inventory_verified=$false}}
    function Assert-PrivateUpdateDirectory($Root) {}
    function Invoke-OfficeUpdate($Endpoint,$Body) {
      if($Endpoint -eq 'poll'){return [pscustomobject]@{job=$job}}
      $script:actions.Add($Body.action)
      return [pscustomobject]@{job=[pscustomobject]@{id=$job.id;fence=$job.fence;state='rolled_back'}}
    }
    function Complete-UpdateJob([string]$Phase){$script:journal.phase=$Phase}
    Invoke-UpdateCycle
    Assert ($script:actions.Count -eq 1 -and $script:actions[0] -eq 'rollback') 'Permit reply loss caused redispatch'
    Assert-RuntimeInventory $installed $oldFiles
  }
  foreach($mask in 0..3) {
    $combination=$mask
    Check "Power-cut mixture $combination restores only owned runtime files" {
      $case=Join-Path $scratch ('powercut-'+$combination);New-Item -ItemType Directory $case|Out-Null
      $script:installRoot=Join-Path $case 'installed';New-Item -ItemType Directory $script:installRoot|Out-Null
      $payload=Join-Path $case 'payload';New-Item -ItemType Directory $payload|Out-Null
      [IO.File]::WriteAllText((Join-Path $payload 'rustdesk.exe'),'verified-new-exe')
      [IO.File]::WriteAllText((Join-Path $payload 'librustdesk.dll'),'verified-new-core')
      [IO.File]::WriteAllText((Join-Path $payload 'new-only.dll'),'verified-new-only')
      $next=@(Get-RuntimeInventory $payload)
      Copy-VerifiedRuntime $backup $script:installRoot $oldFiles
      for($i=0;$i -lt 2;$i++){if($combination -band (1 -shl $i)){Copy-UpdateFile (Join-Path $payload $oldFiles[$i].path) (Join-Path $script:installRoot $oldFiles[$i].path)}}
      Copy-UpdateFile (Join-Path $payload 'new-only.dll') (Join-Path $script:installRoot 'new-only.dll')
      [IO.File]::WriteAllText((Join-Path $script:installRoot 'customer-config.txt'),'customer-updated-this-during-backup')
      $script:journalPath=Join-Path $case 'journal.json'
      $script:journal=@{phase='replacing';recovery_attempts=0;backup=$backup;old_files=$oldFiles;new_files=$next;job=@{old_version='3.1.2'}}
      function Stop-UpdateProcesses {}
      function Start-UpdateService {}
      function Get-UpdateReport {return @{version='3.1.2';identity_preserved=$true}}
      function Invoke-UpdateCore {param($Mode);return @{}}
      function Send-UpdateAction {param($Action,$Report,$Code);Assert ($Action -eq 'rollback' -and $Report.inventory_verified) 'Rollback not verified'}
      Restore-UpdateBackup
      Assert-RuntimeInventory $script:installRoot $oldFiles
      Assert (!(Test-Path (Join-Path $script:installRoot 'new-only.dll'))) 'Owned new-only file retained'
      Assert ([IO.File]::ReadAllText((Join-Path $script:installRoot 'customer-config.txt')) -ceq 'customer-updated-this-during-backup') 'Customer data overwritten'
      Assert ($script:journal.phase -eq 'rolled_back' -and $script:journal.recovery_attempts -eq 1) 'Durable rollback phase missing'
    }
  }
  Check 'Unknown changed runtime bytes prevent rollback deletion and preserve evidence' {
    $target=Join-Path $script:installRoot 'rustdesk.exe';[IO.File]::WriteAllText($target,'unknown-third-party-change')
    Reject {Restore-UpdateBackup}
    Assert ([IO.File]::ReadAllText($target) -ceq 'unknown-third-party-change') 'Unknown runtime bytes changed'
  }
  Check 'Lost verified-success response retains the new runtime and the uncertain fleet slot' {
    $script:journal=@{phase='verifying';pending_action=$null};$script:actions=New-Object Collections.Generic.List[string]
    function Restore-UpdateBackup {throw 'must_not_restore_after_lost_success_ack'}
    function Send-UpdateAction {param($Action,$Report,$Code);$script:actions.Add($Action)}
    Handle-UpdateCycleFailure 'network_lost'
    Assert ($script:actions.Count -eq 1 -and $script:actions[0] -eq 'uncertain') 'Lost success response released fleet or restored runtime'
  }
  Check 'A rejected signature fails the unpermitted job instead of retrying installation' {
    $script:journal=@{phase='offered';pending_action=$null};$script:actions=New-Object Collections.Generic.List[string]
    function Send-UpdateAction {param($Action,$Report,$Code);$script:actions.Add($Action)}
    function Complete-UpdateJob {param($Phase);$script:journal.phase=$Phase}
    Handle-UpdateCycleFailure 'release_signature_invalid'
    Assert ($script:actions.Count -eq 1 -and $script:actions[0] -eq 'fail' -and $script:journal.phase -eq 'failed') 'Untrusted package did not fail safely'
  }
  Check 'A lost rollback acknowledgement finishes local recovery after verified server readback' {
    $script:root=$scratch;$script:installRoot=$installed;Copy-VerifiedRuntime $backup $installed $oldFiles
    $job=[pscustomobject]@{id=[guid]::NewGuid().ToString();fence=[guid]::NewGuid().ToString();state='unknown';old_version='3.1.2'}
    $script:journal=@{job=$job;phase='rolled_back';pending_action=$null;release=@{sha256='a'*64};old_files=$oldFiles;new_files=$newFiles}
    $script:journalPath=Join-Path $scratch 'rollback-reply.json';$script:completed=$false
    function Assert-PrivateUpdateDirectory($Root) {}
    function Invoke-OfficeUpdate($Endpoint,$Body){return [pscustomobject]@{job=$job}}
    function Get-Service {param($Name);return @{Status='Running'}}
    function Get-UpdateReport {return @{version='3.1.2';identity_preserved=$true}}
    function Send-UpdateAction {param($Action,$Report,$Code);Assert ($Action -eq 'rollback' -and $Report.inventory_verified) 'Rollback readback not verified'}
    function Complete-UpdateJob {param($Phase);Assert ($Phase -eq 'rolled_back') 'Wrong recovered phase';$script:completed=$true}
    Invoke-UpdateCycle
    Assert $script:completed 'Confirmed rollback did not finish tray/retention recovery'
  }
  Check 'Office-signed unsigned package is hash-checked before extraction; corrupted data never executes' {
    $script:fixtureInstaller=Join-Path $scratch 'unsigned-fixture.exe';[IO.File]::WriteAllText($script:fixtureInstaller,'synthetic-never-executed-payload')
    $release=[pscustomobject]@{verification='office-ed25519-v1';size_bytes=(Get-Item $script:fixtureInstaller).Length;sha256=(Get-FileHash $script:fixtureInstaller -Algorithm SHA256).Hash.ToLowerInvariant()}
    $script:started=0
    function Start-Process {param($FilePath,$ArgumentList,$WindowStyle,[switch]$PassThru,[switch]$Wait);$script:started++;Assert ($ArgumentList[0] -ceq '--office-update-extract') 'Non-extraction invocation';return @{ExitCode=0}}
    Expand-OfficeUpdatePayload $script:fixtureInstaller (Join-Path $scratch 'fake-payload-output') $release
    Assert ($script:started -eq 1) 'Verified unsigned fixture was not offered for extraction'
    [IO.File]::WriteAllText($script:fixtureInstaller,'changed')
    Reject {Expand-OfficeUpdatePayload $script:fixtureInstaller (Join-Path $scratch 'fake-payload-output') $release}
    Assert ($script:started -eq 1) 'Changed bytes reached execution'
  }
  foreach($policy in @('hash-only','none','authenticode')) {
    $invalidPolicy=$policy
    Check "Unapproved verification policy $invalidPolicy cannot execute an installer" {
      function Start-Process {throw 'must_not_execute'}
      Reject {Expand-OfficeUpdatePayload $script:fixtureInstaller (Join-Path $scratch 'fake-payload-output') ([pscustomobject]@{verification=$invalidPolicy})}
    }
  }
  foreach($nativeCode in @(577,1260)) {
    $blockedCode=$nativeCode
    Check "Windows policy rejection $blockedCode is reported without weakening protection" {
      $release=[pscustomobject]@{verification='office-ed25519-v1';size_bytes=(Get-Item $script:fixtureInstaller).Length;sha256=(Get-FileHash $script:fixtureInstaller -Algorithm SHA256).Hash.ToLowerInvariant()}
      function Start-Process {throw (New-Object ComponentModel.Win32Exception($blockedCode))}
      $code='';try{Expand-OfficeUpdatePayload $script:fixtureInstaller (Join-Path $scratch 'blocked-payload-output') $release}catch{$code=$_.Exception.Message}
      Assert ($code -ceq 'windows_policy_blocked') 'Policy rejection was not classified'
      $script:journal=@{phase='offered';pending_action=$null};$script:actions=New-Object Collections.Generic.List[string]
      function Send-UpdateAction {param($Action,$Report,$Code);$script:actions.Add($Action)}
      function Complete-UpdateJob {param($Phase);$script:journal.phase=$Phase}
      Handle-UpdateCycleFailure $code
      Assert ($script:actions.Count -eq 1 -and $script:actions[0] -eq 'fail') 'Policy rejection did not stop distribution'
    }
  }
  Check 'A blocked child exit cannot become successful extraction' {
    $release=[pscustomobject]@{verification='office-ed25519-v1';size_bytes=(Get-Item $script:fixtureInstaller).Length;sha256=(Get-FileHash $script:fixtureInstaller -Algorithm SHA256).Hash.ToLowerInvariant()}
    function Start-Process {return @{ExitCode=-1073740760}}
    $code='';try{Expand-OfficeUpdatePayload $script:fixtureInstaller (Join-Path $scratch 'blocked-exit-output') $release}catch{$code=$_.Exception.Message}
    Assert ($code -ceq 'windows_policy_blocked') 'Blocked exit became success'
  }
  Check 'Hidden main window and helpers are tolerated; session windows still block' {
    foreach($line in @('"C:\Program Files\rd-cl\rd-cl.exe"','"C:\Program Files\rd-cl\rd-cl.exe" ','C:\rd-cl\rd-cl.exe','"C:\Program Files\rd-cl\rd-cl.exe" --tray','"C:\Program Files\rd-cl\rd-cl.exe" --server')) {
      Assert (Test-UpdateTolerableCoreProcess $line) "Tolerable process blocked: $line"
    }
    foreach($line in @('"C:\Program Files\rd-cl\rd-cl.exe" --cm','"C:\Program Files\rd-cl\rd-cl.exe" --connect 123456789','"C:\Program Files\rd-cl\rd-cl.exe" --install','"C:\Program Files\rd-cl\rd-cl.exe" rustdesk://connection/new/1','"C:\Program Files\rd-cl\rd-cl.exe" --cm-no-ui')) {
      Assert (!(Test-UpdateTolerableCoreProcess $line)) "Session window accepted: $line"
    }
  }
  Check 'Settings diagnostics and wake helpers do not block replacement' {
    Assert (Test-UpdateTolerableCoreProcess '"C:\Program Files\rd-cl\rd-cl.exe" --office-install-readiness') 'Readiness helper was not tolerated'
    Assert (Test-UpdateTolerableCoreProcess '"C:\Program Files\rd-cl\rd-cl.exe" --office-update-request') 'Wake helper was not tolerated'
    Assert (!(Test-UpdateTolerableCoreProcess '"C:\Program Files\rd-cl\rd-cl.exe" --office-update-request --connect 123456789')) 'Wake helper accepted extra arguments'
  }
  Check 'Native source has no UAC bypass, upstream-update enable or arbitrary execution endpoint' {
    $text=Get-Content -Raw -LiteralPath $Source
    Assert ($text -notmatch '(?i)Set-ExecutionPolicy|ExecutionPolicy\s+Bypass|Invoke-Expression|Restart-Computer') 'Unapproved bypass/reboot found'
    Assert ($text -match 'MaximumRedirection 0' -and $text -match '--office-update-verify') 'Trust boundary missing'
  }
  $result=@{status='PASS';source_sha256=(Get-FileHash -LiteralPath $Source -Algorithm SHA256).Hash.ToLowerInvariant();tests=$passed.Count;names=@($passed);product_installation='NOT_RUN';service_changes='NOT_RUN';network='NOT_RUN';fixture=$scratch}
  if($Output){[IO.File]::WriteAllText($Output,($result|ConvertTo-Json -Depth 5))}
  $result|ConvertTo-Json -Depth 5
} finally {
  # Only the owned synthetic test directory; no product/profile/cache paths.
  if($scratch -and $scratch -like (Join-Path ([IO.Path]::GetTempPath()) 'rdcl-update-fixture-*')){Remove-Item -LiteralPath $scratch -Recurse -Force}
}
