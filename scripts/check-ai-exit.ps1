# check-ai-exit.ps1 - Probe outbound IP, region, and reachability for major AI services.
# Compatible with Windows PowerShell 5.1 and PowerShell 7+.

param(
    [string]$Proxy = "",
    [int]$TimeoutSec = 8,
    [switch]$NoColor,
    [switch]$Help
)

if ($Help) {
    Write-Output "Usage: .\check-ai-exit.ps1 [-Proxy <URL>] [-TimeoutSec <SEC>] [-NoColor] [-Help]"
    Write-Output ""
    Write-Output "Options:"
    Write-Output "  -Proxy <URL>       Optional HTTP proxy URL (e.g. http://127.0.0.1:7890)"
    Write-Output "  -TimeoutSec <SEC>  Per-request timeout in seconds (default: 8)"
    Write-Output "  -NoColor           Disable colored output"
    Write-Output "  -Help              Show this help message and exit"
    exit 0
}

if ($TimeoutSec -lt 1) {
    Write-Error "TimeoutSec must be a positive integer."
    exit 2
}

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch {
    # Ignore if runtime manages protocols automatically.
}

$UserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

function Write-ColorText {
    param(
        [string]$Text,
        [string]$Color = "Gray",
        [switch]$NoNewline
    )
    if ($NoColor) {
        if ($NoNewline) { Write-Host -NoNewline $Text } else { Write-Host $Text }
    } else {
        if ($NoNewline) { Write-Host -NoNewline $Text -ForegroundColor $Color } else { Write-Host $Text -ForegroundColor $Color }
    }
}

function Invoke-ProbeRequest {
    param(
        [string]$Url,
        [bool]$FollowRedirect = $false
    )
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $result = [PSCustomObject]@{
        Success    = $false
        StatusCode = 0
        LatencyMs  = "-"
        Body       = ""
        CfMitigate = ""
        Location   = ""
        ErrorText  = ""
    }

    $params = @{
        Uri             = $Url
        Method          = "Get"
        TimeoutSec      = $TimeoutSec
        UserAgent       = $UserAgent
        UseBasicParsing = $true
        ErrorAction     = "Stop"
    }
    if (-not $FollowRedirect) {
        $params["MaximumRedirection"] = 0
    } else {
        $params["MaximumRedirection"] = 5
    }
    if ($Proxy) {
        $params["Proxy"] = $Proxy
    }

    try {
        $resp = Invoke-WebRequest @params
        $sw.Stop()
        $result.Success = $true
        $result.StatusCode = [int]$resp.StatusCode
        $result.LatencyMs = "{0}ms" -f $sw.ElapsedMilliseconds
        if ($resp.Content) {
            $content = [string]$resp.Content
            if ($content.Length -gt 8192) { $content = $content.Substring(0, 8192) }
            $result.Body = $content
        }
        if ($resp.Headers["cf-mitigated"]) { $result.CfMitigate = [string]$resp.Headers["cf-mitigated"] }
        if ($resp.Headers["Location"]) { $result.Location = [string]$resp.Headers["Location"] }
    } catch [System.Net.WebException] {
        $sw.Stop()
        $result.LatencyMs = "{0}ms" -f $sw.ElapsedMilliseconds
        $webResp = $_.Exception.Response
        if ($null -ne $webResp) {
            try {
                $httpResp = [System.Net.HttpWebResponse]$webResp
                $result.StatusCode = [int]$httpResp.StatusCode
                if ($httpResp.Headers["cf-mitigated"]) { $result.CfMitigate = [string]$httpResp.Headers["cf-mitigated"] }
                if ($httpResp.Headers["Location"]) { $result.Location = [string]$httpResp.Headers["Location"] }
                $stream = $httpResp.GetResponseStream()
                if ($null -ne $stream) {
                    $reader = New-Object System.IO.StreamReader($stream)
                    $text = $reader.ReadToEnd()
                    $reader.Close()
                    if ($text.Length -gt 8192) { $text = $text.Substring(0, 8192) }
                    $result.Body = $text
                }
                $result.Success = $true
            } catch {
                $result.ErrorText = $_.Exception.Message
            }
        } else {
            $result.ErrorText = $_.Exception.Message
        }
    } catch {
        $sw.Stop()
        $result.LatencyMs = "{0}ms" -f $sw.ElapsedMilliseconds
        $result.ErrorText = $_.Exception.Message
    }

    return $result
}

function Get-TraceField {
    param([string]$Body, [string]$Key)
    foreach ($line in ($Body -split "`r?`n")) {
        $prefix = "$Key="
        if ($line.StartsWith($prefix)) {
            return $line.Substring($prefix.Length).Trim()
        }
    }
    return "-"
}

