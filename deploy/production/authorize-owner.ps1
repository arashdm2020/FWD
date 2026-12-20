#requires -Version 5.1
[CmdletBinding(DefaultParameterSetName='Sign')]
param(
    [Parameter(Mandatory, ParameterSetName='Init')][switch]$Initialize,
    [Parameter(ParameterSetName='Sign')][switch]$Authorize,
    [Parameter(ParameterSetName='Sign')][string]$Checklist = '',
    [Parameter(ParameterSetName='Sign')][ValidateRange(1,168)][int]$Hours = 24,
    [string]$Directory = "$env:USERPROFILE\.fwd-release"
)
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$openssl = (Get-Command openssl.exe -ErrorAction Stop).Source
$key = Join-Path $Directory 'owner-ed25519.pem'
$destination = 'root@179.67.199.178'
$ssh = (Get-Command ssh.exe -ErrorAction Stop).Source
$scp = (Get-Command scp.exe -ErrorAction Stop).Source
$identity = Join-Path $env:USERPROFILE '.ssh\id_ed25519'
$opts = @('-i', $identity, '-o', 'IdentitiesOnly=yes', '-o', 'BatchMode=yes', '-o', 'StrictHostKeyChecking=yes')
function Invoke-Checked([string]$Program, [string[]]$Arguments) {
    & $Program @Arguments
    if ($LASTEXITCODE -ne 0) { throw "Command failed: $Program ($LASTEXITCODE)" }
}
if ($Initialize) {
    if (Test-Path -LiteralPath $key) { throw 'Signing key already exists; refusing to overwrite.' }
    if (-not (Test-Path -LiteralPath $Directory)) {
        New-Item -ItemType Directory -Path $Directory | Out-Null
        $acl = New-Object System.Security.AccessControl.DirectorySecurity
        $acl.SetAccessRuleProtection($true, $false)
        $sid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User
        $acl.SetOwner($sid)
        $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($sid, 'FullControl', 'ContainerInherit,ObjectInherit', 'None', 'Allow')
        $acl.AddAccessRule($rule)
        Set-Acl -LiteralPath $Directory -AclObject $acl
    } else {
        throw 'Use a new private directory for initialization; existing directory ACLs were not verified.'
    }
    Invoke-Checked $openssl @('genpkey','-algorithm','ED25519','-out',$key)
    $template = @'
# Owner production readiness review

- [ ] Exact build and acceptance tests verified
- [ ] Database roles, backup and restore verified
- [ ] KYC, RBAC, passkeys and financial stop verified
- [ ] Enabled routes funded and reconciled; unverified routes disabled
- [ ] Settlement procedures and operational operators verified
- [ ] Telegram, HTTPS and recovery procedures verified

Record reviewer, date, findings and references below before signing.
'@
    [IO.File]::WriteAllText((Join-Path $Directory 'readiness.md'), $template, (New-Object Text.UTF8Encoding($false)))
    Write-Host "Key and unchecked checklist created in $Directory. Back up the private key securely offline."
    exit 0
}
if (-not $Authorize) { throw 'Review the checklist, then explicitly use -Authorize.' }
if (-not $Checklist) { $Checklist = Join-Path $Directory 'readiness.md' }
if (-not (Test-Path -LiteralPath $identity -PathType Leaf)) { throw 'SSH identity missing.' }
if (-not (Test-Path -LiteralPath $key -PathType Leaf)) { throw 'Initialize the owner key first.' }
if (-not (Test-Path -LiteralPath $Checklist -PathType Leaf)) { throw 'Readiness checklist missing.' }
$review = [IO.File]::ReadAllText((Resolve-Path -LiteralPath $Checklist).Path)
$required = @(
    'Exact build and acceptance tests verified',
    'Database roles, backup and restore verified',
    'KYC, RBAC, passkeys and financial stop verified',
    'Enabled routes funded and reconciled; unverified routes disabled',
    'Settlement procedures and operational operators verified',
    'Telegram, HTTPS and recovery procedures verified'
)
foreach ($item in $required) {
    if ($review -notmatch ('(?m)^\s*- \[[xX]\] ' + [regex]::Escape($item) + '\s*$')) {
        throw "Checklist item not reviewed: $item"
    }
}
if ($review -match '(?m)^\s*- \[ \]') { throw 'Unchecked checklist items remain.' }
$remoteCommand = 'set -eu; cd /docker/fwd-production-release; s=$(git rev-parse HEAD); git diff --quiet; git diff --cached --quiet; echo $s; docker run --rm --network none --entrypoint sha256sum fwd-production-api:$s /usr/local/bin/fwd-production-api | cut -c 1-64; docker run --rm --network none --entrypoint fwd-production-api fwd-production-api:$s --manifest-digest'
$metadata = @(& $ssh @opts -T $destination $remoteCommand)
if ($LASTEXITCODE -ne 0 -or $metadata.Count -ne 3) { throw 'Could not obtain deployed build metadata.' }
if ($metadata[0] -notmatch '^[0-9a-f]{40}$' -or $metadata[1] -notmatch '^[0-9a-f]{64}$' -or $metadata[2] -notmatch '^[0-9a-f]{64}$') { throw 'Invalid build metadata.' }
$temp = Join-Path ([IO.Path]::GetTempPath()) ('fwd-release-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temp | Out-Null
$stage = '/root/.config/fwd-production-r1/signing-' + [Guid]::NewGuid().ToString('N')
$uploaded = $false
try {
    $now = [DateTime]::UtcNow
    $doc = [ordered]@{
        buildSha256 = $metadata[1]; manifestSha256 = $metadata[2]
        origin = 'https://fwd.foxwd.tech'
        notBefore = $now.AddMinutes(-1).ToString('yyyy-MM-ddTHH:mm:ssZ')
        expiresAt = $now.AddHours($Hours).ToString('yyyy-MM-ddTHH:mm:ssZ')
        evidence = @{ readiness = (Get-FileHash -LiteralPath $Checklist -Algorithm SHA256).Hash.ToLowerInvariant() }
    }
    $json = Join-Path $temp 'release.json'
    [IO.File]::WriteAllText($json, ($doc | ConvertTo-Json -Depth 4 -Compress), (New-Object Text.UTF8Encoding($false)))
    $rawSig = Join-Path $temp 'signature.raw'
    $pubDer = Join-Path $temp 'public.der'
    Invoke-Checked $openssl @('pkeyutl','-sign','-rawin','-inkey',$key,'-in',$json,'-out',$rawSig)
    Invoke-Checked $openssl @('pkey','-in',$key,'-pubout','-outform','DER','-out',$pubDer)
    $der = [IO.File]::ReadAllBytes($pubDer)
    $prefix = [byte[]](0x30,0x2a,0x30,0x05,0x06,0x03,0x2b,0x65,0x70,0x03,0x21,0x00)
    if ($der.Length -ne 44 -or [Convert]::ToBase64String($der[0..11]) -ne [Convert]::ToBase64String($prefix)) { throw 'Unexpected Ed25519 public key format.' }
    [IO.File]::WriteAllText((Join-Path $temp 'release.sig'), [Convert]::ToBase64String([IO.File]::ReadAllBytes($rawSig)), [Text.Encoding]::ASCII)
    [IO.File]::WriteAllText((Join-Path $temp 'release.pub'), [Convert]::ToBase64String($der[12..43]), [Text.Encoding]::ASCII)
    Invoke-Checked $ssh ($opts + @('-T',$destination,"umask 077; mkdir '$stage'"))
    $uploaded = $true
    foreach ($name in @('release.json','release.sig','release.pub')) {
        Invoke-Checked $scp ($opts + @((Join-Path $temp $name), ("${destination}:${stage}/$name")))
    }
    # Never replace a different trusted key automatically. Install the signature last.
    $install = "set -eu; d=/root/.config/fwd-production-r1/secrets/runtime; s=$stage; if test -e `$d/release.pub; then cmp -s `$d/release.pub `$s/release.pub || { echo 'Trusted key differs; manual rotation required' >&2; exit 1; }; fi; install -o 65532 -g 65532 -m 600 `$s/release.pub `$d/release.pub; install -o 65532 -g 65532 -m 600 `$s/release.json `$d/release.json.new; install -o 65532 -g 65532 -m 600 `$s/release.sig `$d/release.sig.new; mv -f `$d/release.json.new `$d/release.json; mv -f `$d/release.sig.new `$d/release.sig"
    Invoke-Checked $ssh ($opts + @('-T',$destination,$install))
    Write-Host "Signed authorization uploaded for commit $($metadata[0]). Release gate unchanged."
} finally {
    if ($uploaded) { & $ssh @opts -T $destination "rm -f -- '$stage/release.json' '$stage/release.sig' '$stage/release.pub'; rmdir -- '$stage'" 2>$null }
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
}
