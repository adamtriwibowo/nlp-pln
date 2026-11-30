# Send everything that is not in git to the VPS: corpus PDFs, a database dump, model names and the
# setup script. No API key or token is sent.
#   .\infra\kirim-ke-vps.ps1 -Ip 203.0.113.7
param(
  [string]$Ip = "",
  [string]$User = "root",
  [int]$Port = 22,
  [switch]$TanpaDatabase,
  [string]$StageOnly = ""   # only build the upload folder here (for testing)
)
$ErrorActionPreference = "Stop"
$root = Split-Path $PSScriptRoot -Parent
if (-not $Ip -and -not $StageOnly) { $Ip = Read-Host "Alamat IP VPS" }

$parent = if ($StageOnly) { $StageOnly } else { Join-Path $env:TEMP ("k2-" + [guid]::NewGuid().ToString("N")) }
$stage = Join-Path $parent "k2-upload"
New-Item -ItemType Directory -Force $stage | Out-Null
$utf8 = New-Object System.Text.UTF8Encoding($false)
function Write-Lf([string]$path, [string]$text) { [IO.File]::WriteAllText($path, ($text -replace "`r`n", "`n"), $utf8) }

try {
  $pdfs = @(Get-ChildItem (Join-Path $root "data\raw") -Filter *.pdf)
  if ($pdfs.Count -eq 0) { throw "Tidak ada PDF di data\raw." }
  $pdfs | Copy-Item -Destination $stage

  $uploads = Join-Path $root "data\manifest.uploads.yaml"
  if (Test-Path $uploads) { Copy-Item $uploads $stage }

  # bash needs LF line endings, whatever git did on this machine
  Write-Lf (Join-Path $stage "vps-setup.sh") ([IO.File]::ReadAllText((Join-Path $PSScriptRoot "vps-setup.sh")))

  $envFile = Join-Path $root ".env"
  if (Test-Path $envFile) {
    # model names only; secrets are never copied
    $models = Get-Content $envFile | Where-Object { $_ -match '^(LLM_MODEL|JUDGE_MODEL|EMBEDDING_MODEL)=' }
    if ($models) { Write-Lf (Join-Path $stage "models.env") (($models -join "`n") + "`n") }
  }

  if (-not $TanpaDatabase) {
    Write-Host "Menyalin database lokal (kontainer infra-db-1)..."
    docker start infra-db-1 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Kontainer infra-db-1 tidak bisa dinyalakan. Nyalakan Docker Desktop, atau pakai -TanpaDatabase." }
    $ready = $false
    foreach ($i in 1..30) {
      docker exec infra-db-1 pg_isready -h 127.0.0.1 -U k2 -d k2rag | Out-Null
      if ($LASTEXITCODE -eq 0) { $ready = $true; break }
      Start-Sleep -Seconds 2
    }
    if (-not $ready) { throw "Database lokal belum siap." }
    docker exec infra-db-1 pg_dump -U k2 -d k2rag -Fc -f /tmp/k2rag.dump
    if ($LASTEXITCODE -ne 0) { throw "pg_dump gagal." }
    docker cp infra-db-1:/tmp/k2rag.dump (Join-Path $stage "k2rag.dump")
    if ($LASTEXITCODE -ne 0) { throw "Gagal menyalin dump dari kontainer." }
    docker exec infra-db-1 rm /tmp/k2rag.dump
  }

  Get-ChildItem $stage | ForEach-Object { "  {0,-34} {1,10:N0} B" -f $_.Name, $_.Length }
  if ($StageOnly) { Write-Host "Folder unggahan dibuat di $stage"; return }

  Write-Host "Mengirim ke ${User}@${Ip} (masukkan kata sandi SSH bila diminta)..."
  scp -P $Port -r $stage "${User}@${Ip}:"
  if ($LASTEXITCODE -ne 0) { throw "scp gagal. Periksa IP, pengguna, port, dan kata sandi." }

  Write-Host ""
  Write-Host "Terkirim. Sekarang masuk ke VPS:  ssh -p $Port ${User}@${Ip}"
  Write-Host "lalu tempelkan:"
  Write-Host ""
  Write-Host "    bash ~/k2-upload/vps-setup.sh" -ForegroundColor Green
}
finally {
  # the dump contains asked questions and review scores: do not leave it in the temp folder
  if (-not $StageOnly -and (Test-Path $parent)) { Remove-Item -Recurse -Force $parent }
}
