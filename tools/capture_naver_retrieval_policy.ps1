<#
Downloads only the Naver image-search HTML named in a harness plan or failed
results file.  It never reads application data or API keys.

Example:
  .\tools\capture_naver_retrieval_policy.ps1 `
    -InputPath build\retrieval-policy-eval\baseline\naver-query-plan.json `
    -CacheDirectory build\retrieval-policy-eval\baseline\naver-html
#>
param(
  [Parameter(Mandatory = $true)][string]$InputPath,
  [Parameter(Mandatory = $true)][string]$CacheDirectory
)

$ErrorActionPreference = 'Stop'
$document = Get-Content -Raw -LiteralPath $InputPath | ConvertFrom-Json
$queries = if ($document.queries) {
  $document.queries | ForEach-Object { $_.naverQuery }
} elseif ($document.results) {
  $document.results | ForEach-Object {
    $_.attempts | Where-Object { $_.engine -eq 'naver' -and $_.status -ne 'ok' } | ForEach-Object { $_.query }
  }
} else {
  throw 'Expected queries (plan) or results (missing-attempt report).'
}

New-Item -ItemType Directory -Force -Path $CacheDirectory | Out-Null
$headers = @{ 'User-Agent' = 'Mozilla/5.0' }
$saved = 0
foreach ($query in @($queries | Where-Object { $_ } | Select-Object -Unique)) {
  $bytes = [Text.Encoding]::UTF8.GetBytes([string]$query)
  $hash = ([Security.Cryptography.SHA256]::Create().ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') }) -join ''
  $target = Join-Path $CacheDirectory "$hash.html"
  if (Test-Path -LiteralPath $target) { continue }
  $uri = 'https://search.naver.com/search.naver?where=image&query=' + [uri]::EscapeDataString($query)
  $response = Invoke-WebRequest -UseBasicParsing -Headers $headers -Uri $uri -TimeoutSec 20
  $html = [string]$response.Content
  if ($html -match '비정상적인 접근|자동입력 방지|검색 이용이.{0,15}제한|접근이 일시적으로 제한') {
    throw 'Naver temporarily restricted search. Stopping capture.'
  }
  if ($html -notmatch '"originalUrl"\s*:|검색결과가 없습니다|검색 결과가 없습니다') {
    throw 'Unrecognized Naver response. Stopping without caching this document.'
  }
  [IO.File]::WriteAllText($target, $html, [Text.UTF8Encoding]::new($false))
  $saved++
}
Write-Output "saved=$saved cache=$CacheDirectory"
