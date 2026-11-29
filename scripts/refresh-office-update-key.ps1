[CmdletBinding()]
param (
    [Parameter(Mandatory)]
    [ValidatePattern('\A[A-Za-z0-9_-]{1,80}\z')]
    [string]$ExpectedKeyId
)

$ErrorActionPreference = 'Stop'

function Assert-PlainPath([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force
    while ($null -ne $item) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw 'An rd-cl path redirects to another location.'
        }
        if ($item -is [IO.DirectoryInfo]) { $item = $item.Parent }
        else { $item = $item.Directory }
    }
}

function Assert-PrivatePath([string]$Path) {
    Assert-PlainPath $Path
    $acl = Get-Acl -LiteralPath $Path
    $sid = [Security.Principal.SecurityIdentifier]
    $owners = @('S-1-5-18', 'S-1-5-32-544')
    if ($acl.GetOwner($sid).Value -notin $owners) { throw 'Untrusted owner of rd-cl update state.' }
    foreach ($rule in $acl.GetAccessRules($true, $true, $sid)) {
        if ($rule.AccessControlType -eq 'Allow' -and $rule.IdentityReference.Value -notin $owners) {
            throw 'Untrusted permissions on rd-cl update state.'
        }
    }
}

function Assert-IdleUpdater([string]$JournalPath) {
    if (!(Test-Path -LiteralPath $JournalPath)) { return }
    Assert-PrivatePath $JournalPath
    $journal = Get-Content -LiteralPath $JournalPath -Raw | ConvertFrom-Json
    if ($journal.phase -in @('backed_up', 'replacing', 'replaced', 'restoring', 'restored', 'verifying') -or
        $journal.pending_action.action -eq 'permit' -or
        ($journal.phase -notin @('complete', 'cancelled', 'failed', 'rolled_back') -and
            $journal.job.state -in @('ready', 'installing', 'verifying'))) {
        throw 'An update is in progress. Retry after it reaches a final state.'
    }
}

