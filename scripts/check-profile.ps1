param(
    [switch]$SkipRemote,
    [switch]$AllowPendingPages
)

$ErrorActionPreference = "Stop"

$repoRoot = Split-Path -Parent $PSScriptRoot
$documents = @(
    @{ Name = "README.md"; Path = Join-Path $repoRoot "README.md" },
    @{ Name = "docs/index.html"; Path = Join-Path $repoRoot "docs/index.html" }
)
$failures = [System.Collections.Generic.List[string]]::new()
$protectedUrls = [System.Collections.Generic.List[string]]::new()
$checkedUrls = [System.Collections.Generic.List[string]]::new()

function Get-ProfileUrls([string]$source) {
    return @(
        [regex]::Matches($source, 'https://[^\s)"<]+') |
            ForEach-Object { $_.Value.Replace("&amp;", "&").TrimEnd(".,;") }
    )
}

function Get-RepoKeys([string]$source) {
    $keys = [System.Collections.Generic.List[string]]::new()
    foreach ($match in [regex]::Matches($source, 'https://github\.com/([^/\s"<>)]+)/([^/\s"<>)?#]+)')) {
        $owner = $match.Groups[1].Value
        $name = $match.Groups[2].Value.TrimEnd("/")
        if ($owner -eq "sponsors") {
            continue
        }
        $keys.Add(("{0}/{1}" -f $owner, $name).ToLowerInvariant())
    }
    return @($keys | Sort-Object -Unique)
}

function Get-MarkdownSection([string]$source, [string]$heading) {
    $pattern = '(?ms)^## ' + [regex]::Escape($heading) + '\r?\n(.*?)(?=^## |\z)'
    $match = [regex]::Match($source, $pattern)
    if (-not $match.Success) {
        $failures.Add("README.md is missing the '$heading' section")
        return ""
    }
    return $match.Groups[1].Value
}

function Get-HtmlSection([string]$source, [string]$className) {
    $pattern = '(?s)<section class="' + [regex]::Escape($className) + '"[^>]*>.*?</section>'
    $match = [regex]::Match($source, $pattern)
    if (-not $match.Success) {
        $failures.Add("docs/index.html is missing the '$className' section")
        return ""
    }
    return $match.Value
}

function Add-SetDifference([string]$label, [string[]]$readmeKeys, [string[]]$siteKeys) {
    foreach ($key in @($readmeKeys | Where-Object { $siteKeys -notcontains $_ })) {
        $failures.Add("$label is in README.md but not on the site: $key")
    }
    foreach ($key in @($siteKeys | Where-Object { $readmeKeys -notcontains $_ })) {
        $failures.Add("$label is on the site but not in README.md: $key")
    }
}

