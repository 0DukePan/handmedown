# End-to-end proof for transport security: brain over HTTPS/WSS, agent with a trusted CA.
#
#   scripts\e2e-tls.ps1
#
# It starts a real brain with HAND_TLS_CERT/HAND_TLS_KEY, checks that HTTP clients without the CA are
# rejected, joins a real agent with --ca, submits a job over HTTPS and waits for it to finish.
#
# The certificate under scripts\fixtures\tls is a localhost-only test fixture. It is not a secret and
# must never be used for anything but this proof.

[CmdletBinding()]
param(
    [int]$Port = 4320,
    [int]$TimeoutSeconds = 90
)

$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$brainDir = Join-Path $repo 'brain'
$agentDir = Join-Path $repo 'agent'
$helper = Join-Path $repo 'scripts\proof-helper.ps1'
$certPath = Join-Path $repo 'scripts\fixtures\tls\localhost-cert.pem'
$keyPath = Join-Path $repo 'scripts\fixtures\tls\localhost-key.pem'

$bootstrap = Join-Path (Split-Path -Parent $repo) '_bootstrap'
if (Test-Path -LiteralPath (Join-Path $bootstrap 'env.ps1')) { . (Join-Path $bootstrap 'env.ps1') | Out-Null }

if (-not (Test-Path -LiteralPath $certPath) -or -not (Test-Path -LiteralPath $keyPath)) {
    throw 'the localhost TLS fixture is missing from scripts\fixtures\tls'
}

# curl.exe pins trust to the fixture with --cacert: no system changes, no validation callback.
$curl = (Get-Command curl.exe -ErrorAction SilentlyContinue)
if (-not $curl) { throw 'curl.exe not found: it is needed to probe the HTTPS dashboard' }

$script:failures = New-Object 'System.Collections.Generic.List[string]'
function Check([string]$Name, [bool]$Ok, [string]$Detail = '') {
    if ($Ok) {
        Write-Host ("  PASS  {0}" -f $Name) -ForegroundColor Green
    } else {
        Write-Host ("  FAIL  {0}{1}" -f $Name, $(if ($Detail) { " - $Detail" } else { '' })) -ForegroundColor Red
        $script:failures.Add($Name)
    }
}

function Get-Text([string]$Url) {
    $body = & $curl.Source --silent --show-error --fail --cacert $certPath $Url 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "curl $Url failed: $($body | Out-String)"
    }
    return ($body | Out-String)
}

function Wait-Https([string]$Url, [int]$Seconds) {
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $deadline) {
        & $curl.Source --silent --fail --cacert $certPath $Url 2>$null | Out-Null
        if ($LASTEXITCODE -eq 0) { return $true }
        Start-Sleep -Milliseconds 250
    }
    return $false
}

function Get-State([string]$Base) {
    Get-Text "$Base/api/state" | ConvertFrom-Json
}

$work = Join-Path $env:TEMP ('hand-e2e-tls-' + [guid]::NewGuid().ToString('n'))
New-Item -ItemType Directory -Force -Path $work | Out-Null
$base = "https://127.0.0.1:$Port"
$token = 'tls-proof-token'

$env:HAND_PORT = "$Port"
$env:HAND_DATA = Join-Path $work 'data'
$env:HAND_TOKEN = $token
$env:HAND_TLS_CERT = $certPath
$env:HAND_TLS_KEY = $keyPath
$env:MIX_ENV = 'dev'

$brainProcess = $null
$agentProcess = $null

