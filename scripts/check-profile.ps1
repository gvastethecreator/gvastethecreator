param(
    [switch]$SkipRemote,
    [switch]$AllowPendingPages
)

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$readmePath = Join-Path $repoRoot "README.md"
$source = Get-Content -Raw -LiteralPath $readmePath
$failures = [System.Collections.Generic.List[string]]::new()
$protectedUrls = [System.Collections.Generic.List[string]]::new()

$lines = $source -split "`r?`n"
for ($index = 0; $index -lt $lines.Count; $index++) {
    if ($lines[$index] -match "[ `t]+$") {
        $failures.Add("README.md:$($index + 1) has trailing whitespace")
    }

    if ($lines[$index] -match "^\s*-\s*$") {
        $failures.Add("README.md:$($index + 1) has an empty list item")
    }
}

if ([regex]::Matches($source, '(?m)^#\s').Count -gt 1) {
    $failures.Add("README.md has more than one Markdown H1")
}
if ($source -match '(?i)alt="(?:image|banner|screenshot)"') {
    $failures.Add("README.md has a placeholder image alternative")
}

$requiredFiles = @(
    ".github/FUNDING.yml",
    ".github/workflows/ci.yml",
    ".github/workflows/pages.yml",
    "docs/index.html",
    "docs/styles.css"
)
foreach ($relativePath in $requiredFiles) {
    if (-not (Test-Path -LiteralPath (Join-Path $repoRoot $relativePath) -PathType Leaf)) {
        $failures.Add("Missing $relativePath")
    }
}

$urls = [regex]::Matches($source, 'https://[^\s)"<]+') |
    ForEach-Object { $_.Value.Replace("&amp;", "&") } |
    Sort-Object -Unique

if (-not $SkipRemote) {
    foreach ($url in $urls) {
        try {
            $response = Invoke-WebRequest -Uri $url -Method Get -MaximumRedirection 5 -TimeoutSec 20
            if ($response.StatusCode -ge 400) {
                $failures.Add("$($response.StatusCode) $url")
            }
        }
        catch {
            $status = $_.Exception.Response.StatusCode.value__
            if ($status -in 401, 403) {
                $protectedUrls.Add($url)
                continue
            }
            if ($AllowPendingPages -and $status -eq 404 -and $url -eq "https://gvastethecreator.github.io/gvastethecreator/") {
                continue
            }
            $detail = if ($status) { $status } else { $_.Exception.Message }
            $failures.Add("$detail $url")
        }
    }
}

if ($failures.Count -gt 0) {
    $failures | ForEach-Object { Write-Error $_ }
    exit 1
}

$remoteLabel = if ($SkipRemote) {
    "remote links skipped"
}
elseif ($AllowPendingPages) {
    "$($urls.Count) remote URLs checked; pending Pages 404 allowed; $($protectedUrls.Count) protected endpoint(s)"
}
else {
    "$($urls.Count) remote URLs checked; $($protectedUrls.Count) protected endpoint(s)"
}
Write-Host "PROFILE_OK: $($lines.Count) lines, $remoteLabel"
