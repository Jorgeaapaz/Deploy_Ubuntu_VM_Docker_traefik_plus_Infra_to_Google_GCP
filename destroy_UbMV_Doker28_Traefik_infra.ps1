# ============================================================
# Google Cloud VM Teardown — Ubuntu 24.04 + Docker 28 + Traefik v3.3
#   + Infrastructure: MongoDB, PostgreSQL, RustFS, MailHog, Redis
# Removes VM, all attached disks (Docker volumes + certs included),
# instance schedule policy, SSH firewall rule, HTTP/HTTPS firewall rule,
# and service ports firewall rule.
# ============================================================

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# --- Load configuration from .env (must match deploy script) -----------------
$_envFile = Join-Path $PSScriptRoot ".env"
if (-not (Test-Path $_envFile)) {
    Write-Error ".env not found at: $_envFile`nCopy .env.example to .env and fill in your values."
    exit 1
}
Get-Content $_envFile | ForEach-Object {
    if ($_ -match '^\s*([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$') {
        Set-Variable -Name $matches[1] -Value $matches[2]
    }
}
$DISK_NAME        = $VM_NAME          # GCP names the boot disk after the VM by default
$SCHEDULE_POLICY  = "custom-14hr-schedule"
$SCHEDULE_REGION  = "us-south1"

Write-Host "`n=== Google Cloud Teardown (Ubuntu + Docker 28 + Traefik v3.3 + Infra Services) ===" -ForegroundColor Red
Write-Host "Project : $PROJECT"
Write-Host "VM Name : $VM_NAME"
Write-Host "Zone    : $ZONE"
Write-Host ""
Write-Host "Resources to be permanently deleted:" -ForegroundColor Yellow
Write-Host "  - VM instance '$VM_NAME' with all attached disks"
Write-Host "    (includes Docker containers, named volumes: MongoDB, Postgres, RustFS, Redis data"
Write-Host "     and Traefik Let's Encrypt certs)"
Write-Host "  - Schedule policy: $SCHEDULE_POLICY (region: $SCHEDULE_REGION)"
Write-Host "  - Firewall rule: $FW_RULE_SSH  (port 22)"
Write-Host "  - Firewall rule: $FW_RULE_WEB  (ports 80, 443)"
Write-Host "  - Firewall rule: $FW_RULE_SVC  (ports 27017, 5432, 6379)"
Write-Host ""

$confirm = Read-Host "Permanently delete all resources listed above? (yes/no)"
if ($confirm -ne "yes") {
    Write-Host "Aborted." -ForegroundColor Yellow
    exit 0
}

# --- 0. Best-effort: docker compose down on the VM before disk deletion ------
Write-Host "[0/5] Attempting clean docker compose shutdown on VM (best-effort)..." -ForegroundColor Yellow
$vmRunning = gcloud compute instances list `
    --filter="name=$VM_NAME AND zone:$ZONE AND status:RUNNING" `
    --format="value(name)" 2>$null

if ($vmRunning -eq $VM_NAME) {
    try {
        gcloud compute ssh "${SSH_USERNAME}@${VM_NAME}" `
            --zone=$ZONE --project=$PROJECT --quiet `
            --command="cd $TRAEFIK_DIR && docker compose down -v --remove-orphans 2>/dev/null || true"
        Write-Host "      Docker compose shutdown complete." -ForegroundColor Green
    } catch {
        Write-Host "      Could not SSH for clean shutdown (continuing with VM deletion)." -ForegroundColor Gray
    }
} else {
    Write-Host "      VM not running, skipping clean shutdown." -ForegroundColor Gray
}

# --- 1. Detach and delete instance schedule policy ---------------------------
Write-Host "[1/6] Removing schedule policy '$SCHEDULE_POLICY'..." -ForegroundColor Yellow

$existingPolicy = gcloud compute resource-policies list `
    --filter="name=$SCHEDULE_POLICY" `
    --regions=$SCHEDULE_REGION `
    --project=$PROJECT `
    --format="value(name)" 2>$null

