[CmdletBinding()]
param(
  [int]$Port = 8080,
  [string]$Root = "C:\Lab\SecurityBaseline"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$dashRoot = Join-Path $Root "dashboards"
if (-not (Test-Path $dashRoot)) { throw "No existe: $dashRoot" }

$listener = New-Object System.Net.HttpListener
$listener.Prefixes.Add("http://localhost:$Port/")
$listener.Start()

Write-Host "Serving $dashRoot at http://localhost:$Port/" -ForegroundColor Green
Write-Host "Open: http://localhost:$Port/index.html" -ForegroundColor Green
Write-Host "CTRL+C para parar" -ForegroundColor Yellow

function Get-ContentType([string]$path) {
  switch ([IO.Path]::GetExtension($path).ToLowerInvariant()) {
    ".html" { "text/html; charset=utf-8" }
    ".js"   { "application/javascript; charset=utf-8" }
    ".css"  { "text/css; charset=utf-8" }
    ".json" { "application/json; charset=utf-8" }
    ".csv"  { "text/csv; charset=utf-8" }
    ".png"  { "image/png" }
    ".jpg"  { "image/jpeg" }
    ".jpeg" { "image/jpeg" }
    default { "application/octet-stream" }
  }
}

try {
  while ($listener.IsListening) {
    $ctx = $listener.GetContext()
    $req = $ctx.Request
    $res = $ctx.Response

    $path = $req.Url.AbsolutePath.TrimStart("/")
    if ([string]::IsNullOrWhiteSpace($path)) { $path = "index.html" }

    # Seguridad: evitar path traversal
    $path = $path -replace "/", "\"
    if ($path -match "\.\.") { $res.StatusCode = 400; $res.Close(); continue }

    # Permitimos servir /reports/_latest/* desde la raíz del repo
    # - index.html usa ../reports/_latest/...
    # - al servir desde dashboards, mapeamos dos raíces:
    #   1) dashboards\ (por defecto)
    #   2) raíz del repo (para ../reports)
    $file = Join-Path $dashRoot $path
    if (-not (Test-Path $file)) {
      $file = Join-Path $Root $path
    }

    if (-not (Test-Path $file)) {
      $res.StatusCode = 404
      $bytes = [Text.Encoding]::UTF8.GetBytes("404 Not Found: $path")
      $res.OutputStream.Write($bytes,0,$bytes.Length)
      $res.Close()
      continue
    }

    $res.StatusCode = 200
    $res.ContentType = Get-ContentType $file

    $bytes = [IO.File]::ReadAllBytes($file)
    $res.ContentLength64 = $bytes.Length
    $res.OutputStream.Write($bytes,0,$bytes.Length)
    $res.Close()
  }
}
finally {
  $listener.Stop()
  $listener.Close()
}