$user = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($user)
if ($user.IsSystem -or !$principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Run elevated as the Windows user whose rd-cl is enrolled in Office.'
}
$root = Join-Path ([Environment]::GetFolderPath('CommonApplicationData')) 'ExantasRdclUpdates'
$path = Join-Path $root 'machine.json'
$journalPath = Join-Path $root 'journal.json'
$registrationPath = Join-Path $root 'registration.lock'
$workerPath = Join-Path $root 'worker.lock'
$marker = Join-Path $root 'stop-requested'
foreach ($file in @($root, $path, $registrationPath, $workerPath)) {
    if (Test-Path -LiteralPath $file) { Assert-PrivatePath $file }
}
Assert-PrivatePath $root
Assert-PrivatePath $path
$registration = [IO.File]::Open($registrationPath, 'OpenOrCreate', 'ReadWrite', 'None')
$worker = $null
$ownsMarker = $false
$temporary = $null
try {
    if (Test-Path -LiteralPath $marker) { throw 'The updater is already stopped for maintenance or removal.' }
    Assert-IdleUpdater $journalPath
    $machine = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    $guid = [guid]::Empty
    if ($machine.schema -ne 1 -or $machine.registered -ne $true -or
        ![guid]::TryParseExact([string]$machine.device_id, 'D', [ref]$guid) -or
        ![guid]::TryParseExact([string]$machine.installation_id, 'D', [ref]$guid) -or
        $machine.peer_id -cnotmatch '\A[0-9]{6,16}\z' -or $machine.token_hash -cnotmatch '\A[a-f0-9]{64}\z' -or
        !$machine.encrypted_token -or !$machine.trusted_keys) {
        throw 'An existing Office update registration is required.'
    }

    $profileConfig = Join-Path ([Environment]::GetFolderPath('ApplicationData')) 'Exantas Support\config\Exantas Support_local.toml'
    Assert-PlainPath $profileConfig
    if ((Get-Item -LiteralPath $profileConfig).Length -gt 1MB) { throw 'Unexpected rd-cl profile size.' }
    $profileText = [IO.File]::ReadAllText($profileConfig)
    $matches = [regex]::Matches($profileText, '(?m)^[ \t]*["'']exantas\.office\.device_token["''][ \t]*=[ \t]*["'']dpapi:v1:([A-Za-z0-9+/]+={0,2})["''][ \t]*\r?$')
    if ($matches.Count -ne 1) { throw 'The current Windows user has no protected Office device credential.' }
    Add-Type -AssemblyName System.Security
    Add-Type -AssemblyName System.Net.Http
    try {
        $plain = [Security.Cryptography.ProtectedData]::Unprotect(
            [Convert]::FromBase64String($matches[0].Groups[1].Value), $null, 'CurrentUser')
        $token = [Text.Encoding]::UTF8.GetString($plain)
    } catch {
        throw 'Windows could not unlock the Office credential for the current user.'
    } finally {
        if ($plain) { [Array]::Clear($plain, 0, $plain.Length) }
    }
    if ($token -cnotmatch '\Ardev_[A-Za-z0-9_-]{43}\z') { throw 'Invalid Office device credential.' }

    $handler = [Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $false
    $handler.UseCookies = $false
    $handler.UseDefaultCredentials = $false
    $client = [Net.Http.HttpClient]::new($handler)
    $response = $null
    $content = $null
    try {
        $client.Timeout = [TimeSpan]::FromSeconds(20)
        $client.MaxResponseContentBufferSize = 65536
        $client.DefaultRequestHeaders.Authorization = [Net.Http.Headers.AuthenticationHeaderValue]::new('Bearer', $token)
        $body = @{ installation_id=$machine.installation_id; peer_id=$machine.peer_id; token_hash=$machine.token_hash }
        $content = [Net.Http.StringContent]::new(($body | ConvertTo-Json -Compress), [Text.Encoding]::UTF8, 'application/json')
        $response = $client.PostAsync('https://api-office.exantas.eu/api/v1/rustdesk-devices/updates/bootstrap', $content).GetAwaiter().GetResult()
        if (!$response.IsSuccessStatusCode) { throw 'Office rejected the registration.' }
        $reply = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult() | ConvertFrom-Json
    } catch {
        throw 'Office did not confirm the existing update registration.'
    } finally {
        if ($response) { $response.Dispose() }
        if ($content) { $content.Dispose() }
        $client.Dispose()
        $token = $null
    }

    if ($reply.registered -ne $true -or $reply.update_protocol -ne 2 -or $reply.device_id -cne $machine.device_id) {
        throw 'Office returned a different or unconfirmed device registration.'
    }
    $offered = @($reply.trusted_keys.PSObject.Properties | Where-Object Name -CEQ $ExpectedKeyId)
    if ($offered.Count -ne 1 -or $offered[0].Value -cnotmatch '\A[A-Za-z0-9+/]{43}=\z' -or
        [Convert]::FromBase64String($offered[0].Value).Length -ne 32) {
        throw 'Office did not provide the expected Ed25519 key.'
    }
    $pins = @($machine.trusted_keys.PSObject.Properties)
    foreach ($pin in $pins) {
        $current = @($reply.trusted_keys.PSObject.Properties | Where-Object Name -CEQ $pin.Name)
        if ($current.Count -ne 1 -or $current[0].Value -cne $pin.Value) {
            throw 'Office did not confirm an existing trusted key.'
        }
    }
    if ($ExpectedKeyId -cin $pins.Name) {
        Write-Output "Office update key already trusted ($ExpectedKeyId)."
        return
    }
    if ($ExpectedKeyId -in $pins.Name -or $pins.Count -ge 8) { throw 'The trusted key list cannot accept this key.' }

    # Drain the updater without stopping the RustDesk service or removing its recovery task.
    $stop = [IO.File]::Open($marker, 'CreateNew', 'Write', 'None')
    $ownsMarker = $true
    try {
        $bytes = [Text.Encoding]::ASCII.GetBytes('stop')
        $stop.Write($bytes, 0, $bytes.Length)
        $stop.Flush($true)
    } finally { $stop.Dispose() }

    $deadline = [DateTime]::UtcNow.AddSeconds(20)
    do {
        try { $worker = [IO.File]::Open($workerPath, 'OpenOrCreate', 'ReadWrite', 'None') }
        catch [IO.IOException] { Start-Sleep -Milliseconds 500 }
    } while (!$worker -and [DateTime]::UtcNow -lt $deadline)
    if (!$worker) { throw 'The updater is busy. Retry when it is idle.' }
    Assert-IdleUpdater $journalPath
    $after = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
    if (($after | ConvertTo-Json -Depth 16 -Compress) -cne ($machine | ConvertTo-Json -Depth 16 -Compress)) {
        throw 'The updater changed its local registration. Retry once it is idle.'
    }
    $after.trusted_keys | Add-Member -NotePropertyName $ExpectedKeyId -NotePropertyValue $offered[0].Value
    $temporary = Join-Path $root ('key-refresh-' + [guid]::NewGuid().ToString('N') + '.tmp')
    $stream = [IO.File]::Open($temporary, 'CreateNew', 'Write', 'None')
    try {
        $bytes = [Text.Encoding]::UTF8.GetBytes(($after | ConvertTo-Json -Depth 16 -Compress))
        $stream.Write($bytes, 0, $bytes.Length)
        $stream.Flush($true)
    } finally { $stream.Dispose() }
    [IO.File]::Replace($temporary, $path, [NullString]::Value)
    Write-Output "Office update key added ($ExpectedKeyId)."
} finally {
    try {
        if ($temporary -and (Test-Path -LiteralPath $temporary)) { Remove-Item -LiteralPath $temporary }
        if ($worker) { $worker.Dispose() }
    } finally {
        try {
            if ($ownsMarker) { Remove-Item -LiteralPath $marker }
        } finally { $registration.Dispose() }
    }
}
