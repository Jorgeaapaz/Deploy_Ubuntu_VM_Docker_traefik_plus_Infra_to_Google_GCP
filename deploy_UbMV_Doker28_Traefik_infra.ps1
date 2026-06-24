# ============================================================
# Google Cloud VM Deployment — Ubuntu 24.04 + Docker 28 + Traefik v3.3
#   + Infrastructure: MongoDB 7.0, PostgreSQL 16, RustFS, MailHog, Redis
# Machine : N2 Custom - 4 vCPUs / 16 GB RAM
# OS      : Ubuntu 24.04.4 LTS (Noble)
# Zone    : us-south1-c  |  Region: us-south1
# Traefik : v3.3, wildcard cert *.deviaaps.com via Cloudflare DNS-01
# ============================================================

# --- Load configuration from .env --------------------------------------------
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

# --- Static configuration (not user-specific) --------------------------------
$IMAGE_FAMILY  = "ubuntu-2404-lts-amd64"
$IMAGE_PROJECT = "ubuntu-os-cloud"
$DISK_SIZE     = "50GB"
$DISK_TYPE     = "pd-ssd"
$NETWORK_TAG   = "ssh-server"

$SCRIPT_DIR = $PSScriptRoot

# --- Validate prerequisites --------------------------------------------------
if (-not (Test-Path $SSH_KEY_FILE)) {
    Write-Error "SSH public key not found at: $SSH_KEY_FILE"
    exit 1
}
if (-not (Test-Path "$SCRIPT_DIR\docker-compose.yml")) {
    Write-Error "docker-compose.yml not found in: $SCRIPT_DIR"
    exit 1
}

$SSH_PUB_KEY  = (Get-Content $SSH_KEY_FILE -Raw).Trim()
$SSH_METADATA = "${SSH_USERNAME}:${SSH_PUB_KEY}"

Write-Host "`n=== Google Cloud Deployment (Ubuntu 24.04 + Docker 28 + Traefik v3.3 + Infra Services) ===" -ForegroundColor Cyan
Write-Host "Project : $PROJECT"
Write-Host "VM Name : $VM_NAME"
Write-Host "Machine : $MACHINE_TYPE"
Write-Host "Zone    : $ZONE"
Write-Host "Domain  : *.$DOMAIN"
Write-Host "User    : $SSH_USERNAME"
Write-Host ""

# --- 1. Set active project ---------------------------------------------------
Write-Host "[1/8] Setting active project..." -ForegroundColor Yellow
gcloud config set project $PROJECT

# --- 2. Firewall: SSH (port 22) ----------------------------------------------
Write-Host "[2/8] Checking SSH firewall rule '$FW_RULE_SSH'..." -ForegroundColor Yellow
$existingFwSsh = gcloud compute firewall-rules describe $FW_RULE_SSH --format="value(name)" 2>$null
if ($LASTEXITCODE -eq 0 -and $existingFwSsh -eq $FW_RULE_SSH) {
    Write-Host "      Firewall rule already exists, skipping." -ForegroundColor Gray
} else {
    gcloud compute firewall-rules create $FW_RULE_SSH `
        --project=$PROJECT `
        --direction=INGRESS `
        --priority=1000 `
        --network=default `
        --action=ALLOW `
        --rules=tcp:22 `
        --source-ranges=0.0.0.0/0 `
        --target-tags=$NETWORK_TAG `
        --description="Allow SSH from anywhere to VMs tagged ssh-server"
    if ($LASTEXITCODE -ne 0) { Write-Error "Failed to create SSH firewall rule."; exit 1 }
    Write-Host "      SSH firewall rule created." -ForegroundColor Green
}

# --- 3. Firewall: HTTP/HTTPS (ports 80, 443) ---------------------------------
Write-Host "[3/8] Checking HTTP/HTTPS firewall rule '$FW_RULE_WEB'..." -ForegroundColor Yellow
$existingFwWeb = gcloud compute firewall-rules describe $FW_RULE_WEB --format="value(name)" 2>$null
if ($LASTEXITCODE -eq 0 -and $existingFwWeb -eq $FW_RULE_WEB) {
    Write-Host "      Firewall rule already exists, skipping." -ForegroundColor Gray
} else {
    gcloud compute firewall-rules create $FW_RULE_WEB `
        --project=$PROJECT `
        --direction=INGRESS `
        --priority=1000 `
        --network=default `
        --action=ALLOW `
        "--rules=tcp:80,tcp:443" `
        --source-ranges=0.0.0.0/0 `
        --target-tags=$NETWORK_TAG `
        --description="Allow HTTP/HTTPS from anywhere to VMs tagged ssh-server"
    if ($LASTEXITCODE -ne 0) { Write-Error "Failed to create HTTP/HTTPS firewall rule."; exit 1 }
    Write-Host "      HTTP/HTTPS firewall rule created." -ForegroundColor Green
}