function Start-Brain {
    $out = Join-Path $work 'brain.out'
    $err = Join-Path $work 'brain.err'
    $mix = (Get-Command mix.bat -ErrorAction SilentlyContinue)
    if (-not $mix) { throw 'mix.bat not found: run _bootstrap\env.ps1 first' }

    Start-Process -FilePath $mix.Source -ArgumentList 'run', '--no-halt' -WorkingDirectory $brainDir `
        -PassThru -WindowStyle Hidden -RedirectStandardOutput $out -RedirectStandardError $err
}

try {
    Write-Host 'building hand.exe' -ForegroundColor Cyan
    Push-Location $agentDir
    try {
        & go build -o hand.exe .\cmd\hand
        if ($LASTEXITCODE -ne 0) { throw "go build failed ($LASTEXITCODE)" }
    } finally { Pop-Location }
    $hand = Join-Path $agentDir 'hand.exe'

    Write-Host ''
    Write-Host 'proof 1: brain serves HTTPS and advertises wss/join over https' -ForegroundColor Cyan
    $brainProcess = Start-Brain
    $up = Wait-Https "$base/health" $TimeoutSeconds
    Check 'brain answers /health over HTTPS with the fixture trusted' $up "$base/health"
    if (-not $up) {
        $errText = Get-Content -LiteralPath (Join-Path $work 'brain.err') -Raw -ErrorAction SilentlyContinue
        throw "brain did not start. stderr:`n$errText"
    }

    $page = Get-Text "$base/?live=0"
    Check 'dashboard renders over HTTPS' ($page -match 'handmedown' -and $page -match 'https://')
    Check 'the join command advertises https, not http' ($page -match 'hand join --brain https://&lt;this-host&gt;:' -and -not ($page -match 'hand join --brain http://'))

    Write-Host ''
    Write-Host 'proof 2: a client that does not trust the certificate is refused' -ForegroundColor Cyan
    # This call is expected to fail and write to stderr, which PowerShell 5.1 turns into a terminating
    # error under 'Stop'. Relax it for this one call and capture the exit code ourselves.
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $noCa = & $hand submit --brain $base --token $token `
            --inputs (Join-Path $repo 'fixtures\samples\*.txt') --shards 1 --outdir (Join-Path $work 'nope') `
            -- powershell.exe -NoProfile -ExecutionPolicy Bypass -File $helper 2>&1
        $noCaExit = $LASTEXITCODE
        $noCaText = ($noCa | Out-String).Trim()
    } finally {
        $ErrorActionPreference = $previous
    }
    Check 'submit without --ca fails' ($noCaExit -ne 0) "exit=$noCaExit output=$noCaText"
    Check 'the refusal names the certificate problem' ($noCaText -match 'certificate|x509') $noCaText

    Write-Host ''
    Write-Host 'proof 3: an agent trusts the certificate and joins over WSS' -ForegroundColor Cyan
    $agentOut = Join-Path $work 'agent.out'
    $agentErr = Join-Path $work 'agent.err'
    $agentProcess = Start-Process -FilePath $hand `
        -ArgumentList 'join', '--brain', $base, '--token', $token, '--ca', $certPath `
        -WorkingDirectory $work -PassThru -WindowStyle Hidden `
        -RedirectStandardOutput $agentOut -RedirectStandardError $agentErr

    $deadline = (Get-Date).AddSeconds(30)
    $nodeCount = 0
    while ((Get-Date) -lt $deadline) {
        try {
            $state = Get-State $base
            $nodeCount = @($state.nodes).Count
            if ($nodeCount -ge 1) { break }
        } catch { }
        Start-Sleep -Milliseconds 300
    }
    Check 'the fleet shows one device over WSS' ($nodeCount -eq 1) "nodes=$nodeCount"
    if ($nodeCount -lt 1) {
        $agentText = Get-Content -LiteralPath $agentOut -Raw -ErrorAction SilentlyContinue
        $agentErrText = Get-Content -LiteralPath $agentErr -Raw -ErrorAction SilentlyContinue
        Write-Host "agent stdout: $agentText" -ForegroundColor DarkGray
        Write-Host "agent stderr: $agentErrText" -ForegroundColor DarkGray
    }

    Write-Host ''
    Write-Host 'proof 4: a job submitted over HTTPS is leased and completed' -ForegroundColor Cyan
    $submit = & $hand submit --brain $base --token $token --ca $certPath `
        --inputs (Join-Path $repo 'fixtures\samples\*.txt') --shards 1 --outdir (Join-Path $work 'out') `
        -- powershell.exe -NoProfile -ExecutionPolicy Bypass -File $helper 2>&1
    Check 'submit accepted over HTTPS with --ca' ($LASTEXITCODE -eq 0) ($submit | Out-String).Trim()

    $jobId = $null
    if (($submit | Out-String) -match 'job\s+([0-9a-f]+)') { $jobId = $Matches[1] }

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    $job = $null
    while ((Get-Date) -lt $deadline) {
        $state = Get-State $base
        $job = @($state.state.jobs) | Where-Object { $_.id -eq $jobId } | Select-Object -First 1
        if ($job -and $job.status -in @('done', 'partial', 'conflicted')) { break }
        Start-Sleep -Milliseconds 300
    }
    Check 'the job completed over the TLS link' ($job -and $job.status -eq 'done') "status=$($job.status)"

    $outputs = @(Get-ChildItem -LiteralPath (Join-Path $work 'out') -Recurse -File -ErrorAction SilentlyContinue)
    Check 'outputs landed on disk' ($outputs.Count -eq 5) "files=$($outputs.Count)"
}
catch {
    Write-Host ''
    Write-Host ("tls proof aborted: {0}" -f $_.Exception.Message) -ForegroundColor Red
    $script:failures.Add('exception')
}
finally {
    foreach ($process in @($agentProcess, $brainProcess)) {
        if ($process -and -not $process.HasExited) { Stop-Process -Id $process.Id -Force -ErrorAction SilentlyContinue }
    }
    foreach ($vm in @(Get-Process -Name 'erl*', 'beam*', 'werl*' -ErrorAction SilentlyContinue)) {
        if ($vm.StartTime -gt (Get-Date).AddMinutes(-5)) { Stop-Process -Id $vm.Id -Force -ErrorAction SilentlyContinue }
    }
}

Write-Host ''
if ($script:failures.Count -eq 0) {
    Write-Host 'TLS PROOF: all checks passed' -ForegroundColor Green
    Write-Host "  work directory kept for inspection: $work" -ForegroundColor DarkGray
    exit 0
}

Write-Host ("TLS PROOF: {0} check(s) failed" -f $script:failures.Count) -ForegroundColor Red
foreach ($failure in $script:failures) { Write-Host "  - $failure" -ForegroundColor Red }
Write-Host "  work directory: $work" -ForegroundColor DarkGray
exit 1
