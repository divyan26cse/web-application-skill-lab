param(
    [int]$Port = 0
)

$ErrorActionPreference = 'Stop'

# Ensure TLS 1.2 for outbound HTTPS calls to Gemini API (required in Windows PowerShell 5.1)
try {
    [System.Net.ServicePointManager]::SecurityProtocol = `
        [System.Net.SecurityProtocolType]::Tls12 -bor `
        [System.Net.SecurityProtocolType]::Tls11 -bor `
        [System.Net.SecurityProtocolType]::Tls
} catch {
    [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
}

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$PublicDir = [System.IO.Path]::GetFullPath((Join-Path $ScriptDir 'public'))
$EnvFilePath = Join-Path $ScriptDir '.env'

function Read-DotEnv {
    param([string]$Path)
    $values = @{}
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return $values
    }
    try {
        $lines = Get-Content -LiteralPath $Path -Encoding UTF8 -ErrorAction Stop
        foreach ($line in $lines) {
            $trimmed = $line.Trim()
            if (-not $trimmed -or $trimmed.StartsWith('#')) { continue }
            $eqIndex = $trimmed.IndexOf('=')
            if ($eqIndex -lt 1) { continue }
            $key = $trimmed.Substring(0, $eqIndex).Trim()
            $val = $trimmed.Substring($eqIndex + 1).Trim()
            if (($val.StartsWith('"') -and $val.EndsWith('"') -and $val.Length -ge 2) -or
                ($val.StartsWith("'") -and $val.EndsWith("'") -and $val.Length -ge 2)) {
                $val = $val.Substring(1, $val.Length - 2)
            }
            $values[$key] = $val
        }
    } catch {
        Write-Warning "Could not read .env file: $($_.Exception.Message)"
    }
    return $values
}

function Get-ServerConfig {
    $dotEnv = Read-DotEnv -Path $EnvFilePath

    $apiKey = $env:GEMINI_API_KEY
    if ([string]::IsNullOrWhiteSpace($apiKey) -and $dotEnv.ContainsKey('GEMINI_API_KEY')) {
        $apiKey = $dotEnv['GEMINI_API_KEY']
    }
    $apiKey = if ($null -ne $apiKey) { $apiKey.Trim() } else { '' }

    $isPlaceholder = ($apiKey -eq '' -or $apiKey -eq 'your_gemini_api_key_here' -or $apiKey -match '^<.*>$')

    $model = $env:GEMINI_MODEL
    if ([string]::IsNullOrWhiteSpace($model) -and $dotEnv.ContainsKey('GEMINI_MODEL')) {
        $model = $dotEnv['GEMINI_MODEL']
    }
    if ([string]::IsNullOrWhiteSpace($model)) {
        $model = 'gemini-flash-latest'
    } else {
        $model = $model.Trim()
    }

    $cfgPort = 3000
    if ($Port -gt 0) {
        $cfgPort = $Port
    } elseif ($env:PORT -and ($env:PORT -as [int])) {
        $cfgPort = [int]$env:PORT
    } elseif ($dotEnv.ContainsKey('PORT') -and ($dotEnv['PORT'] -as [int])) {
        $cfgPort = [int]$dotEnv['PORT']
    }

    return [PSCustomObject]@{
        ApiKey        = $apiKey
        IsConfigured  = (-not $isPlaceholder)
        Model         = $model
        Port          = $cfgPort
    }
}

function Get-MimeType {
    param([string]$FilePath)
    switch ([System.IO.Path]::GetExtension($FilePath).ToLowerInvariant()) {
        '.html' { return 'text/html; charset=utf-8' }
        '.css'  { return 'text/css; charset=utf-8' }
        '.js'   { return 'application/javascript; charset=utf-8' }
        '.json' { return 'application/json; charset=utf-8' }
        '.svg'  { return 'image/svg+xml' }
        '.png'  { return 'image/png' }
        '.jpg'  { return 'image/jpeg' }
        '.jpeg' { return 'image/jpeg' }
        '.webp' { return 'image/webp' }
        '.ico'  { return 'image/x-icon' }
        '.txt'  { return 'text/plain; charset=utf-8' }
        default { return 'application/octet-stream' }
    }
}

function Get-StatusText {
    param([int]$Code)
    switch ($Code) {
        200 { return 'OK' }
        204 { return 'No Content' }
        400 { return 'Bad Request' }
        401 { return 'Unauthorized' }
        403 { return 'Forbidden' }
        404 { return 'Not Found' }
        405 { return 'Method Not Allowed' }
        413 { return 'Payload Too Large' }
        429 { return 'Too Many Requests' }
        500 { return 'Internal Server Error' }
        502 { return 'Bad Gateway' }
        503 { return 'Service Unavailable' }
        default { return 'OK' }
    }
}

function Send-HttpResponse {
    param(
        [System.Net.Sockets.NetworkStream]$Stream,
        [int]$StatusCode,
        [string]$ContentType,
        [byte[]]$BodyBytes,
        [bool]$IsHead = $false,
        [string]$CacheControl = 'no-store'
    )
    if ($null -eq $BodyBytes) { $BodyBytes = [byte[]]@() }
    $statusText = Get-StatusText -Code $StatusCode
    $csp = "default-src 'self'; style-src 'self' 'unsafe-inline' https://fonts.googleapis.com; font-src 'self' https://fonts.gstatic.com; img-src 'self' data:; script-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'self';"

    $headerBuilder = New-Object System.Text.StringBuilder
    [void]$headerBuilder.Append("HTTP/1.1 $StatusCode $statusText`r`n")
    [void]$headerBuilder.Append("Content-Type: $ContentType`r`n")
    [void]$headerBuilder.Append("Content-Length: $($BodyBytes.Length)`r`n")
    [void]$headerBuilder.Append("Connection: close`r`n")
    [void]$headerBuilder.Append("Cache-Control: $CacheControl`r`n")
    [void]$headerBuilder.Append("X-Content-Type-Options: nosniff`r`n")
    [void]$headerBuilder.Append("X-Frame-Options: DENY`r`n")
    [void]$headerBuilder.Append("Referrer-Policy: no-referrer`r`n")
    [void]$headerBuilder.Append("Content-Security-Policy: $csp`r`n")
    [void]$headerBuilder.Append("`r`n")

    $headerBytes = [System.Text.Encoding]::ASCII.GetBytes($headerBuilder.ToString())
    $Stream.Write($headerBytes, 0, $headerBytes.Length)
    if (-not $IsHead -and $BodyBytes.Length -gt 0) {
        $Stream.Write($BodyBytes, 0, $BodyBytes.Length)
    }
    $Stream.Flush()
}

function Send-JsonResponse {
    param(
        [System.Net.Sockets.NetworkStream]$Stream,
        [int]$StatusCode,
        [object]$Data,
        [bool]$IsHead = $false
    )
    $json = $Data | ConvertTo-Json -Depth 15 -Compress
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    Send-HttpResponse -Stream $Stream -StatusCode $StatusCode -ContentType 'application/json; charset=utf-8' -BodyBytes $bytes -IsHead $IsHead -CacheControl 'no-store'
}

function Read-HttpRequest {
    param([System.Net.Sockets.NetworkStream]$Stream)

    $headerStream = New-Object System.IO.MemoryStream
    $buffer = New-Object byte[] 1
    $maxHeaders = 16384
    $tail = New-Object 'System.Collections.Generic.List[byte]'

    while ($true) {
        $read = $Stream.Read($buffer, 0, 1)
        if ($read -le 0) {
            return $null
        }
        $b = $buffer[0]
        $headerStream.WriteByte($b)
        if ($headerStream.Length -gt $maxHeaders) {
            throw [System.InvalidOperationException]::new('HEADER_TOO_LARGE')
        }
        $tail.Add($b)
        if ($tail.Count -gt 4) { $tail.RemoveAt(0) }
        if ($tail.Count -eq 4 -and $tail[0] -eq 13 -and $tail[1] -eq 10 -and $tail[2] -eq 13 -and $tail[3] -eq 10) {
            break
        }
    }

    $headerText = [System.Text.Encoding]::ASCII.GetString($headerStream.ToArray())
    $lines = $headerText -split "`r`n"
    if ($lines.Count -lt 1 -or [string]::IsNullOrWhiteSpace($lines[0])) {
        return $null
    }

    $requestParts = $lines[0].Split(' ')
    if ($requestParts.Count -lt 2) {
        return $null
    }

    $method = $requestParts[0].ToUpperInvariant()
    $rawTarget = $requestParts[1]
    $qIndex = $rawTarget.IndexOf('?')
    $path = if ($qIndex -ge 0) { $rawTarget.Substring(0, $qIndex) } else { $rawTarget }

    $headers = @{}
    for ($i = 1; $i -lt $lines.Count; $i++) {
        $hLine = $lines[$i]
        if ([string]::IsNullOrWhiteSpace($hLine)) { continue }
        $colon = $hLine.IndexOf(':')
        if ($colon -gt 0) {
            $hKey = $hLine.Substring(0, $colon).Trim().ToLowerInvariant()
            $hVal = $hLine.Substring($colon + 1).Trim()
            $headers[$hKey] = $hVal
        }
    }

    $body = ''
    $contentLength = 0
    if ($headers.ContainsKey('content-length')) {
        if ([int]::TryParse($headers['content-length'], [ref]$contentLength)) {
            if ($contentLength -lt 0 -or $contentLength -gt 65536) {
                throw [System.InvalidOperationException]::new('PAYLOAD_TOO_LARGE')
            }
            if ($contentLength -gt 0) {
                $bodyBytes = New-Object byte[] $contentLength
                $totalRead = 0
                while ($totalRead -lt $contentLength) {
                    $chunk = $Stream.Read($bodyBytes, $totalRead, $contentLength - $totalRead)
                    if ($chunk -le 0) { break }
                    $totalRead += $chunk
                }
                $body = [System.Text.Encoding]::UTF8.GetString($bodyBytes, 0, $totalRead)
            }
        }
    }

    return [PSCustomObject]@{
        Method  = $method
        Path    = $path
        Headers = $headers
        Body    = $body
    }
}

function Invoke-GeminiExplain {
    param(
        [string]$Topic,
        [string]$ApiKey,
        [string]$PrimaryModel
    )

    $prompt = @"
You are a friendly, patient tutor helping a beginner student understand an academic topic in simple, clear language.

Topic: "$Topic"

Please return a structured JSON object with:
1. "topic": the clean, properly capitalized topic name.
2. "explanation": a warm, beginner-friendly explanation written in simple everyday language (2 to 3 short paragraphs separated by blank lines). Include one relatable real-world analogy so a first-time learner immediately gets it. Avoid unexplained jargon.
3. "keyPoints": an array of EXACTLY 5 concise, high-value bullet points summarizing the most important things to remember. Each point should be 1 clear sentence without leading bullet characters or numbering.
4. "quiz": an array of EXACTLY 3 multiple-choice quiz questions that test understanding of the explanation and key points. Each question object must include:
   - "question": a clear beginner-friendly question string.
   - "options": an array of EXACTLY 4 distinct answer choices (strings, without "A)" / "B)" prefixes).
   - "correctIndex": integer 0, 1, 2, or 3 pointing to the single correct choice in "options".
   - "explanation": a short, encouraging 1-2 sentence explanation of why that answer is correct.

Stay accurate and educational. Never include HTML tags or markdown fences inside the JSON values.
"@

    $payloadObj = @{
        contents = @(
            @{
                role  = 'user'
                parts = @(
                    @{ text = $prompt }
                )
            }
        )
        generationConfig = @{
            temperature      = 0.5
            responseMimeType = 'application/json'
            responseSchema   = @{
                type       = 'OBJECT'
                properties = @{
                    topic       = @{ type = 'STRING' }
                    explanation = @{ type = 'STRING' }
                    keyPoints   = @{
                        type  = 'ARRAY'
                        items = @{ type = 'STRING' }
                    }
                    quiz        = @{
                        type  = 'ARRAY'
                        items = @{
                            type       = 'OBJECT'
                            properties = @{
                                question     = @{ type = 'STRING' }
                                options      = @{
                                    type  = 'ARRAY'
                                    items = @{ type = 'STRING' }
                                }
                                correctIndex = @{ type = 'INTEGER' }
                                explanation  = @{ type = 'STRING' }
                            }
                            required = @('question', 'options', 'correctIndex', 'explanation')
                        }
                    }
                }
                required = @('topic', 'explanation', 'keyPoints', 'quiz')
            }
        }
    }

    $payloadJson = $payloadObj | ConvertTo-Json -Depth 15 -Compress
    $payloadBytes = [System.Text.Encoding]::UTF8.GetBytes($payloadJson)

    $modelsToTry = New-Object 'System.Collections.Generic.List[string]'
    $modelsToTry.Add($PrimaryModel)
    foreach ($fallback in @('gemini-flash-latest', 'gemini-2.5-flash', 'gemini-2.0-flash')) {
        if (-not $modelsToTry.Contains($fallback)) {
            $modelsToTry.Add($fallback)
        }
    }

    $lastErrorStatus = 502
    $lastErrorCode = 'AI_UNAVAILABLE'
    $lastErrorMsg = 'Unable to reach Gemini AI right now.'
    $usedModel = $PrimaryModel
    $rawApiText = $null

    foreach ($modelName in $modelsToTry) {
        $safeModel = [System.Uri]::EscapeDataString($modelName)
        $uri = "https://generativelanguage.googleapis.com/v1beta/models/${safeModel}:generateContent"
        $req = [System.Net.HttpWebRequest]::Create($uri)
        $req.Method = 'POST'
        $req.ContentType = 'application/json; charset=utf-8'
        $req.Timeout = 45000
        $req.ReadWriteTimeout = 45000
        $req.Headers.Add('x-goog-api-key', $ApiKey)
        $req.ContentLength = $payloadBytes.Length

        try {
            $reqStream = $req.GetRequestStream()
            $reqStream.Write($payloadBytes, 0, $payloadBytes.Length)
            $reqStream.Close()

            $resp = $req.GetResponse()
            try {
                $reader = New-Object System.IO.StreamReader($resp.GetResponseStream(), [System.Text.Encoding]::UTF8)
                $rawApiText = $reader.ReadToEnd()
                $reader.Close()
                $usedModel = $modelName
                break
            } finally {
                $resp.Close()
            }
        } catch [System.Net.WebException] {
            $webEx = $_.Exception
            if ($webEx.Response) {
                $httpResp = [System.Net.HttpWebResponse]$webEx.Response
                $statusInt = [int]$httpResp.StatusCode
                $errBody = ''
                try {
                    $errReader = New-Object System.IO.StreamReader($httpResp.GetResponseStream(), [System.Text.Encoding]::UTF8)
                    $errBody = $errReader.ReadToEnd()
                    $errReader.Close()
                } catch {}
                $httpResp.Close()

                $apiDetail = ''
                try {
                    $errJson = $errBody | ConvertFrom-Json
                    if ($errJson.error -and $errJson.error.message) {
                        $apiDetail = [string]$errJson.error.message
                    }
                } catch {}

                # If model was not found, try the next fallback model
                if ($statusInt -eq 404) {
                    $lastErrorStatus = 502
                    $lastErrorCode = 'MODEL_NOT_FOUND'
                    $lastErrorMsg = "The configured Gemini model ('$modelName') was not found."
                    continue
                }

                if ($statusInt -eq 401 -or $statusInt -eq 403 -or ($statusInt -eq 400 -and $apiDetail -match 'API key')) {
                    return [PSCustomObject]@{
                        Ok      = $false
                        Status  = 401
                        Code    = 'INVALID_API_KEY'
                        Message = 'Your Gemini API key was rejected by Google AI. Please double-check GEMINI_API_KEY in your .env file and ensure the Generative Language API is enabled.'
                    }
                }

                if ($statusInt -eq 429) {
                    return [PSCustomObject]@{
                        Ok      = $false
                        Status  = 429
                        Code    = 'RATE_LIMIT'
                        Message = 'Gemini AI rate limit reached. Please wait a few seconds and try again.'
                    }
                }

                if ($statusInt -eq 400) {
                    return [PSCustomObject]@{
                        Ok      = $false
                        Status  = 400
                        Code    = 'BAD_REQUEST'
                        Message = 'Gemini AI could not process that topic request. Please try rephrasing your topic.'
                    }
                }

                return [PSCustomObject]@{
                    Ok      = $false
                    Status  = 502
                    Code    = 'AI_UNAVAILABLE'
                    Message = "Gemini AI returned an error (HTTP $statusInt). Please try again in a moment."
                }
            } elseif ($webEx.Status -eq [System.Net.WebExceptionStatus]::Timeout) {
                return [PSCustomObject]@{
                    Ok      = $false
                    Status  = 504
                    Code    = 'TIMEOUT'
                    Message = 'Gemini AI took too long to respond. Please try again.'
                }
            } else {
                return [PSCustomObject]@{
                    Ok      = $false
                    Status  = 502
                    Code    = 'NETWORK_ERROR'
                    Message = 'Could not connect to the Gemini API. Please check your internet connection and try again.'
                }
            }
        } catch {
            return [PSCustomObject]@{
                Ok      = $false
                Status  = 500
                Code    = 'SERVER_ERROR'
                Message = 'An unexpected server error occurred while contacting Gemini AI.'
            }
        }
    }

    if ([string]::IsNullOrWhiteSpace($rawApiText)) {
        return [PSCustomObject]@{
            Ok      = $false
            Status  = $lastErrorStatus
            Code    = $lastErrorCode
            Message = $lastErrorMsg
        }
    }

    try {
        $apiData = $rawApiText | ConvertFrom-Json
    } catch {
        return [PSCustomObject]@{
            Ok      = $false
            Status  = 502
            Code    = 'INVALID_AI_RESPONSE'
            Message = 'Received an unreadable response from Gemini AI. Please try again.'
        }
    }

    if (-not $apiData.candidates -or $apiData.candidates.Count -lt 1) {
        return [PSCustomObject]@{
            Ok      = $false
            Status  = 502
            Code    = 'EMPTY_AI_RESPONSE'
            Message = 'Gemini AI did not return an explanation for that topic. Please try a different academic topic.'
        }
    }

    $parts = $apiData.candidates[0].content.parts
    if (-not $parts -or $parts.Count -lt 1) {
        return [PSCustomObject]@{
            Ok      = $false
            Status  = 502
            Code    = 'EMPTY_AI_RESPONSE'
            Message = 'Gemini AI returned an empty response. Please try again.'
        }
    }

    $contentText = ''
    foreach ($part in $parts) {
        if ($part.text) {
            $contentText += [string]$part.text
        }
    }

    $contentText = $contentText.Trim()
    # Strip accidental markdown code fences if present
    if ($contentText.StartsWith('```')) {
        $contentText = $contentText -replace '^```(?:json)?\s*', ''
        $contentText = $contentText -replace '\s*```$', ''
        $contentText = $contentText.Trim()
    }

    try {
        $parsed = $contentText | ConvertFrom-Json
    } catch {
        return [PSCustomObject]@{
            Ok      = $false
            Status  = 502
            Code    = 'MALFORMED_AI_JSON'
            Message = 'Gemini AI returned an unexpected format. Please click "Explain with AI" to try again.'
        }
    }

    $cleanTopic = if ($parsed.topic -and -not [string]::IsNullOrWhiteSpace([string]$parsed.topic)) {
        ([string]$parsed.topic).Trim()
    } else {
        $Topic
    }

    $explanation = if ($parsed.explanation) { ([string]$parsed.explanation).Trim() } else { '' }
    $keyPoints = @()
    if ($parsed.keyPoints) {
        foreach ($kp in $parsed.keyPoints) {
            $kpStr = ([string]$kp).Trim()
            if ($kpStr) { $keyPoints += $kpStr }
        }
    }

    $quiz = @()
    if ($parsed.quiz) {
        foreach ($q in $parsed.quiz) {
            $qText = if ($q.question) { ([string]$q.question).Trim() } else { '' }
            $qExp = if ($q.explanation) { ([string]$q.explanation).Trim() } else { '' }
            $opts = @()
            if ($q.options) {
                foreach ($opt in $q.options) {
                    $opts += ([string]$opt).Trim()
                }
            }
            $cIdx = -1
            if ($null -ne $q.correctIndex) {
                try { $cIdx = [int]$q.correctIndex } catch { $cIdx = -1 }
            }
            if ($qText -and $opts.Count -eq 4 -and $cIdx -ge 0 -and $cIdx -le 3 -and $qExp) {
                $quiz += [PSCustomObject]@{
                    question     = $qText
                    options      = $opts
                    correctIndex = $cIdx
                    explanation  = $qExp
                }
            }
        }
    }

    if ([string]::IsNullOrWhiteSpace($explanation) -or $keyPoints.Count -lt 5 -or $quiz.Count -lt 3) {
        return [PSCustomObject]@{
            Ok      = $false
            Status  = 502
            Code    = 'INCOMPLETE_AI_RESPONSE'
            Message = 'Gemini AI returned an incomplete study guide. Please try again.'
        }
    }

    return [PSCustomObject]@{
        Ok   = $true
        Data = [PSCustomObject]@{
            topic       = $cleanTopic
            explanation = $explanation
            keyPoints   = @($keyPoints | Select-Object -First 5)
            quiz        = @($quiz | Select-Object -First 3)
            model       = $usedModel
        }
    }
}