# --- 4. Firewall: Service ports (MongoDB 27017, Postgres 5432, Redis 6379) ---
Write-Host "[4/8] Checking service ports firewall rule '$FW_RULE_SVC'..." -ForegroundColor Yellow
$existingFwSvc = gcloud compute firewall-rules describe $FW_RULE_SVC --format="value(name)" 2>$null
if ($LASTEXITCODE -eq 0 -and $existingFwSvc -eq $FW_RULE_SVC) {
    Write-Host "      Firewall rule already exists, skipping." -ForegroundColor Gray
} else {
    gcloud compute firewall-rules create $FW_RULE_SVC `
        --project=$PROJECT `
        --direction=INGRESS `
        --priority=1000 `
        --network=default `
        --action=ALLOW `
        "--rules=tcp:27017,tcp:5432,tcp:6379" `
        --source-ranges=0.0.0.0/0 `
        --target-tags=$NETWORK_TAG `
        --description="Allow MongoDB/Postgres/Redis direct access to VMs tagged ssh-server"
    if ($LASTEXITCODE -ne 0) { Write-Error "Failed to create service ports firewall rule."; exit 1 }
    Write-Host "      Service ports firewall rule created." -ForegroundColor Green
}

# --- 5. Prepare Docker 28 startup script (LF line endings) -------------------
Write-Host "[5/8] Preparing Docker 28 startup script..." -ForegroundColor Yellow
$STARTUP_SCRIPT_PATH = "$env:TEMP\docker28-startup.sh"
$STARTUP_SCRIPT = @'
#!/bin/bash
set -euo pipefail
exec > /var/log/docker28-install.log 2>&1

echo "=== Docker 28 Installation Started: $(date) ==="

apt-get update -y
apt-get install -y ca-certificates curl gnupg lsb-release apache2-utils

install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
chmod a+r /etc/apt/keyrings/docker.asc

echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] \
https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" | \
tee /etc/apt/sources.list.d/docker.list > /dev/null

apt-get update -y

DOCKER_VER=$(apt-cache madison docker-ce | grep "5:28\." | head -1 | awk '{print $3}' | tr -d ' ')
if [ -n "$DOCKER_VER" ]; then
    echo "Pinning Docker CE to version: $DOCKER_VER"
    apt-get install -y \
        "docker-ce=$DOCKER_VER" \
        "docker-ce-cli=$DOCKER_VER" \
        containerd.io \
        docker-buildx-plugin \
        docker-compose-plugin
else
    echo "Docker 28.x not found in repo; installing latest Docker CE"
    apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi

systemctl enable docker
systemctl start docker

if ! id gcvmuser &>/dev/null; then
    useradd -m -s /bin/bash gcvmuser
fi
usermod -aG docker gcvmuser

echo ""
echo "=== Docker 28 Installation Complete: $(date) ==="
docker --version
systemctl is-active docker
echo "gcvmuser groups: $(id gcvmuser)"
'@
$SCRIPT_LF = $STARTUP_SCRIPT -replace "`r`n", "`n"
$utf8NoBom = New-Object System.Text.UTF8Encoding $false
[System.IO.File]::WriteAllText($STARTUP_SCRIPT_PATH, $SCRIPT_LF, $utf8NoBom)
Write-Host "      Startup script written to: $STARTUP_SCRIPT_PATH" -ForegroundColor Gray

# --- 6. Create VM instance ---------------------------------------------------
Write-Host "[6/8] Checking VM instance '$VM_NAME'..." -ForegroundColor Yellow
$existingVm = gcloud compute instances describe $VM_NAME --zone=$ZONE --format="value(name)" 2>$null
if ($LASTEXITCODE -eq 0 -and $existingVm -eq $VM_NAME) {
    Write-Host "      VM '$VM_NAME' already exists, skipping creation." -ForegroundColor Gray
} else {
    Write-Host "      Creating VM (Docker 28 will install in background, ~90 sec)..." -ForegroundColor Yellow
    gcloud compute instances create $VM_NAME `
        --project=$PROJECT `
        --zone=$ZONE `
        --machine-type=$MACHINE_TYPE `
        --image-family=$IMAGE_FAMILY `
        --image-project=$IMAGE_PROJECT `
        --boot-disk-size=$DISK_SIZE `
        --boot-disk-type=$DISK_TYPE `
        --tags=$NETWORK_TAG `
        --metadata="ssh-keys=$SSH_METADATA" `
        --metadata-from-file="startup-script=$STARTUP_SCRIPT_PATH"
    if ($LASTEXITCODE -ne 0) { Write-Error "Failed to create VM."; exit 1 }
    Write-Host "      VM created. Docker installing in background..." -ForegroundColor Green
}

$EXTERNAL_IP = gcloud compute instances describe $VM_NAME `
    --project=$PROJECT `
    --zone=$ZONE `
    --format="get(networkInterfaces[0].accessConfigs[0].natIP)"
Write-Host "      External IP: $EXTERNAL_IP" -ForegroundColor Cyan

# --- 7. Wait for Docker to be ready (polls SSH + Docker) ---------------------
Write-Host "[7/8] Waiting for Docker to be ready (up to 5 min)..." -ForegroundColor Yellow
$maxWait  = 300
$elapsed  = 0
$dockerOK = $false

while ($elapsed -lt $maxWait) {
    Start-Sleep -Seconds 20
    $elapsed += 20
    Write-Host "      Polling Docker... ($elapsed/$maxWait s)" -ForegroundColor Gray

    $result = gcloud compute ssh "${SSH_USERNAME}@${VM_NAME}" `
        --zone=$ZONE `
        --project=$PROJECT `
        --quiet `
        --command="docker info > /dev/null 2>&1 && echo DOCKER_READY || echo DOCKER_NOT_READY" `
        2>$null

    if ($result -match "DOCKER_READY") {
        $dockerOK = $true
        Write-Host "      Docker is ready!" -ForegroundColor Green
        break
    }
}