function Get-TraceLoc {
    param([string]$TraceUrl)
    $r = Invoke-ProbeRequest -Url $TraceUrl -FollowRedirect $false
    if ($r.Success -and $r.StatusCode -eq 200) {
        return (Get-TraceField -Body $r.Body -Key "loc")
    }
    return "-"
}

$script:OkCount = 0
$script:WarnCount = 0
$script:BadCount = 0

function Add-ResultRow {
    param(
        [string]$Service,
        [string]$Endpoint,
        [int]$HttpCode,
        [string]$Latency,
        [string]$Level,
        [string]$Status,
        [string]$Detail
    )
    $color = "Gray"
    if ($Level -eq "ok") {
        $color = "Green"
        $script:OkCount++
    } elseif ($Level -eq "warn") {
        $color = "Yellow"
        $script:WarnCount++
    } else {
        $color = "Red"
        $script:BadCount++
    }
    $codeStr = "{0:D3}" -f $HttpCode
    $prefix = "{0,-18} {1,-38} {2,-5} {3,-8} " -f $Service, $Endpoint, $codeStr, $Latency
    $statusCol = "{0,-18} " -f $Status
    Write-ColorText -Text $prefix -Color "Gray" -NoNewline
    Write-ColorText -Text $statusCol -Color $color -NoNewline
    Write-Host $Detail
}

Write-ColorText -Text "AI Exit Health Check" -Color "Cyan"
if ($Proxy) {
    Write-Host "Proxy   : $Proxy"
} else {
    Write-Host "Proxy   : (direct / system proxy)"
}
Write-Host "Timeout : ${TimeoutSec}s per endpoint"
Write-Host ("Time    : " + (Get-Date).ToUniversalTime().ToString("yyyy-MM-dd HH:mm:ss 'UTC'"))
Write-Host ""

# 1. Cloudflare trace summary
$cfTrace = Invoke-ProbeRequest -Url "https://www.cloudflare.com/cdn-cgi/trace" -FollowRedirect $false
$cfIp = "-"; $cfLoc = "-"; $cfColo = "-"; $cfWarp = "-"
if ($cfTrace.Success -and $cfTrace.StatusCode -eq 200) {
    $cfIp = Get-TraceField -Body $cfTrace.Body -Key "ip"
    $cfLoc = Get-TraceField -Body $cfTrace.Body -Key "loc"
    $cfColo = Get-TraceField -Body $cfTrace.Body -Key "colo"
    $cfWarp = Get-TraceField -Body $cfTrace.Body -Key "warp"
}

# Optional ipinfo enrichment
$ipOrg = "-"; $ipCity = "-"; $ipCountry = "-"
$ipInfoResp = Invoke-ProbeRequest -Url "https://ipinfo.io/json" -FollowRedirect $false
if ($ipInfoResp.Success -and $ipInfoResp.StatusCode -eq 200 -and $ipInfoResp.Body) {
    try {
        $infoObj = $ipInfoResp.Body | ConvertFrom-Json
        if ($infoObj.org) { $ipOrg = [string]$infoObj.org }
        if ($infoObj.city) { $ipCity = [string]$infoObj.city }
        if ($infoObj.country) { $ipCountry = [string]$infoObj.country }
    } catch {
        # Fallback to "-" when response is not valid JSON.
    }
}

Write-ColorText -Text "Outbound Summary" -Color "White"
Write-Host "  Exit IP : $cfIp"
Write-Host "  Country : $cfLoc (ipinfo: $ipCountry, city: $ipCity)"
Write-Host "  CF POP  : $cfColo (warp: $cfWarp)"
Write-Host "  ASN/Org : $ipOrg"
Write-Host ""

$header = "{0,-18} {1,-38} {2,-5} {3,-8} {4,-18} {5}" -f "Service", "Endpoint", "HTTP", "Latency", "Status", "Detail"
Write-ColorText -Text $header -Color "White"
Write-Host ("-" * 108)

if ($cfTrace.Success -and $cfTrace.StatusCode -eq 200) {
    Add-ResultRow -Service "Cloudflare Edge" -Endpoint "www.cloudflare.com/cdn-cgi/trace" -HttpCode $cfTrace.StatusCode -Latency $cfTrace.LatencyMs -Level "ok" -Status "OK" -Detail "loc=$cfLoc colo=$cfColo"
} else {
    Add-ResultRow -Service "Cloudflare Edge" -Endpoint "www.cloudflare.com/cdn-cgi/trace" -HttpCode $cfTrace.StatusCode -Latency $cfTrace.LatencyMs -Level "bad" -Status "Unreachable" -Detail $cfTrace.ErrorText
}