$startupCfg = Get-ServerConfig
$listenPort = $startupCfg.Port

$listener = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Loopback, $listenPort)
try {
    $listener.Start()
} catch {
    Write-Error "Failed to start server on http://127.0.0.1:$listenPort/ : $($_.Exception.Message)"
    exit 1
}

Write-Host ""
Write-Host "=====================================================" -ForegroundColor Cyan
Write-Host "   AI Topic Explainer Server is running!" -ForegroundColor White
Write-Host "   Open in browser: http://localhost:$listenPort" -ForegroundColor Green
Write-Host "   Model: $($startupCfg.Model)" -ForegroundColor Magenta
if ($startupCfg.IsConfigured) {
    Write-Host "   API Key: Configured (kept securely server-side)" -ForegroundColor Green
} else {
    Write-Host "   API Key: NOT CONFIGURED YET" -ForegroundColor Yellow
    Write-Host "   -> Copy .env.example to .env and add GEMINI_API_KEY" -ForegroundColor Yellow
}
Write-Host "   Press Ctrl+C to stop." -ForegroundColor Gray
Write-Host "=====================================================" -ForegroundColor Cyan
Write-Host ""

try {
    while ($true) {
        $client = $null
        try {
            $client = $listener.AcceptTcpClient()
            $client.ReceiveTimeout = 3000
            $client.SendTimeout = 10000
            $stream = $client.GetStream()

            $req = Read-HttpRequest -Stream $stream
            if ($null -eq $req) { continue }

            $isHead = ($req.Method -eq 'HEAD')

            if ($req.Path -eq '/api/health') {
                if ($req.Method -ne 'GET' -and $req.Method -ne 'HEAD') {
                    Send-JsonResponse -Stream $stream -StatusCode 405 -Data @{ error = 'Method not allowed.' } -IsHead $isHead
                    continue
                }
                $cfg = Get-ServerConfig
                Send-JsonResponse -Stream $stream -StatusCode 200 -Data @{
                    ok         = $true
                    configured = $cfg.IsConfigured
                    model      = $cfg.Model
                } -IsHead $isHead
                continue
            }

            if ($req.Path -eq '/api/explain') {
                if ($req.Method -ne 'POST') {
                    Send-JsonResponse -Stream $stream -StatusCode 405 -Data @{ error = 'Please use POST for /api/explain.' }
                    continue
                }

                $bodyObj = $null
                try {
                    if ([string]::IsNullOrWhiteSpace($req.Body)) {
                        throw 'Empty body'
                    }
                    $bodyObj = $req.Body | ConvertFrom-Json
                } catch {
                    Send-JsonResponse -Stream $stream -StatusCode 400 -Data @{
                        error = 'Invalid request body. Please enter a topic and try again.'
                        code  = 'INVALID_JSON'
                    }
                    continue
                }

                $topic = ''
                if ($null -ne $bodyObj.topic) {
                    $topic = ([string]$bodyObj.topic).Trim()
                }

                if ([string]::IsNullOrWhiteSpace($topic)) {
                    Send-JsonResponse -Stream $stream -StatusCode 400 -Data @{
                        error = 'Please enter an academic topic first.'
                        code  = 'EMPTY_TOPIC'
                    }
                    continue
                }

                if ($topic.Length -lt 2) {
                    Send-JsonResponse -Stream $stream -StatusCode 400 -Data @{
                        error = 'Please enter a topic with at least 2 characters.'
                        code  = 'TOPIC_TOO_SHORT'
                    }
                    continue
                }

                if ($topic.Length -gt 200) {
                    Send-JsonResponse -Stream $stream -StatusCode 400 -Data @{
                        error = 'Please keep your topic under 200 characters.'
                        code  = 'TOPIC_TOO_LONG'
                    }
                    continue
                }

                $cfg = Get-ServerConfig
                if (-not $cfg.IsConfigured) {
                    Send-JsonResponse -Stream $stream -StatusCode 503 -Data @{
                        error = 'Gemini API key is not configured on the server yet. Copy .env.example to .env, add your GEMINI_API_KEY, and try again.'
                        code  = 'MISSING_API_KEY'
                    }
                    continue
                }

                $aiResult = Invoke-GeminiExplain -Topic $topic -ApiKey $cfg.ApiKey -PrimaryModel $cfg.Model
                if ($aiResult.Ok) {
                    Send-JsonResponse -Stream $stream -StatusCode 200 -Data $aiResult.Data
                } else {
                    Send-JsonResponse -Stream $stream -StatusCode $aiResult.Status -Data @{
                        error = $aiResult.Message
                        code  = $aiResult.Code
                    }
                }
                continue
            }

            if ($req.Path.StartsWith('/api/')) {
                Send-JsonResponse -Stream $stream -StatusCode 404 -Data @{ error = 'API endpoint not found.' } -IsHead $isHead
                continue
            }

            if ($req.Method -ne 'GET' -and $req.Method -ne 'HEAD') {
                Send-JsonResponse -Stream $stream -StatusCode 405 -Data @{ error = 'Method not allowed.' }
                continue
            }

            # Safe static file serving from public/
            $decodedPath = [System.Uri]::UnescapeDataString($req.Path)
            if ($decodedPath.Contains('..') -or $decodedPath.Contains('\') -or $decodedPath.Contains([char]0)) {
                Send-JsonResponse -Stream $stream -StatusCode 400 -Data @{ error = 'Invalid path.' } -IsHead $isHead
                continue
            }

            if ($decodedPath -eq '/' -or $decodedPath -eq '') {
                $decodedPath = '/index.html'
            }

            $relPath = $decodedPath.TrimStart('/').Replace('/', [System.IO.Path]::DirectorySeparatorChar)
            $fullPath = [System.IO.Path]::GetFullPath((Join-Path $PublicDir $relPath))
            $allowedPrefix = $PublicDir.TrimEnd([System.IO.Path]::DirectorySeparatorChar) + [System.IO.Path]::DirectorySeparatorChar

            if (-not $fullPath.StartsWith($allowedPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                Send-JsonResponse -Stream $stream -StatusCode 403 -Data @{ error = 'Forbidden.' } -IsHead $isHead
                continue
            }

            if (-not (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
                $notFoundBytes = [System.Text.Encoding]::UTF8.GetBytes('<h1>404 - Not Found</h1>')
                Send-HttpResponse -Stream $stream -StatusCode 404 -ContentType 'text/html; charset=utf-8' -BodyBytes $notFoundBytes -IsHead $isHead
                continue
            }

            $fileBytes = [System.IO.File]::ReadAllBytes($fullPath)
            $mime = Get-MimeType -FilePath $fullPath
            $cacheHdr = if ($decodedPath -eq '/index.html') { 'no-store' } else { 'no-cache' }
            Send-HttpResponse -Stream $stream -StatusCode 200 -ContentType $mime -BodyBytes $fileBytes -IsHead $isHead -CacheControl $cacheHdr
        } catch [System.InvalidOperationException] {
            try {
                if ($client -and $client.Connected) {
                    $errCode = if ($_.Exception.Message -eq 'PAYLOAD_TOO_LARGE') { 413 } else { 400 }
                    Send-JsonResponse -Stream $client.GetStream() -StatusCode $errCode -Data @{ error = 'Request was too large or invalid.' }
                }
            } catch {}
        } catch [System.IO.IOException] {
            # Client disconnected or idle preconnect timed out - safely ignore
        } catch {
            Write-Warning "Request error: $($_.Exception.Message)"
        } finally {
            if ($client) {
                try { $client.Close() } catch {}
            }
        }
    }
} finally {
    $listener.Stop()
}