if (-not $dockerOK) {
    Write-Warning "Docker did not become ready within $maxWait seconds."
    Write-Host "  Check progress via SSH:"
    Write-Host "  ssh -i $SSH_KEY_PRIV ${SSH_USERNAME}@${EXTERNAL_IP}"
    Write-Host "  tail -f /var/log/docker28-install.log"
    exit 1
}

# --- 8. Set up Traefik v3.3 + Infrastructure services on the VM --------------
Write-Host "[8/8] Deploying Traefik v3.3 + Infrastructure services..." -ForegroundColor Yellow

$INFRA_SETUP_TEMPLATE = @'
#!/bin/bash
set -euo pipefail

echo "=== Infrastructure Setup Started: $(date) ===" | tee /tmp/infra-setup.log

mkdir -p __TRAEFIK_DIR__
cd __TRAEFIK_DIR__

# Generate SHA1 hash for Traefik dashboard basic auth
HASH=$(htpasswd -nbs admin '__ADMIN_PASS__' | tr -d '\n')
echo "Dashboard auth hash generated" | tee -a /tmp/infra-setup.log

# Create .env for docker-compose variable substitution
printf 'CF_DNS_API_TOKEN=__CF_TOKEN__\n'                  > .env
printf 'CF_API_TOKEN=__CF_TOKEN__\n'                      >> .env
printf 'TRAEFIK_DASHBOARD_AUTH=%s\n' "$HASH"              >> .env
printf 'ACME_EMAIL=__ACME_EMAIL__\n'                      >> .env
printf 'DOMAIN=__DOMAIN__\n'                              >> .env
printf 'TRAEFIK_DASHBOARD_PASS=__ADMIN_PASS__\n'          >> .env
printf 'MONGO_ROOT_USERNAME=__MONGO_ROOT_USERNAME__\n'    >> .env
printf 'MONGO_ROOT_PASSWORD=__MONGO_ROOT_PASSWORD__\n'    >> .env
printf 'POSTGRES_USER=__POSTGRES_USER__\n'                >> .env
printf 'POSTGRES_PASSWORD=__POSTGRES_PASSWORD__\n'        >> .env
printf 'POSTGRES_DB=__POSTGRES_DB__\n'                    >> .env
printf 'RUSTFS_ACCESS_KEY=__RUSTFS_ACCESS_KEY__\n'        >> .env
printf 'RUSTFS_SECRET_KEY=__RUSTFS_SECRET_KEY__\n'        >> .env
printf 'REDIS_PASSWORD=__REDIS_PASSWORD__\n'              >> .env
echo "Created .env file" | tee -a /tmp/infra-setup.log