function Test-ApiEndpoint {
    param([string]$Service, [string]$Label, [string]$Url)
    $r = Invoke-ProbeRequest -Url $Url -FollowRedirect $false
    $lvl = "warn"; $st = "Check"; $det = "unexpected status"
    if (-not $r.Success -or $r.StatusCode -eq 0) {
        $lvl = "bad"; $st = "Unreachable"; $det = $r.ErrorText
    } elseif ($r.Body -match "unsupported_country|region is not supported|country_not_supported") {
        $lvl = "bad"; $st = "Blocked (Region)"; $det = "region restricted"
    } elseif ($r.StatusCode -eq 403 -and ($r.CfMitigate -match "challenge" -or $r.Body -match "cf-browser-verification|just a moment|attention required|error code: 1020")) {
        $lvl = "warn"; $st = "Challenge"; $det = "Cloudflare WAF/1020"
    } elseif ($r.StatusCode -in 400, 401, 405) {
        $lvl = "ok"; $st = "OK (API Reachable)"; $det = "auth/method required as expected"
    } elseif ($r.StatusCode -eq 200) {
        $lvl = "ok"; $st = "OK"; $det = "reachable"
    } elseif ($r.StatusCode -eq 403) {
        $lvl = "bad"; $st = "Blocked (403)"; $det = "access denied"
    } elseif ($r.StatusCode -eq 429) {
        $lvl = "warn"; $st = "Rate Limited"; $det = "HTTP 429"
    }
    Add-ResultRow -Service $Service -Endpoint $Label -HttpCode $r.StatusCode -Latency $r.LatencyMs -Level $lvl -Status $st -Detail $det
}

function Test-WebEndpoint {
    param([string]$Service, [string]$Label, [string]$Url, [string]$TraceUrl = "")
    $locPrefix = ""
    $locPad = ""
    if ($TraceUrl) {
        $loc = Get-TraceLoc -TraceUrl $TraceUrl
        $locPrefix = "loc=$loc"
        $locPad = "loc=$loc "
    }
    $r = Invoke-ProbeRequest -Url $Url -FollowRedirect $false
    $lvl = "warn"; $st = "Check"; $det = if ($locPrefix) { $locPrefix } else { "unexpected status" }
    if (-not $r.Success -or $r.StatusCode -eq 0) {
        $lvl = "bad"; $st = "Unreachable"; $det = $r.ErrorText
    } elseif ($r.Body -match "unsupported_country|not available in your country|unavailable in your region|app unavailable|cannot currently be used in your country") {
        $lvl = "bad"; $st = "Blocked (Region)"; $det = "${locPad}region restricted"
    } elseif ($r.Location -match "unavailable|unsupported|sorry") {
        $lvl = "bad"; $st = "Blocked (Region)"; $det = "${locPad}redirected to block page"
    } elseif ($r.CfMitigate -match "challenge" -or ($r.StatusCode -eq 403 -and $r.Body -match "cf-browser-verification|just a moment|attention required|turnstile|error code: 1020")) {
        $lvl = "warn"; $st = "Challenge"; $det = "${locPad}Cloudflare check"
    } elseif ($r.StatusCode -in 200, 301, 302, 303, 307, 308) {
        $lvl = "ok"; $st = "OK"; $det = if ($locPrefix) { $locPrefix } else { "reachable" }
    } elseif ($r.StatusCode -eq 403) {
        $lvl = "bad"; $st = "Blocked (403)"; $det = "${locPad}access denied"
    } elseif ($r.StatusCode -eq 429) {
        $lvl = "warn"; $st = "Rate Limited"; $det = "${locPad}HTTP 429"
    }
    Add-ResultRow -Service $Service -Endpoint $Label -HttpCode $r.StatusCode -Latency $r.LatencyMs -Level $lvl -Status $st -Detail $det
}

Test-ApiEndpoint -Service "OpenAI API" -Label "api.openai.com/v1/models" -Url "https://api.openai.com/v1/models"
Test-WebEndpoint -Service "ChatGPT Web" -Label "chatgpt.com/" -Url "https://chatgpt.com/" -TraceUrl "https://chatgpt.com/cdn-cgi/trace"
Test-WebEndpoint -Service "Claude Web" -Label "claude.ai/" -Url "https://claude.ai/" -TraceUrl "https://claude.ai/cdn-cgi/trace"
Test-ApiEndpoint -Service "Anthropic API" -Label "api.anthropic.com/v1/messages" -Url "https://api.anthropic.com/v1/messages"