if ($existingPolicy -eq $SCHEDULE_POLICY) {
    # Detach from VM first (no-op if VM is already gone, suppressed)
    gcloud compute instances remove-resource-policies $VM_NAME `
        --resource-policies=$SCHEDULE_POLICY `
        --zone=$ZONE `
        --project=$PROJECT `
        --quiet 2>$null
    # Delete the policy itself
    gcloud compute resource-policies delete $SCHEDULE_POLICY `
        --region=$SCHEDULE_REGION `
        --project=$PROJECT `
        --quiet
    Write-Host "      Schedule policy deleted." -ForegroundColor Green
} else {
    Write-Host "      Policy '$SCHEDULE_POLICY' not found, skipping." -ForegroundColor Gray
}

# --- 2. Delete VM instance (with all disks — includes all Docker data) -------
Write-Host "[2/6] Deleting VM instance '$VM_NAME' and all attached disks..." -ForegroundColor Yellow

$existingVm = gcloud compute instances list `
    --filter="name=$VM_NAME AND zone:$ZONE" `
    --format="value(name)" 2>$null

if ($existingVm -eq $VM_NAME) {
    gcloud compute instances delete $VM_NAME `
        --project=$PROJECT `
        --zone=$ZONE `
        --delete-disks=all `
        --quiet
    Write-Host "      VM and all disks deleted (Docker volumes and Traefik certs removed)." -ForegroundColor Green
} else {
    Write-Host "      VM '$VM_NAME' not found, skipping." -ForegroundColor Gray
}

# --- 3. Orphaned boot disk safety net ----------------------------------------
Write-Host "[3/6] Checking for orphaned boot disk '$DISK_NAME'..." -ForegroundColor Yellow

$existingDisk = gcloud compute disks list `
    --filter="name=$DISK_NAME AND zone:$ZONE" `
    --format="value(name)" 2>$null

if ($existingDisk -eq $DISK_NAME) {
    gcloud compute disks delete $DISK_NAME `
        --project=$PROJECT `
        --zone=$ZONE `
        --quiet
    Write-Host "      Orphaned disk deleted." -ForegroundColor Green
} else {
    Write-Host "      No orphaned disk found." -ForegroundColor Gray
}

# --- 4. Delete SSH firewall rule ---------------------------------------------
Write-Host "[4/6] Deleting SSH firewall rule '$FW_RULE_SSH'..." -ForegroundColor Yellow

$existingFwSsh = gcloud compute firewall-rules list `
    --filter="name=$FW_RULE_SSH" `
    --format="value(name)" 2>$null

if ($existingFwSsh -eq $FW_RULE_SSH) {
    gcloud compute firewall-rules delete $FW_RULE_SSH `
        --project=$PROJECT `
        --quiet
    Write-Host "      SSH firewall rule deleted." -ForegroundColor Green
} else {
    Write-Host "      Rule '$FW_RULE_SSH' not found, skipping." -ForegroundColor Gray
}

# --- 5. Delete HTTP/HTTPS firewall rule --------------------------------------
Write-Host "[5/6] Deleting HTTP/HTTPS firewall rule '$FW_RULE_WEB'..." -ForegroundColor Yellow

$existingFwWeb = gcloud compute firewall-rules list `
    --filter="name=$FW_RULE_WEB" `
    --format="value(name)" 2>$null

if ($existingFwWeb -eq $FW_RULE_WEB) {
    gcloud compute firewall-rules delete $FW_RULE_WEB `
        --project=$PROJECT `
        --quiet
    Write-Host "      HTTP/HTTPS firewall rule deleted." -ForegroundColor Green
} else {
    Write-Host "      Rule '$FW_RULE_WEB' not found, skipping." -ForegroundColor Gray
}

# --- 6. Delete service ports firewall rule ------------------------------------
Write-Host "[6/6] Deleting service ports firewall rule '$FW_RULE_SVC'..." -ForegroundColor Yellow

$existingFwSvc = gcloud compute firewall-rules list `
    --filter="name=$FW_RULE_SVC" `
    --format="value(name)" 2>$null

if ($existingFwSvc -eq $FW_RULE_SVC) {
    gcloud compute firewall-rules delete $FW_RULE_SVC `
        --project=$PROJECT `
        --quiet
    Write-Host "      Service ports firewall rule deleted." -ForegroundColor Green
} else {
    Write-Host "      Rule '$FW_RULE_SVC' not found, skipping." -ForegroundColor Gray
}

Write-Host ""
Write-Host "=== Teardown Complete ===" -ForegroundColor Green
Write-Host "All VM, Docker, Traefik, infrastructure services, and schedule policy have been removed."
Write-Host ""