# Start all services
docker compose up -d
echo "" | tee -a /tmp/infra-setup.log
echo "=== Services Status ===" | tee -a /tmp/infra-setup.log
docker compose ps | tee -a /tmp/infra-setup.log
echo "" | tee -a /tmp/infra-setup.log
echo "=== Infrastructure Setup Complete: $(date) ===" | tee -a /tmp/infra-setup.log
echo "Traefik Dashboard : https://traefik.__DOMAIN__  (admin / __ADMIN_PASS__)" | tee -a /tmp/infra-setup.log
echo "Whoami test       : https://whoami.__DOMAIN__"                            | tee -a /tmp/infra-setup.log
echo "RustFS API        : https://rustfs-api.__DOMAIN__"                        | tee -a /tmp/infra-setup.log
echo "RustFS Console    : https://rustfs-console.__DOMAIN__"                    | tee -a /tmp/infra-setup.log
echo "MailHog           : https://mailhog.__DOMAIN__"                           | tee -a /tmp/infra-setup.log
'@

$INFRA_SETUP = $INFRA_SETUP_TEMPLATE `
    -replace '__TRAEFIK_DIR__',         $TRAEFIK_DIR `
    -replace '__ADMIN_PASS__',          $ADMIN_PASS `
    -replace '__CF_TOKEN__',            $CF_TOKEN `
    -replace '__ACME_EMAIL__',          $ACME_EMAIL `
    -replace '__DOMAIN__',              $DOMAIN `
    -replace '__MONGO_ROOT_USERNAME__', $MONGO_ROOT_USERNAME `
    -replace '__MONGO_ROOT_PASSWORD__', $MONGO_ROOT_PASSWORD `
    -replace '__POSTGRES_USER__',       $POSTGRES_USER `
    -replace '__POSTGRES_PASSWORD__',   $POSTGRES_PASSWORD `
    -replace '__POSTGRES_DB__',         $POSTGRES_DB `
    -replace '__RUSTFS_ACCESS_KEY__',   $RUSTFS_ACCESS_KEY `
    -replace '__RUSTFS_SECRET_KEY__',   $RUSTFS_SECRET_KEY `
    -replace '__REDIS_PASSWORD__',      $REDIS_PASSWORD

$INFRA_SETUP_PATH = "$env:TEMP\infra-setup.sh"
$SETUP_LF = $INFRA_SETUP -replace "`r`n", "`n"
$utf8NoBom = New-Object System.Text.UTF8Encoding $false
[System.IO.File]::WriteAllText($INFRA_SETUP_PATH, $SETUP_LF, $utf8NoBom)

# Create the remote traefik directory
Write-Host "      Creating traefik directory on VM..." -ForegroundColor Gray
gcloud compute ssh "${SSH_USERNAME}@${VM_NAME}" `
    --zone=$ZONE --project=$PROJECT --quiet `
    --command="mkdir -p $TRAEFIK_DIR"
if ($LASTEXITCODE -ne 0) { Write-Error "Failed to create remote traefik directory."; exit 1 }

# Upload docker-compose.yml
Write-Host "      Uploading docker-compose.yml..." -ForegroundColor Gray
gcloud compute scp `
    "$SCRIPT_DIR\docker-compose.yml" `
    "${SSH_USERNAME}@${VM_NAME}:${TRAEFIK_DIR}/docker-compose.yml" `
    --zone=$ZONE --project=$PROJECT --quiet
if ($LASTEXITCODE -ne 0) { Write-Error "Failed to SCP docker-compose.yml."; exit 1 }

# Upload setup script
Write-Host "      Uploading setup script..." -ForegroundColor Gray
gcloud compute scp `
    $INFRA_SETUP_PATH `
    "${SSH_USERNAME}@${VM_NAME}:/tmp/infra-setup.sh" `
    --zone=$ZONE --project=$PROJECT --quiet