# Google Gemini Web
$gem = Invoke-ProbeRequest -Url "https://gemini.google.com/" -FollowRedirect $true
$gemLvl = "warn"; $gemSt = "Check"; $gemDet = "unexpected status"
if (-not $gem.Success -or $gem.StatusCode -eq 0) {
    $gemLvl = "bad"; $gemSt = "Unreachable"; $gemDet = $gem.ErrorText
} elseif ($gem.Body -match "not supported in your country|isn't currently supported in your country|gemini isn't available in your country") {
    $gemLvl = "bad"; $gemSt = "Blocked (Region)"; $gemDet = "region restricted"
} elseif ($gem.StatusCode -eq 200) {
    $gemLvl = "ok"; $gemSt = "OK"; $gemDet = "reachable"
} elseif ($gem.StatusCode -eq 403) {
    $gemLvl = "bad"; $gemSt = "Blocked (403)"; $gemDet = "access denied"
} elseif ($gem.StatusCode -eq 429) {
    $gemLvl = "warn"; $gemSt = "Rate Limited"; $gemDet = "HTTP 429"
}
Add-ResultRow -Service "Google Gemini" -Endpoint "gemini.google.com/" -HttpCode $gem.StatusCode -Latency $gem.LatencyMs -Level $gemLvl -Status $gemSt -Detail $gemDet

# Gemini API
$gapi = Invoke-ProbeRequest -Url "https://generativelanguage.googleapis.com/" -FollowRedirect $false
$gapiLvl = "warn"; $gapiSt = "Check"; $gapiDet = "unexpected status"
if (-not $gapi.Success -or $gapi.StatusCode -eq 0) {
    $gapiLvl = "bad"; $gapiSt = "Unreachable"; $gapiDet = $gapi.ErrorText
} elseif ($gapi.Body -match "FAILED_PRECONDITION|User location is not supported") {
    $gapiLvl = "bad"; $gapiSt = "Blocked (Region)"; $gapiDet = "location not supported"
} elseif ($gapi.StatusCode -in 400, 401, 403, 404) {
    if ($gapi.StatusCode -eq 403 -and $gapi.Body -match "not supported|forbidden by location") {
        $gapiLvl = "bad"; $gapiSt = "Blocked (Region)"; $gapiDet = "location restricted"
    } else {
        $gapiLvl = "ok"; $gapiSt = "OK (API Reachable)"; $gapiDet = "root endpoint responded"
    }
} elseif ($gapi.StatusCode -eq 200) {
    $gapiLvl = "ok"; $gapiSt = "OK"; $gapiDet = "reachable"
}
Add-ResultRow -Service "Gemini API" -Endpoint "generativelanguage.googleapis.com/" -HttpCode $gapi.StatusCode -Latency $gapi.LatencyMs -Level $gapiLvl -Status $gapiSt -Detail $gapiDet

# Cursor API
$cur = Invoke-ProbeRequest -Url "https://api2.cursor.sh/" -FollowRedirect $false
$curLvl = "warn"; $curSt = "Check"; $curDet = "unexpected status"
if (-not $cur.Success -or $cur.StatusCode -eq 0) {
    $curLvl = "bad"; $curSt = "Unreachable"; $curDet = $cur.ErrorText
} elseif ($cur.CfMitigate -match "challenge") {
    $curLvl = "warn"; $curSt = "Challenge"; $curDet = "Cloudflare check"
} elseif ($cur.StatusCode -in 200, 401, 404, 405, 426) {
    $curLvl = "ok"; $curSt = "OK (Reachable)"; $curDet = "edge responded"
} elseif ($cur.StatusCode -eq 403) {
    $curLvl = "warn"; $curSt = "Check (403)"; $curDet = "auth or policy response"
}
Add-ResultRow -Service "Cursor" -Endpoint "api2.cursor.sh/" -HttpCode $cur.StatusCode -Latency $cur.LatencyMs -Level $curLvl -Status $curSt -Detail $curDet

Test-WebEndpoint -Service "Perplexity" -Label "www.perplexity.ai/" -Url "https://www.perplexity.ai/"
Test-WebEndpoint -Service "xAI Grok" -Label "grok.com/" -Url "https://grok.com/"

Write-Host ""
Write-ColorText -Text "Summary: " -Color "White" -NoNewline
Write-ColorText -Text "$($script:OkCount) OK" -Color "Green" -NoNewline
Write-Host -NoNewline ", "
Write-ColorText -Text "$($script:WarnCount) Warning" -Color "Yellow" -NoNewline
Write-Host -NoNewline ", "
Write-ColorText -Text "$($script:BadCount) Blocked/Unreachable" -Color "Red"
Write-Host "Note: Unauthenticated HTTP probes detect edge routing and region blocks only; confirm login/subscription behavior in a real session."