$loaded = @{}
foreach ($document in $documents) {
    if (-not (Test-Path -LiteralPath $document.Path -PathType Leaf)) {
        $failures.Add("Missing $($document.Name)")
        continue
    }

    $text = Get-Content -Raw -LiteralPath $document.Path
    $loaded[$document.Name] = $text
    $lines = $text -split "`r?`n"
    for ($index = 0; $index -lt $lines.Count; $index++) {
        if ($lines[$index] -match "[ `t]+$") {
            $failures.Add("$($document.Name):$($index + 1) has trailing whitespace")
        }
    }

    if ($document.Name -eq "README.md") {
        foreach ($line in $lines) {
            if ($line -match "^\s*-\s*$") {
                $failures.Add("README.md has an empty list item")
                break
            }
        }
        if ([regex]::Matches($text, '(?m)^#\s').Count -gt 1) {
            $failures.Add("README.md has more than one Markdown H1")
        }
    }

    if ($text -match '(?i)alt="(?:image|banner|screenshot)"') {
        $failures.Add("$($document.Name) has a placeholder image alternative")
    }

    foreach ($phrase in @(
            "codex-studio",
            "threejs-hud-blueprint",
            "Codex as the main orchestrator"
        )) {
        if ($text.Contains($phrase)) {
            $failures.Add("$($document.Name) still mentions '$phrase'")
        }
    }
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

if ($loaded.Contains("README.md") -and $loaded.Contains("docs/index.html")) {
    $readme = $loaded["README.md"]
    $site = $loaded["docs/index.html"]
    Add-SetDifference "Selected work" (Get-RepoKeys (Get-MarkdownSection $readme "Selected work")) (Get-RepoKeys (Get-HtmlSection $site "work"))
    Add-SetDifference "Agent skills" (Get-RepoKeys (Get-MarkdownSection $readme "Agent skills")) (Get-RepoKeys (Get-HtmlSection $site "skills"))

    $workSection = Get-HtmlSection $site "work"
    $articleCount = [regex]::Matches($workSection, "<article\b").Count
    $eyebrow = [regex]::Match($workSection, "Selected work · 01–(\d+)")
    if (-not $eyebrow.Success) {
        $failures.Add("docs/index.html work section is missing its Selected work count")
    }
    elseif ([int]$eyebrow.Groups[1].Value -ne $articleCount) {
        $failures.Add("docs/index.html says 01–$($eyebrow.Groups[1].Value) but lists $articleCount projects")
    }
}

$urls = [System.Collections.Generic.List[string]]::new()
foreach ($name in @($loaded.Keys)) {
    foreach ($url in @(Get-ProfileUrls $loaded[$name])) {
        if ($urls -notcontains $url) {
            $urls.Add($url)
        }
    }
}

$repoLinks = [ordered]@{}
$otherUrls = [System.Collections.Generic.List[string]]::new()
foreach ($url in @($urls)) {
    if ($url -match '^https://github\.com/([^/]+)/([^/#?]+)/?$') {
        $owner = $Matches[1]
        $name = $Matches[2]
        if ($owner -eq "sponsors") {
            $otherUrls.Add($url)
            continue
        }
        $key = ("{0}/{1}" -f $owner, $name).ToLowerInvariant()
        if (-not $repoLinks.Contains($key)) {
            $repoLinks[$key] = [pscustomobject]@{
                Owner = $owner
                Name = $name
                Url = "https://github.com/$owner/$name"
            }
        }
        continue
    }
    $otherUrls.Add($url)
}

if (-not $SkipRemote) {
    foreach ($url in @($otherUrls)) {
        $checkedUrls.Add($url)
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

    $headers = @{
        "User-Agent" = "gvastethecreator-profile-check"
        "Accept" = "application/vnd.github+json"
    }
    $token = if ($env:GH_TOKEN) { $env:GH_TOKEN } elseif ($env:GITHUB_TOKEN) { $env:GITHUB_TOKEN } else { $null }
    if ($token) {
        $headers["Authorization"] = "Bearer $token"
    }

    foreach ($repo in @($repoLinks.Values)) {
        $checkedUrls.Add($repo.Url)
        try {
            $response = Invoke-WebRequest -Uri "https://api.github.com/repos/$($repo.Owner)/$($repo.Name)" -Headers $headers -MaximumRedirection 0 -SkipHttpErrorCheck -TimeoutSec 20 -ErrorAction SilentlyContinue
        }
        catch {
            $failures.Add("repo check failed for $($repo.Url): $($_.Exception.Message)")
            continue
        }

        $status = [int]$response.StatusCode
        if ($status -in 301, 302, 307, 308) {
            $location = (@($response.Headers.Location) | Where-Object { $_ }) -join ", "
            $detail = $location
            if ($location -match '^https://api\.github\.com/repositories/\d+$') {
                $followed = Invoke-WebRequest -Uri $location -Headers $headers -SkipHttpErrorCheck -TimeoutSec 20 -ErrorAction SilentlyContinue
                if ($followed -and [int]$followed.StatusCode -eq 200) {
                    $followedName = [string]($followed.Content | ConvertFrom-Json).full_name
                    if ($followedName) {
                        $detail = "https://github.com/$followedName"
                    }
                }
            }
            $failures.Add("$($repo.Url) redirects to $detail")
            continue
        }
        if ($status -in 403, 429) {
            $failures.Add("GitHub API refused repo checks at $($repo.Url) ($status)")
            break
        }
        if ($status -eq 404) {
            $failures.Add("$($repo.Url) is missing or private")
            continue
        }
        if ($status -ge 400) {
            $failures.Add("$status $($repo.Url)")
            continue
        }

        $body = $response.Content | ConvertFrom-Json
        $fullName = [string]$body.full_name
        if ($fullName -and ($fullName.ToLowerInvariant() -ne "$($repo.Owner)/$($repo.Name)".ToLowerInvariant())) {
            $failures.Add("$($repo.Url) resolves to $fullName")
        }
        if ($body.private) {
            $failures.Add("$($repo.Url) is private")
        }
        if ($body.archived) {
            $failures.Add("$($repo.Url) is archived")
        }
    }
}

if ($failures.Count -gt 0) {
    foreach ($failure in $failures) {
        Write-Error -ErrorAction Continue $failure
    }
    exit 1
}

$remoteLabel = if ($SkipRemote) {
    "remote links skipped"
}
elseif ($AllowPendingPages) {
    "$($checkedUrls.Count) remote URLs checked; pending Pages 404 allowed; $($protectedUrls.Count) protected endpoint(s)"
}
else {
    "$($checkedUrls.Count) remote URLs checked; $($protectedUrls.Count) protected endpoint(s)"
}
$readmeLines = if ($loaded.Contains("README.md")) { @($loaded["README.md"] -split "`r?`n").Count } else { 0 }
$htmlLines = if ($loaded.Contains("docs/index.html")) { @($loaded["docs/index.html"] -split "`r?`n").Count } else { 0 }
Write-Host "PROFILE_OK: README.md $readmeLines lines, docs/index.html $htmlLines lines, $remoteLabel"
