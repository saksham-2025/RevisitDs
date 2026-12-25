<#
.SYNOPSIS
  Starts a local Qdrant Vector DB server for RevisitDs (no Docker required).

.DESCRIPTION
  Uses the official Qdrant Windows binary under .\qdrant\ (gitignored).
  On first run (if .\qdrant\qdrant.exe or the Web UI is missing), it downloads
  the latest official releases from GitHub and verifies their SHA-256 digests.

  API:       http://127.0.0.1:6333
  gRPC:      http://127.0.0.1:6334
  Dashboard: http://127.0.0.1:6333/dashboard
  Storage:   .\qdrant\storage
#>

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$QdrantDir    = Join-Path $PSScriptRoot 'qdrant'
$ExePath      = Join-Path $QdrantDir 'qdrant.exe'
$StaticDir    = Join-Path $QdrantDir 'static'
$StorageDir   = Join-Path $QdrantDir 'storage'
$SnapshotsDir = Join-Path $QdrantDir 'snapshots'
$HttpPort     = 6333
$GrpcPort     = 6334

function Test-Sha256IfPresent {
  param(
    [Parameter(Mandatory = $true)][string]$FilePath,
    [string]$ExpectedDigest
  )
  if ([string]::IsNullOrWhiteSpace($ExpectedDigest)) { return }
  $expected = $ExpectedDigest -replace '^sha256:', ''
  $actual   = (Get-FileHash -Algorithm SHA256 -Path $FilePath).Hash.ToLower()
  if ($actual -ne $expected.ToLower()) {
    throw "SHA-256 mismatch for $FilePath (expected $expected, got $actual)"
  }
}

function Get-GitHubReleaseAsset {
  param(
    [Parameter(Mandatory = $true)][string]$Repo,
    [Parameter(Mandatory = $true)][string]$AssetName
  )
  $headers = @{ 'User-Agent' = 'RevisitDs-Local-Qdrant-Setup' }
  $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$Repo/releases/latest" -Headers $headers
  $asset   = $release.assets | Where-Object { $_.name -eq $AssetName } | Select-Object -First 1
  if (-not $asset) {
    throw "Asset '$AssetName' not found in latest release of $Repo."
  }
  return $asset
}

New-Item -ItemType Directory -Force -Path $QdrantDir, $StorageDir, $SnapshotsDir | Out-Null

# Download Qdrant binary if missing
if (-not (Test-Path $ExePath)) {
  Write-Host '[RevisitDs] Downloading latest Qdrant Windows binary...' -ForegroundColor Cyan
  $asset   = Get-GitHubReleaseAsset -Repo 'qdrant/qdrant' -AssetName 'qdrant-x86_64-pc-windows-msvc.zip'
  $zipPath = Join-Path $QdrantDir 'qdrant-windows.zip'
  try {
    Invoke-WebRequest -UseBasicParsing -Uri $asset.browser_download_url -OutFile $zipPath
    Test-Sha256IfPresent -FilePath $zipPath -ExpectedDigest $asset.digest
    Expand-Archive -Path $zipPath -DestinationPath $QdrantDir -Force
  } finally {
    Remove-Item -Force -Path $zipPath -ErrorAction SilentlyContinue
  }
  Write-Host "[RevisitDs] Installed $ExePath" -ForegroundColor Green
}

# Download Qdrant Web UI dashboard if missing
if (-not (Test-Path (Join-Path $StaticDir 'index.html'))) {
  Write-Host '[RevisitDs] Downloading Qdrant Web UI dashboard...' -ForegroundColor Cyan
  $uiAsset = Get-GitHubReleaseAsset -Repo 'qdrant/qdrant-web-ui' -AssetName 'dist-qdrant.zip'
  $uiZip   = Join-Path $QdrantDir 'dist-qdrant.zip'
  $uiTmp   = Join-Path $QdrantDir '_ui_tmp'
  try {
    Invoke-WebRequest -UseBasicParsing -Uri $uiAsset.browser_download_url -OutFile $uiZip
    Test-Sha256IfPresent -FilePath $uiZip -ExpectedDigest $uiAsset.digest
    if (Test-Path $uiTmp) { Remove-Item -Recurse -Force $uiTmp }
    if (Test-Path $StaticDir) { Remove-Item -Recurse -Force $StaticDir }
    Expand-Archive -Path $uiZip -DestinationPath $uiTmp -Force
    $distDir = Join-Path $uiTmp 'dist'
    if (Test-Path $distDir) {
      Move-Item -Path $distDir -Destination $StaticDir
    } else {
      Move-Item -Path $uiTmp -Destination $StaticDir
    }
  } finally {
    Remove-Item -Recurse -Force -Path $uiTmp -ErrorAction SilentlyContinue
    Remove-Item -Force -Path $uiZip -ErrorAction SilentlyContinue
  }
  Write-Host "[RevisitDs] Installed Web UI to $StaticDir" -ForegroundColor Green
}

# Exit cleanly if Qdrant is already listening on port 6333
$portOpen = $false
$tcp = New-Object System.Net.Sockets.TcpClient
try {
  $async = $tcp.BeginConnect('127.0.0.1', $HttpPort, $null, $null)
  if ($async.AsyncWaitHandle.WaitOne(400, $false) -and $tcp.Connected) {
    $tcp.EndConnect($async)
    $portOpen = $true
  }
} catch {} finally {
  $tcp.Close()
}
if ($portOpen) {
  Write-Host "[RevisitDs] Qdrant appears to already be listening on http://localhost:$HttpPort" -ForegroundColor Yellow
  Write-Host "       Dashboard: http://localhost:$HttpPort/dashboard"
  exit 0
}

# Configure local-only Qdrant via environment variables (no hardcoded paths)
$env:QDRANT__SERVICE__HOST                  = '127.0.0.1'
$env:QDRANT__SERVICE__HTTP_PORT             = "$HttpPort"
$env:QDRANT__SERVICE__GRPC_PORT             = "$GrpcPort"
$env:QDRANT__SERVICE__ENABLE_STATIC_CONTENT = 'true'
$env:QDRANT__SERVICE__STATIC_CONTENT_DIR    = $StaticDir
$env:QDRANT__STORAGE__STORAGE_PATH          = $StorageDir
$env:QDRANT__STORAGE__SNAPSHOTS_PATH        = $SnapshotsDir
$env:QDRANT__TELEMETRY_DISABLED             = 'true'

Write-Host '=================================================' -ForegroundColor Cyan
Write-Host '  RevisitDs Local Qdrant Vector DB' -ForegroundColor Cyan
Write-Host "  REST API:  http://localhost:$HttpPort" -ForegroundColor Green
Write-Host "  Dashboard: http://localhost:$HttpPort/dashboard" -ForegroundColor Green
Write-Host "  Storage:   $StorageDir" -ForegroundColor Gray
Write-Host '  Press Ctrl+C to stop.' -ForegroundColor Gray
Write-Host '=================================================' -ForegroundColor Cyan

Push-Location $QdrantDir
try {
  & $ExePath
} finally {
  Pop-Location
}