if ($LASTEXITCODE -ne 0) { Write-Error "Failed to SCP infra-setup.sh."; exit 1 }

# Execute setup script on VM
Write-Host "      Running infrastructure setup (image pulls may take ~2-3 min)..." -ForegroundColor Gray
gcloud compute ssh "${SSH_USERNAME}@${VM_NAME}" `
    --zone=$ZONE --project=$PROJECT --quiet `
    --command="chmod +x /tmp/infra-setup.sh && /tmp/infra-setup.sh"
if ($LASTEXITCODE -ne 0) {
    Write-Warning "Infrastructure setup may have encountered issues."
    Write-Host "  Check the log: ssh -i $SSH_KEY_PRIV ${SSH_USERNAME}@${EXTERNAL_IP} -- ""cat /tmp/infra-setup.log"""
    exit 1
}

# --- Final summary -----------------------------------------------------------
Write-Host ""
Write-Host "=== Deployment Complete ===" -ForegroundColor Green
Write-Host "External IP : $EXTERNAL_IP"
Write-Host ""
Write-Host "ACTION REQUIRED - Update Cloudflare DNS before testing:" -ForegroundColor Yellow
Write-Host "  Add/update these DNS A records in Cloudflare (zone: $DOMAIN):" -ForegroundColor Yellow
Write-Host "    *.$DOMAIN  -> $EXTERNAL_IP  (wildcard covers all subdomains)" -ForegroundColor White
Write-Host "  OR individual records:"
Write-Host "    traefik.$DOMAIN          -> $EXTERNAL_IP"
Write-Host "    whoami.$DOMAIN           -> $EXTERNAL_IP"
Write-Host "    rustfs-api.$DOMAIN       -> $EXTERNAL_IP"
Write-Host "    rustfs-console.$DOMAIN   -> $EXTERNAL_IP"
Write-Host "    mailhog.$DOMAIN          -> $EXTERNAL_IP"
Write-Host ""
Write-Host "  Also update the Cloudflare API token IP allowlist to include: $EXTERNAL_IP" -ForegroundColor Yellow
Write-Host ""
Write-Host "SSH access:" -ForegroundColor Cyan
Write-Host "  ssh -i $SSH_KEY_PRIV ${SSH_USERNAME}@${EXTERNAL_IP}"
Write-Host ""
Write-Host "Services (via Traefik / HTTPS):" -ForegroundColor Cyan
Write-Host "  Traefik Dashboard : https://traefik.$DOMAIN  (admin / $ADMIN_PASS)"
Write-Host "  Whoami test       : https://whoami.$DOMAIN"
Write-Host "  RustFS API        : https://rustfs-api.$DOMAIN"
Write-Host "  RustFS Console    : https://rustfs-console.$DOMAIN  ($RUSTFS_ACCESS_KEY / $RUSTFS_SECRET_KEY)"
Write-Host "  MailHog           : https://mailhog.$DOMAIN"
Write-Host ""
Write-Host "Services (direct port access):" -ForegroundColor Cyan
Write-Host "  MongoDB  : ${EXTERNAL_IP}:27017  (user: $MONGO_ROOT_USERNAME)"
Write-Host "  Postgres : ${EXTERNAL_IP}:5432   (user: $POSTGRES_USER  db: $POSTGRES_DB)"
Write-Host "  Redis    : ${EXTERNAL_IP}:6379   (password protected)"
Write-Host ""
Write-Host "Monitor logs:" -ForegroundColor Cyan
Write-Host "  gcloud compute ssh ${SSH_USERNAME}@${VM_NAME} --zone=$ZONE --command=""cat /tmp/infra-setup.log"""
Write-Host "  gcloud compute ssh ${SSH_USERNAME}@${VM_NAME} --zone=$ZONE --command=""docker compose -f $TRAEFIK_DIR/docker-compose.yml ps"""
Write-Host ""
Write-Host "To destroy all infrastructure run:" -ForegroundColor Cyan
Write-Host "  .\destroy_UbMV_Doker28_Traefik_infra.ps1"
Write-Host ""
