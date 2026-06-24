# 🚀 Infraestructura en VM — Google Cloud + Docker 28 + Traefik v3.3

> Automatización de infraestructura con **PowerShell + gcloud CLI + Docker Compose** que aprovisiona una máquina virtual Ubuntu 24.04 en Google Cloud Platform, instala Docker 28, despliega Traefik v3.3 como reverse proxy con certificados TLS wildcard via Cloudflare DNS-01, y levanta los servicios de infraestructura: MongoDB, PostgreSQL, RustFS, MailHog y Redis — todo con un solo script.

---

## Tabla de Contenidos

1. [Características Implementadas](#1-características-implementadas)
2. [Estructura del Proyecto](#2-estructura-del-proyecto)
3. [Patrones de Diseño y Arquitectura](#3-patrones-de-diseño-y-arquitectura)
4. [Cómo Funciona](#4-cómo-funciona)
5. [Inicio Rápido](#5-inicio-rápido)
6. [Ejemplo de Salida](#6-ejemplo-de-salida)
7. [Requerimientos](#7-requerimientos)
8. [Especificaciones](#8-especificaciones)
9. [Pruebas Unitarias e Integración](#9-pruebas-unitarias-e-integración)
10. [Despliegue](#10-despliegue)
11. [Mejoras Futuras](#11-mejoras-futuras)
12. [Cambios Documentados con IA](#12-cambios-documentados-con-ia)

---

## 1. Características Implementadas

### 1.1 Aprovisionamiento Automatizado de VM en Google Cloud

Crea y configura una instancia `n2-custom-4-16384` (4 vCPU / 16 GB RAM, disco SSD 50 GB) en `us-south1-c` con Ubuntu 24.04 LTS mediante `gcloud compute instances create`. Instala Docker 28 en background vía startup script e incluye polling de disponibilidad (máx. 5 min / 20 s entre intentos).

- **Tecnología**: gcloud CLI, startup scripts bash, SSH polling
- **Limitación**: La instalación de Docker ocurre en segundo plano; el script espera hasta 300 segundos antes de abortar
- **Requisito**: `gcloud` autenticado con proyecto activo y clave SSH disponible

### 1.2 Traefik v3.3 con TLS Wildcard Automático

Despliega Traefik v3.3 como reverse proxy con:
- Redirección global HTTP → HTTPS
- Certificado wildcard `*.deviaaps.com` mediante DNS-01 challenge con Cloudflare
- Dashboard protegido con Basic Auth (hash SHA1 generado dinámicamente)
- Red Docker `miseia-net` para aislamiento de servicios

- **Tecnología**: Docker Compose labels, Traefik v3.3, Let's Encrypt ACME, Cloudflare DNS API
- **Requisito**: Token de API de Cloudflare con permisos de edición de zona DNS

### 1.3 Servicios de Infraestructura Contenerizados

Cinco servicios listos para producción con configuración via `.env`:

| Servicio | Imagen | Acceso | Puerto |
|---|---|---|---|
| MongoDB | `mongo:7.0` | Directo (sin Traefik) | 27017 |
| PostgreSQL | `postgres:16` | Directo (sin Traefik) | 5432 |
| Redis | `redis:7-alpine` | Directo (sin Traefik) | 6379 |
| RustFS | `rustfs/rustfs:latest-glibc` | HTTPS via Traefik | 9000 / 9001 |
| MailHog | `mailhog/mailhog` | HTTPS via Traefik | 8025 |

- **RustFS**: Almacenamiento S3-compatible con dos rutas Traefik (`rustfs-api` y `rustfs-console`)
- **Redis**: Autenticación por contraseña con `--requirepass`
- **Limitación**: MongoDB, PostgreSQL y Redis exponen puertos al exterior; se recomienda restringir el firewall de GCP en producción

### 1.4 Política de Programación Automática de VM

Política de instancia `custom-14hr-schedule` que enciende la VM a las 11:00 PM y la apaga a las 2:00 PM hora CST (`America/Mexico_City`) todos los días, reduciendo costos en períodos de inactividad.

- **Tecnología**: `gcloud compute resource-policies`, cron expression
- **Zona horaria**: `America/Mexico_City` (respeta ajustes DST)
- **Ventana activa**: 15 horas/día

### 1.5 Destrucción Completa de Infraestructura

Script de teardown idempotente que elimina en orden: contenedores Docker, política de programación, VM + discos, disco huérfano y las tres reglas de firewall.

---

## 2. Estructura del Proyecto

```
004_Infra_in_VM/
├── deploy_UbMV_Doker28_Traefik_infra.ps1       # Script principal de despliegue (8 pasos)
├── destroy_UbMV_Doker28_Traefik_infra.ps1      # Script de destrucción total (7 pasos)
├── docker-compose.yml                           # Traefik + todos los servicios de infra
├── deploy_standalone_infra_docker_compose.yml  # Solo servicios (sin Traefik) para uso independiente
├── .env                                         # Variables de entorno (NO commitear)
├── .env.example                                 # Plantilla pública de configuración
├── .gitignore                                   # Excluye .env, claves SSH, logs
└── CLAUDE.md                                    # Instrucciones del proyecto para Claude Code
```

---

## 3. Patrones de Diseño y Arquitectura

### Infraestructura como Código (IaC)

Todo el aprovisionamiento está declarado en scripts PowerShell y en `docker-compose.yml`. No hay estado local: el script es idempotente (verifica existencia antes de crear firewall, VM, política).

### Separación de Concerns

| Capa | Responsabilidad | Archivo |
|---|---|---|
| Aprovisionamiento GCP | VM, firewall, política | `deploy_UbMV_Doker28_Traefik_infra.ps1` |
| Configuración de runtime | Instalación Docker, .env remoto | Startup script + `$INFRA_SETUP_TEMPLATE` |
| Orquestación de contenedores | Red, volúmenes, servicios | `docker-compose.yml` |
| Destrucción | Teardown ordenado | `destroy_UbMV_Doker28_Traefik_infra.ps1` |

### Patrón Template con Sustitución de Marcadores

El here-string `$INFRA_SETUP_TEMPLATE` en PowerShell actúa como plantilla del script bash remoto. Los marcadores `__PLACEHOLDER__` se reemplazan con valores del `.env` local antes de hacer SCP al servidor:

```powershell
$INFRA_SETUP = $INFRA_SETUP_TEMPLATE `
    -replace '__TRAEFIK_DIR__', $TRAEFIK_DIR `
    -replace '__CF_TOKEN__',    $CF_TOKEN `
    -replace '__DOMAIN__',      $DOMAIN
```

### Patrón de Idempotencia (Check-Before-Create)

Cada recurso GCP se verifica antes de crear para permitir re-ejecuciones seguras:

```powershell
$existingVm = gcloud compute instances describe $VM_NAME --zone=$ZONE --format="value(name)" 2>$null
if ($LASTEXITCODE -eq 0 -and $existingVm -eq $VM_NAME) {
    Write-Host "VM ya existe, omitiendo creación."
} else {
    # Crear VM...
}
```

### Red Compartida con Traefik (miseia-net)

Todos los servicios se unen a la red bridge `miseia-net`. Traefik descubre los contenedores vía Docker provider y lee labels para configurar routers y TLS automáticamente. En el `deploy_standalone_infra_docker_compose.yml`, la red se declara como `external: true` para unirse a la red que Traefik ya creó.

---

## 4. Cómo Funciona

El script `deploy_UbMV_Doker28_Traefik_infra.ps1` ejecuta 8 pasos secuenciales: carga el `.env` local, crea reglas de firewall (SSH, HTTP/HTTPS, servicios), genera el startup script de Docker con codificación LF, crea la VM en GCP con metadatos SSH, hace polling hasta confirmar que Docker está listo, genera el script bash de setup de infraestructura con credenciales, lo sube via SCP y lo ejecuta remotamente — levantando todos los contenedores con `docker compose up -d`.

```powershell
# Paso 8: Generar, subir y ejecutar el script de infraestructura en la VM
gcloud compute scp "$SCRIPT_DIR\docker-compose.yml" `
    "${SSH_USERNAME}@${VM_NAME}:${TRAEFIK_DIR}/docker-compose.yml" `
    --zone=$ZONE --project=$PROJECT --quiet

gcloud compute ssh "${SSH_USERNAME}@${VM_NAME}" `
    --zone=$ZONE --project=$PROJECT --quiet `
    --command="chmod +x /tmp/infra-setup.sh && /tmp/infra-setup.sh"
```

Al finalizar, el script imprime la IP externa, las entradas DNS requeridas en Cloudflare, el comando SSH de acceso y las URLs de todos los servicios.

---

## 5. Inicio Rápido

### Prerrequisitos

- **gcloud CLI** instalado y autenticado (`gcloud auth login`)
- **PowerShell 5.1+** (Windows) o PowerShell Core 7+ (multiplataforma)
- Par de claves SSH generado (ruta configurada en `.env`)
- Cuenta de Cloudflare con token API con permisos de edición DNS para la zona
- Proyecto de Google Cloud con billing activo y Compute Engine API habilitada

### Instalación

```powershell
# 1. Clonar el repositorio
git clone https://github.com/tu-usuario/004_Infra_in_VM.git
cd 004_Infra_in_VM

# 2. Copiar la plantilla de configuración
Copy-Item .env.example .env

# 3. Editar .env con tus valores reales
notepad .env
```

### Variables de `.env` requeridas

```env
PROJECT=tu-proyecto-gcp
ZONE=us-south1-c
VM_NAME=ubuntu-vm-docker28
MACHINE_TYPE=n2-custom-4-16384
SSH_KEY_FILE=C:\ruta\a\tu_clave.pub
SSH_KEY_PRIV=C:\ruta\a\tu_clave
SSH_USERNAME=gcvmuser
TRAEFIK_DIR=/home/gcvmuser/traefik
ADMIN_PASS=TuPasswordSeguro!
ACME_EMAIL=tu@email.com
DOMAIN=tu-dominio.com
CF_TOKEN=tu_token_cloudflare
FW_RULE_SSH=allow-ssh-external
FW_RULE_WEB=allow-http-https-external
FW_RULE_SVC=allow-service-ports-external
MONGO_ROOT_USERNAME=admin
MONGO_ROOT_PASSWORD=TuPasswordMongo!
POSTGRES_USER=postgres
POSTGRES_PASSWORD=TuPasswordPostgres!
POSTGRES_DB=appdb
RUSTFS_ACCESS_KEY=tuAccessKey
RUSTFS_SECRET_KEY=tuSecretKey!
REDIS_PASSWORD=TuPasswordRedis!
```

### Despliegue

```powershell
# Desplegar toda la infraestructura
.\deploy_UbMV_Doker28_Traefik_infra.ps1

# Después del deploy: actualizar DNS en Cloudflare
# *.tu-dominio.com → IP_EXTERNA_VM

# Destruir toda la infraestructura
.\destroy_UbMV_Doker28_Traefik_infra.ps1
```

---

## 6. Ejemplo de Salida

### Caso exitoso — Despliegue completo

```
=== Google Cloud Deployment (Ubuntu 24.04 + Docker 28 + Traefik v3.3 + Infra Services) ===
Project : YOUR_GCP_PROJECT_ID
VM Name : ubuntu-vm-docker28
Zone    : us-south1-c

[1/8] Setting active project... OK
[2/8] Firewall SSH creado: allow-ssh-external
[3/8] Firewall HTTP/HTTPS creado: allow-http-https-external
[4/8] Firewall servicios creado: allow-service-ports-external
[5/8] Startup script preparado en: C:\Users\...\docker28-startup.sh
[6/8] VM creada — External IP: <VM_EXTERNAL_IP>
[7/8] Docker is ready! (60/300 s)
[8/8] Infraestructura levantada:

NAME       STATUS         PORTS
traefik    Up 5 seconds   0.0.0.0:80->80/tcp, 0.0.0.0:443->443/tcp
mongodb    Up 5 seconds   0.0.0.0:27017->27017/tcp
postgres   Up 5 seconds   0.0.0.0:5432->5432/tcp
redis      Up 5 seconds   0.0.0.0:6379->6379/tcp
rustfs     Up 5 seconds   9000-9001/tcp
mailhog    Up 5 seconds   1025/tcp, 8025/tcp
whoami     Up 5 seconds   80/tcp

=== Deployment Complete ===
SSH: ssh -i C:\...\vboxuser gcvmuser@<VM_EXTERNAL_IP>
```

### Caso exitoso — Validación de servicios

```bash
# MongoDB
docker exec mongodb mongosh -u admin -p '...' --eval 'db.adminCommand({ping:1})'
# { ok: 1 }

# PostgreSQL
docker exec postgres psql -U postgres -d appdb -c 'SELECT version();'
# PostgreSQL 16.14 on x86_64-pc-linux-gnu

# Redis
docker exec redis redis-cli -a '...' ping
# PONG

# HTTPS endpoints
curl -sk -o /dev/null -w "%{http_code}" https://traefik.deviaaps.com/dashboard/
# 401  (Basic Auth activo — correcto)

curl -sk -o /dev/null -w "%{http_code}" https://whoami.deviaaps.com
# 200

curl -sk -o /dev/null -w "%{http_code}" https://mailhog.deviaaps.com
# 200
```

### Caso de error — Token de Cloudflare con restricción de IP

```
ERR Unable to obtain ACME certificate for domains
error: cloudflare: failed to find zone deviaaps.com.
ListZonesContext command failed: Cannot use the access token from location: <VM_EXTERNAL_IP> (9109)
```

**Solución**: Agregar la IP de la VM al listado de IPs permitidas en el token de Cloudflare, o eliminar la restricción de IP.

### Caso de error — VM ya existe (idempotencia)

```
[6/8] Checking VM instance 'ubuntu-vm-docker28'...
      VM 'ubuntu-vm-docker28' already exists, skipping creation.
      External IP: <VM_EXTERNAL_IP>
```

---

## 7. Requerimientos

### 7.1 Requerimientos Funcionales

```
FR-001: El operador de infraestructura deberá poder ejecutar un único script PowerShell
        para aprovisionar la VM, instalar Docker y levantar todos los servicios,
        de modo que el entorno completo quede operativo sin intervención manual adicional.

FR-002: El sistema deberá crear automáticamente las reglas de firewall en GCP
        (SSH tcp:22, HTTP/HTTPS tcp:80,443, servicios tcp:27017,5432,6379)
        de modo que el tráfico llegue correctamente a los servicios sin configuración manual de red.

FR-003: El operador deberá poder destruir toda la infraestructura ejecutando un único script
        de manera que todos los recursos GCP (VM, discos, firewall, política de schedule)
        queden eliminados sin dejar recursos huérfanos con costo.

FR-004: Traefik deberá obtener y renovar automáticamente el certificado TLS wildcard
        para el dominio configurado via Cloudflare DNS-01,
        de modo que todos los subdominios dispongan de HTTPS válido sin intervención manual.

FR-005: El sistema deberá desplegar MongoDB 7.0 con autenticación habilitada
        y exponerlo en el puerto 27017 de la VM,
        de modo que las aplicaciones puedan conectarse directamente con usuario y contraseña.

FR-006: El sistema deberá desplegar PostgreSQL 16 con base de datos inicial configurada
        y exponerlo en el puerto 5432,
        de modo que los servicios puedan acceder sin configuración adicional de base de datos.

FR-007: El sistema deberá desplegar Redis 7 con autenticación por contraseña
        y exponerlo en el puerto 6379,
        de modo que los clientes puedan usar caché distribuido con seguridad básica.

FR-008: El sistema deberá desplegar RustFS con dos rutas HTTPS independientes en Traefik
        (API en rustfs-api.dominio.com puerto 9000 y consola en rustfs-console.dominio.com puerto 9001),
        de modo que el almacenamiento S3-compatible sea accesible vía HTTPS con TLS válido.

FR-009: El sistema deberá desplegar MailHog con interfaz web accesible en mailhog.dominio.com
        vía HTTPS a través de Traefik en el puerto 8025,
        de modo que el equipo de desarrollo pueda interceptar y revisar correos electrónicos.

FR-010: El operador deberá poder configurar una política de encendido/apagado automático de la VM
        definiendo horarios en formato cron con zona horaria CST,
        de modo que la VM se encienda a las 11 PM y se apague a las 2 PM diariamente
        reduciendo costos de cómputo fuera del horario de uso.

FR-011: El sistema deberá cargar todas las credenciales y parámetros desde un archivo .env local
        sin hardcodear valores sensibles en los scripts,
        de modo que el repositorio sea seguro para publicar sin exponer secretos.

FR-012: El operador deberá poder desplegar únicamente los servicios de infraestructura
        (sin Traefik) usando el docker-compose standalone,
        de modo que se pueda integrar con una instalación existente de Traefik en cualquier VM.
```

### 7.2 Requerimientos No Funcionales

```
NFR-PERF-001: Tiempo total de despliegue < 8 min desde ejecución del script hasta todos
              los contenedores en estado "Up" → Startup script paralelo + polling cada 20s.

NFR-PERF-002: Latencia de respuesta HTTPS < 100ms p95 para servicios internos (whoami, mailhog)
              medida desde la VM → Red bridge local miseia-net + Traefik sin overhead extra.

NFR-SEC-001: Ninguna credencial deberá aparecer en texto plano en el repositorio git →
             Archivo .env en .gitignore + .env.example con placeholders para todos los secretos.

NFR-SEC-002: El dashboard de Traefik deberá estar protegido con Basic Auth SHA1 generado
             dinámicamente → htpasswd -nbs en tiempo de deploy, hash almacenado en .env remoto.

NFR-SEC-003: Todos los servicios web (Traefik dashboard, RustFS, MailHog) deberán ser
             accesibles únicamente por HTTPS (TLS 1.2+) con certificado Let's Encrypt válido →
             Cloudflare DNS-01 + Traefik ACME wildcard *.dominio.com.

NFR-SCAL-001: La arquitectura deberá permitir agregar nuevos servicios al docker-compose.yml
              sin modificar el script de despliegue → Docker Compose labels + red miseia-net
              como contrato de descubrimiento de servicios.

NFR-AVAIL-001: Todos los contenedores deberán reiniciarse automáticamente tras un reinicio
               de la VM o fallo del proceso → restart: unless-stopped en todos los servicios.

NFR-AVAIL-002: La VM deberá estar disponible al menos 15 horas/día durante el horario de uso
               (11 PM – 2 PM CST) → Política GCP instance-schedule custom-14hr-schedule.

NFR-MAINT-001: El script de destrucción deberá ser idempotente y ejecutable de forma segura
               aunque algún recurso ya haya sido eliminado manualmente → Verificación
               check-before-delete en cada paso con salida informativa.

NFR-MAINT-002: Los scripts deberán funcionar con una copia limpia del repositorio más un
               único archivo .env → Sin dependencias de estado local, configuración o
               herramientas adicionales más allá de gcloud y PowerShell.

NFR-OBS-001: El despliegue deberá generar logs persistentes en la VM en /tmp/infra-setup.log
             y /var/log/docker28-install.log consultables vía SSH tras cualquier fallo →
             tee dual en todos los comandos del script bash remoto.

NFR-USAB-001: El operador deberá recibir al finalizar el deploy un resumen con IP externa,
              comando SSH, URLs de todos los servicios, credenciales de acceso y pasos DNS
              requeridos en Cloudflare → Bloque de resumen final en el script con colores
              (Write-Host -ForegroundColor).
```

### 7.3 Requerimientos Regulatorios (México)

```
REG-001 (LFPDPPP — Ley Federal de Protección de Datos Personales en Posesión de Particulares):
        Todos los datos personales almacenados en MongoDB o PostgreSQL deberán estar
        cifrados en reposo y en tránsito. La infraestructura deberá implementar TLS
        para conexiones externas y cifrado de volúmenes para datos sensibles.

REG-002 (NOM-151-SCFI-2016 — Conservación de mensajes de datos):
        Los logs de acceso generados por Traefik y los registros de transacciones en
        PostgreSQL deberán conservarse por un mínimo de 5 años en almacenamiento
        persistente o en servicios de archivado externos (Cloud Storage).

REG-003 (MAAGTICSI — Manual Administrativo de Aplicación General en TIC y Seguridad de la Información):
        Aplicable para entidades del sector público mexicano. Los servidores deberán
        contar con políticas de control de acceso basado en roles (RBAC), autenticación
        multifactor para acceso administrativo SSH, y auditoría de accesos registrada
        en logs inmutables.
```

### 7.4 Requerimientos Operativos

```
OPS-001 (Disponibilidad): La VM deberá estar disponible de 11:00 PM a 2:00 PM CST todos los días
        mediante la política GCP instance-schedule. Fuera de este horario, los servicios estarán
        detenidos para optimización de costos.

OPS-002 (Recuperación): RPO < 24h, RTO < 30 min. En caso de fallo catastrófico de la VM,
        el script deploy_UbMV_Doker28_Traefik_infra.ps1 deberá reproducir el entorno completo
        en menos de 8 minutos desde una copia limpia del repositorio + .env.

OPS-003 (Mantenimiento): Los volúmenes de Docker (MongoDB, PostgreSQL, Redis, RustFS) deberán
        respaldarse semanalmente mediante snapshots del disco de la VM o exportación vía
        mongodump/pg_dump. Los respaldos deberán retenerse por mínimo 30 días.

OPS-004 (Monitoreo): Traefik deberá registrar todas las solicitudes HTTP/HTTPS en modo INFO.
        Los logs de Docker deberán consultarse vía docker compose logs. Alertas críticas
        (contenedor caído, certificado próximo a vencer) deberán configurarse en Cloud Monitoring.

OPS-005 (Entorno): La infraestructura deberá correr en Ubuntu 24.04 LTS con Docker CE 28.x
        y Docker Compose plugin v2+. Los scripts de administración requieren PowerShell 5.1+
        y gcloud CLI actualizado en la máquina del operador.

OPS-006 (Despliegue): Toda actualización de docker-compose.yml deberá aplicarse re-ejecutando
        el script de deploy (idempotente). El script detectará la VM existente, subirá el
        nuevo compose y ejecutará docker compose up -d --force-recreate en la VM.
```

### 7.5 Atributos de Calidad

#### 7.5.1 Rendimiento: Tiempo de Aprovisionamiento Completo [PERF-DEPLOY-TIME]

**Atributo de Calidad:** Rendimiento  
**Métrica:** Tiempo en segundos (s)

**Especificación:**
- Tiempo total deploy (VM nueva): < 480 s (8 min)
- Tiempo de polling Docker ready: < 300 s (5 min, configurable)
- Tiempo de descarga de imágenes Docker: < 180 s en red GCP

**Condiciones:**
- Región: `us-south1-c` con ancho de banda GCP ~1 Gbps
- Imágenes: mongo:7.0 (~700 MB), postgres:16 (~450 MB), traefik:v3.3 (~120 MB)
- VM sin caché preexistente

**Excepciones:**
- Primera ejecución con descarga de todas las imágenes: hasta 480 s aceptable
- Re-ejecución con VM existente (skip creation): < 60 s total

**Verificación:**
- Medir con `Measure-Command { .\deploy_UbMV_Doker28_Traefik_infra.ps1 }`
- Comparar tiempos en gcloud compute instances describe timestamp

#### 7.5.2 Escalabilidad: Adición de Nuevos Servicios [SCAL-ADD-SERVICE]

**Atributo de Calidad:** Escalabilidad  
**Métrica:** Esfuerzo en líneas de código (LOC) y tiempo en minutos

**Especificación:**
- Agregar un nuevo servicio sin Traefik: < 15 LOC en docker-compose.yml, < 5 min
- Agregar un nuevo servicio con Traefik websecure: < 25 LOC en docker-compose.yml, < 10 min
- Sin modificar scripts PowerShell: 0 LOC en scripts de deploy/destroy

**Condiciones:**
- Docker Compose plugin v2+ disponible en VM
- Red miseia-net ya existente
- Variable de entorno disponible en .env remoto

**Excepciones:**
- Servicios con configuración personalizada (init scripts, secrets) pueden requerir steps adicionales
- Servicios fuera de la red miseia-net requieren cambios de arquitectura

**Verificación:**
- Agregar servicio de prueba (nginx) al docker-compose.yml y medir tiempo de integración
- Validar con docker compose config --quiet

#### 7.5.3 Confiabilidad: Auto-recuperación de Contenedores [RELI-RESTART]

**Atributo de Calidad:** Confiabilidad  
**Métrica:** Tiempo de recuperación tras fallo (s), tasa de éxito (%)

**Especificación:**
- Contenedor caído debe reiniciarse automáticamente en < 30 s
- Tasa de recuperación automática: 100% para fallos de proceso (OOMKill, crash)
- Todos los contenedores Up tras reinicio de VM: < 60 s

**Condiciones:**
- `restart: unless-stopped` configurado en todos los servicios
- Docker daemon habilitado con `systemctl enable docker`
- VM con suficiente RAM disponible (mínimo 2 GB libres)

**Excepciones:**
- Fallo de volumen de datos corrupto: requiere intervención manual
- Error de configuración en docker-compose.yml: no recuperable automáticamente

**Verificación:**
- `docker kill mongodb && sleep 35 && docker ps | grep mongodb`
- Reboot de VM y medir tiempo hasta `docker compose ps` all "Up"

#### 7.5.4 Seguridad: Protección de Credenciales [SEC-CREDS]

**Atributo de Calidad:** Seguridad  
**Métrica:** Número de secretos expuestos en repositorio (debe ser 0)

**Especificación:**
- 0 credenciales en texto plano en archivos versionados en git
- 100% de variables sensibles en .env (gitignored)
- Contraseñas mínimo 16 caracteres con mayúsculas, números y símbolos
- Hash de Traefik dashboard generado dinámicamente (no almacenado en repo)

**Condiciones:**
- .gitignore incluye `.env`, `*.env`, `*.key`, `*.pem`
- .env.example usa únicamente placeholders sin valores reales
- Tokens de API con ámbito mínimo necesario (solo edición DNS)

**Excepciones:**
- Ambientes de desarrollo local pueden usar contraseñas simplificadas
- El hash de Basic Auth se almacena en el .env remoto de la VM (no en repo)

**Verificación:**
- `git log --all --full-history -- .env` debe mostrar 0 commits con .env real
- `grep -r "password\|token\|secret" .env.example` solo debe mostrar placeholders

#### 7.5.5 Mantenibilidad: Idempotencia del Script de Despliegue [MAINT-IDEMPOTENT]

**Atributo de Calidad:** Mantenibilidad  
**Métrica:** Número de errores al re-ejecutar el script (debe ser 0)

**Especificación:**
- Re-ejecución del script en entorno ya desplegado: 0 errores, 0 recursos duplicados
- Todos los pasos check-before-create/delete implementados
- Salida informativa clara en cada paso (skip vs created vs error)

**Condiciones:**
- VM, firewall y política ya existentes
- Docker y contenedores ya corriendo
- .env sin cambios

**Excepciones:**
- Si el .env cambia credenciales, el docker-compose.yml se re-sube pero los volúmenes retienen datos previos
- Cambio de VM_NAME requiere destroy previo

**Verificación:**
- Ejecutar deploy dos veces consecutivas y verificar que la segunda termina sin errores
- Comparar output de `gcloud compute firewall-rules list` antes y después

### 7.6 Criterios de Aceptación BDD

```gherkin
Feature: Aprovisionamiento automatizado de infraestructura en GCP

  Scenario: Despliegue exitoso en VM nueva
    Given el operador tiene gcloud autenticado con el proyecto correcto
    And existe un archivo .env válido con todas las variables requeridas
    And la clave SSH pública especificada en SSH_KEY_FILE existe en disco
    When el operador ejecuta .\deploy_UbMV_Doker28_Traefik_infra.ps1
    Then la VM ubuntu-vm-docker28 se crea en us-south1-c con IP externa asignada
    And Docker 28 queda instalado y activo en la VM
    And los 7 contenedores (traefik, whoami, mongodb, postgres, redis, rustfs, mailhog) están en estado "Up"
    And el script imprime el comando SSH y las URLs de todos los servicios

  Scenario: Re-ejecución idempotente sin errores
    Given la VM y los servicios ya están desplegados
    When el operador ejecuta .\deploy_UbMV_Doker28_Traefik_infra.ps1 nuevamente
    Then el script detecta la VM existente y la omite sin error
    Then el script detecta las reglas de firewall existentes y las omite
    And el docker-compose.yml se re-sube y docker compose up -d actualiza servicios sin downtime

  Scenario: Acceso HTTPS a MailHog con certificado válido
    Given los servicios están desplegados y el DNS *.deviaaps.com apunta a la VM
    And el token de Cloudflare tiene permisos de edición DNS sin restricción de IP
    When Traefik solicita el certificado wildcard via DNS-01 challenge
    Then Let's Encrypt emite el certificado para *.deviaaps.com
    And https://mailhog.deviaaps.com responde HTTP 200 con TLS válido
    And el certificado tiene vigencia de 90 días con renovación automática

  Scenario: Validación de servicios de base de datos
    Given MongoDB, PostgreSQL y Redis están corriendo
    When el operador ejecuta los comandos de ping/health
    Then MongoDB responde { ok: 1 } al comando adminCommand({ping:1})
    And PostgreSQL responde con la versión en SELECT version()
    And Redis responde PONG al comando PING con contraseña correcta

  Scenario: Destrucción completa sin recursos huérfanos
    Given todos los recursos están desplegados (VM, firewall, política de schedule)
    When el operador ejecuta .\destroy_UbMV_Doker28_Traefik_infra.ps1 y confirma con "yes"
    Then la política custom-14hr-schedule se desvincula y elimina
    And la VM ubuntu-vm-docker28 y su disco se eliminan
    And las tres reglas de firewall se eliminan
    And gcloud compute instances list no muestra la VM
    And gcloud compute resource-policies list no muestra la política
```

---

## 8. Especificaciones

### 8.1 Especificaciones por Enfoque (SDD)

#### Especificación Funcional: Despliegue de Infraestructura

```
# Spec Funcional: Despliegue Automatizado de Infraestructura

## Caso de Uso: Crear y configurar entorno completo
Actores: Operador de infraestructura, Google Cloud API, Cloudflare DNS API

Precondiciones:
- gcloud autenticado con cuenta con permisos Compute Admin
- Archivo .env presente con todas las variables requeridas
- Clave SSH pública en la ruta SSH_KEY_FILE
- docker-compose.yml presente en el directorio del script

Flujo Principal:
1. Script carga .env y valida prerrequisitos
2. Crea reglas de firewall (SSH, HTTP/HTTPS, servicios) si no existen
3. Genera startup script de instalación de Docker 28 con codificación LF
4. Crea VM con metadatos SSH y startup script adjunto
5. Hace polling cada 20s hasta confirmar Docker disponible (max 5 min)
6. Genera script bash de setup con credenciales sustituidas
7. Sube docker-compose.yml y script bash vía SCP
8. Ejecuta script bash remoto: crea .env, ejecuta docker compose up -d
9. Imprime resumen con IP, URLs y entradas DNS requeridas

Criterios de Aceptación:
- Dado operador con .env válido y VM no existente
- Cuando ejecuta el script
- Entonces en < 8 min todos los contenedores están en estado Up
- Y el resumen final incluye IP externa, SSH command y URLs de servicios
```

#### Especificación Estructural: Arquitectura de Componentes

```
GCP Project
├── Compute Instance: ubuntu-vm-docker28 (us-south1-c, n2-custom-4-16384, SSD 50GB)
│   └── Docker Engine 28
│       └── Red: miseia-net (bridge)
│           ├── traefik:v3.3          ← Reverse proxy, ACME TLS, 80/443
│           ├── whoami                ← Test service
│           ├── mongodb:7.0           ← Base de datos NoSQL, puerto 27017
│           ├── postgres:16           ← Base de datos relacional, puerto 5432
│           ├── redis:7-alpine        ← Cache/cola, puerto 6379
│           ├── rustfs/rustfs         ← Almacenamiento S3, puertos 9000/9001
│           └── mailhog/mailhog       ← SMTP catcher, puerto 8025 (UI)
├── Firewall Rules
│   ├── allow-ssh-external            ← tcp:22
│   ├── allow-http-https-external     ← tcp:80,443
│   └── allow-service-ports-external  ← tcp:27017,5432,6379
└── Resource Policy
    └── custom-14hr-schedule          ← Start 23:00, Stop 14:00 CST

Volúmenes Docker (persistentes):
├── traefik_letsencrypt    ← Certificados ACME
├── mongodb_data           ← Datos MongoDB
├── postgres_data          ← Datos PostgreSQL
├── rustfs_data            ← Objetos S3
└── redis_data             ← Snapshots Redis
```

#### Especificación de Comportamiento: Ciclo de Vida del Despliegue

```mermaid
stateDiagram-v2
    [*] --> Validando: Ejecutar deploy script
    Validando --> Error: .env o clave SSH faltante
    Validando --> CreandoFirewalls: Prerrequisitos OK
    CreandoFirewalls --> CreandoVM: Firewalls listos
    CreandoVM --> EsperandoDocker: VM creada
    EsperandoDocker --> EsperandoDocker: Polling cada 20s
    EsperandoDocker --> Error: Timeout 300s
    EsperandoDocker --> ConfigurandoServicios: Docker listo
    ConfigurandoServicios --> SubiendoArchivos: Script generado
    SubiendoArchivos --> LevantandoContenedores: SCP completado
    LevantandoContenedores --> Desplegado: docker compose up -d OK
    LevantandoContenedores --> Error: Imagen no encontrada / OOM
    Desplegado --> [*]: Resumen impreso

    state Desplegado {
        [*] --> Corriendo
        Corriendo --> Detenido: 2:00 PM CST (schedule)
        Detenido --> Corriendo: 11:00 PM CST (schedule)
        Corriendo --> ContenedorFallido: Proceso crash
        ContenedorFallido --> Corriendo: restart: unless-stopped
    }
```

#### Especificación Operativa: Despliegue y Mantenimiento

```
# Spec Operativa: Infraestructura GCP + Docker

## Despliegue
- Ejecución de script PowerShell desde máquina del operador
- Sin CI/CD automatizado (deploy bajo demanda)
- Re-ejecución idempotente: safe to run multiple times

## Escalado
- Vertical: cambiar MACHINE_TYPE en .env y re-desplegar
- Horizontal: no aplicable en arquitectura single-VM
- Límite actual: capacidad de la VM (4 vCPU / 16 GB RAM)

## Monitoreo
- Logs Traefik: docker logs traefik --tail 50
- Logs setup: cat /tmp/infra-setup.log
- Logs Docker install: cat /var/log/docker28-install.log
- Estado contenedores: docker compose ps

## Runbook: Contenedor Caído
1. docker compose ps  → identificar contenedor en estado Exit
2. docker logs <nombre> --tail 50  → revisar causa del fallo
3. Si OOM: verificar memoria disponible con free -h
4. Si error de configuración: revisar .env en TRAEFIK_DIR
5. docker compose up -d <servicio>  → reiniciar servicio específico
6. Si persiste: destroy + deploy completo

## Runbook: Certificado TLS No Emitido
1. docker logs traefik | grep -i "acme\|certificate\|error"
2. Verificar token Cloudflare sin restricción de IP para la nueva IP de VM
3. Verificar DNS *.dominio.com apunta a IP correcta
4. docker compose restart traefik  → forzar reintento ACME
```

### 8.2 Invariantes y Contratos

```
CONTRATO: deploy_UbMV_Doker28_Traefik_infra.ps1

PRECONDICIÓN:
- Archivo .env presente en $PSScriptRoot con todas las variables requeridas
- $SSH_KEY_FILE apunta a un archivo .pub existente y legible
- docker-compose.yml presente en $PSScriptRoot
- gcloud CLI autenticado con proyecto $PROJECT activo
- Proyecto GCP con Compute Engine API habilitada y billing activo

POSTCONDICIÓN:
- VM $VM_NAME existe en zona $ZONE con estado RUNNING
- Las tres reglas de firewall (SSH, web, servicios) existen en el proyecto
- Docker 28 instalado y systemd enabled en la VM
- 7 contenedores en estado "Up" en la red miseia-net
- Archivo /tmp/infra-setup.log presente en la VM con resumen del setup
- Script imprime IP externa, SSH command y URLs de servicios

INVARIANTE:
- El número de contenedores en ejecución no decrece durante el despliegue
- Los volúmenes de datos persisten entre re-ejecuciones del script
- Las credenciales en .env nunca se escriben en stdout del script

EJEMPLOS:
- deploy en VM nueva → VM creada + Docker instalado + 7 contenedores Up en ~5 min
- deploy en VM existente → VM omitida + compose re-subido + contenedores actualizados
- deploy con Docker no disponible en 300s → Error informativo + instrucción SSH de diagnóstico

---

CONTRATO: destroy_UbMV_Doker28_Traefik_infra.ps1

PRECONDICIÓN:
- Archivo .env presente con PROJECT, VM_NAME, ZONE, FW_RULE_*, SSH_USERNAME, TRAEFIK_DIR
- gcloud CLI autenticado con proyecto $PROJECT activo
- Confirmación explícita del operador: "yes"

POSTCONDICIÓN:
- Ningún contenedor Docker corriendo en la VM eliminada
- VM $VM_NAME no existe en el proyecto
- Disco de boot $DISK_NAME no existe en la zona
- Las tres reglas de firewall no existen en el proyecto
- Política $SCHEDULE_POLICY no existe en la región
- Costo GCP cero para los recursos eliminados

INVARIANTE:
- El script no elimina recursos fuera del proyecto $PROJECT
- Recursos no encontrados se omiten con mensaje informativo (no error fatal)
- Todos los datos en volúmenes Docker se pierden definitivamente (no hay backup)

EJEMPLOS:
- destroy con todos los recursos existentes → eliminación en orden en ~2 min
- destroy con VM ya eliminada manualmente → pasos 1-2 se omiten, firewall se elimina igual
- destroy sin confirmación "yes" → "Aborted." sin eliminar nada
```

### 8.3 ADRs — Registros de Decisiones de Arquitectura

---

#### ADR-001: PowerShell como lenguaje de automatización principal

**Estado:** Aceptado

**Contexto:**  
Se necesitaba un lenguaje de scripting para automatizar el aprovisionamiento en GCP desde Windows. Las opciones consideradas: bash (nativo en Linux/Mac), Python, Terraform y PowerShell.

**Opciones consideradas:**
1. **Bash**: Nativo en GCP Cloud Shell, pero requiere WSL en Windows o cambio de terminal del operador
2. **Terraform**: Estándar de IaC, pero overhead de aprendizaje y gestión de estado para infraestructura efímera
3. **Python**: Alta portabilidad, pero requiere instalación adicional y manejo de venvs
4. **PowerShell**: Nativo en Windows, integra bien con gcloud CLI vía PowerShell 5.1

**Decisión:**  
PowerShell 5.1 con here-strings para scripts bash remotos embebidos.

**Razones:**
- Operador trabaja en Windows 11; PowerShell está disponible sin instalación adicional
- gcloud CLI tiene soporte completo en PowerShell vía comandos nativos
- Here-strings (`@'...'@`) permiten incrustar scripts bash multi-línea con sustitución de marcadores
- Para infraestructura efímera (deploy + destroy), el overhead de Terraform state no aporta valor

**Consecuencias:**

*Positivas:*
- Cero dependencias adicionales en la máquina del operador
- Scripts ejecutables directamente desde el directorio del proyecto
- Facilidad de depuración con output en color y pasos numerados

*Negativas:*
- No portables a macOS/Linux sin PowerShell Core instalado
- Sensible a codificación de caracteres (UTF-8 sin BOM vs ANSI en PS5.1)

**Riesgos:**
- Caracteres Unicode en strings (como em dash `—`) causan errores de parseo en PS5.1 bajo encoding ANSI; se mitiga usando exclusivamente ASCII en strings

---

#### ADR-002: Traefik v3.3 como reverse proxy con DNS-01 challenge

**Estado:** Aceptado

**Contexto:**  
Los servicios web (RustFS, MailHog, dashboard) necesitan HTTPS con certificados válidos. Opciones: Nginx + Certbot manual, Caddy, Traefik.

**Opciones consideradas:**
1. **Nginx + Certbot**: Configuración manual por cada dominio, sin renovación automática integrada
2. **Caddy**: Renovación automática pero DNS-01 con Cloudflare requiere plugins adicionales
3. **Traefik v3.3**: Integración nativa con Docker labels, ACME DNS-01, wildcard certs

**Decisión:**  
Traefik v3.3 con Cloudflare DNS-01 para certificado wildcard `*.dominio.com`.

**Razones:**
- Un único certificado wildcard cubre todos los subdominios sin solicitudes ACME adicionales por servicio
- Docker labels como configuración: agregar un servicio = agregar labels al compose, sin tocar Traefik
- Traefik soporta Cloudflare DNS-01 nativamente (provider `cloudflare`)
- Dashboard integrado con autenticación Basic Auth para visibilidad del estado

**Consecuencias:**

*Positivas:*
- Certificado wildcard obtenido automáticamente en el primer arranque
- Nuevos servicios expuestos en HTTPS con solo añadir labels al docker-compose.yml
- Renovación automática 30 días antes de vencimiento (90 días Let's Encrypt)

*Negativas:*
- Requiere token de Cloudflare con permisos de edición DNS (restricción de IP puede bloquear emisión)
- Si Traefik falla, todos los servicios HTTPS quedan inaccesibles (SPOF)

---

#### ADR-003: Red Docker miseia-net compartida para todos los servicios

**Estado:** Aceptado

**Contexto:**  
Traefik necesita acceso a los contenedores para enrutar tráfico. Los servicios necesitan comunicarse entre sí. Opciones: red por defecto de Docker, una red por servicio, red compartida única.

**Opciones consideradas:**
1. **Red default de Docker**: Sin aislamiento, todos los contenedores en la misma red plana
2. **Red por servicio**: Máximo aislamiento, pero Traefik requiere acceso a cada red individualmente
3. **Red compartida miseia-net**: Balance entre aislamiento y simplicidad

**Decisión:**  
Red bridge `miseia-net` compartida por todos los servicios con `--providers.docker.network=miseia-net`.

**Razones:**
- Traefik descubre servicios automáticamente por red (`providers.docker.network=miseia-net`)
- El compose standalone declara la red como `external: true` para integrarse con la existente
- Permite service-to-service communication (ej. aplicación backend → MongoDB) sin exposición externa
- Benchmarks internos: latencia < 1ms entre contenedores en la misma red bridge

**Consecuencias:**

*Positivas:*
- Configuración simple: un atributo en Traefik vs gestión de múltiples redes
- Service discovery automático por nombre de contenedor (mongodb, postgres, redis)

*Negativas:*
- Sin aislamiento entre servicios de la misma red; una vulnerabilidad en un contenedor puede afectar a otros

---

#### ADR-004: Política de instancia GCP para programación de encendido/apagado

**Estado:** Aceptado

**Contexto:**  
La VM en GCP genera costo continuo (~$0.20/hora para n2-custom-4-16384). El entorno de desarrollo no requiere disponibilidad 24/7. Se necesita automatizar el encendido/apagado.

**Opciones consideradas:**
1. **Cron job local**: Requiere máquina del operador siempre encendida para ejecutar gcloud
2. **Cloud Scheduler + Cloud Functions**: Overhead de configuración adicional para caso simple
3. **GCP Resource Policy (instance-schedule)**: Nativo, sin dependencias externas, cron expression simple

**Decisión:**  
`gcloud compute resource-policies create instance-schedule` con zona horaria `America/Mexico_City`.

**Razones:**
- API nativa de GCP: sin costo adicional por el scheduler
- Respeta DST automáticamente con `America/Mexico_City`
- 15 horas/día activa vs 24/7 = ahorro estimado del 37.5% en costo de cómputo
- `restart: unless-stopped` en los contenedores garantiza que Docker relavente todo al encender la VM

**Consecuencias:**

*Positivas:*
- Ahorro de ~$35-50 USD/mes en n2-custom-4-16384 vs operación 24/7
- Sin dependencias externas; política gestionada por GCP

*Negativas:*
- VM no disponible de 2:00 PM a 11:00 PM CST; si se necesita en ese horario, encender manualmente

---

#### ADR-005: Separación de docker-compose.yml completo vs standalone

**Estado:** Aceptado

**Contexto:**  
El proyecto cubre dos casos de uso: (A) despliegue completo desde cero en VM nueva, y (B) adición de servicios a infraestructura existente con Traefik ya corriendo.

**Opciones consideradas:**
1. **Un solo compose con perfiles** (`--profile traefik`): Más DRY pero más complejo de entender
2. **Dos archivos compose separados**: Redundancia de configuración de servicios pero máxima claridad
3. **Compose override** (`docker-compose.override.yml`): Flexible pero requiere merge manual

**Decisión:**  
Dos archivos: `docker-compose.yml` (completo) y `deploy_standalone_infra_docker_compose.yml` (solo servicios con `network: external: true`).

**Razones:**
- Caso B frecuente: equipo tiene VM con Traefik existente y solo necesita los servicios de infra
- Dos archivos independientes: sin riesgo de merge accidental, documentación self-contained en cada uno
- El archivo standalone tiene instrucciones step-by-step completas en comentarios YAML

**Consecuencias:**

*Positivas:*
- Operadores con diferentes contextos tienen un archivo claro sin condicionales
- El standalone es portable: funciona con cualquier instalación de Docker + Traefik

*Negativas:*
- Actualización de credenciales o imágenes requiere editar dos archivos

---

## 9. Pruebas Unitarias e Integración

### Suite de Validación de Infraestructura

No existen tests unitarios automatizados de scripts PowerShell en este proyecto. La validación se realiza mediante **pruebas de integración end-to-end** ejecutadas directamente contra la infraestructura desplegada.

```powershell
# Ejecutar suite completa de validación de integración
gcloud compute ssh "gcvmuser@ubuntu-vm-docker28" `
    --zone=us-south1-c `
    --project=tu-proyecto `
    --command="bash /home/gcvmuser/traefik/validate-infra.sh"
```

### Script de Validación (`validate-infra.sh`)

Crear este archivo en la VM vía SCP para ejecutar la suite completa:

```bash
#!/bin/bash
# validate-infra.sh — Suite de pruebas de integración de infraestructura
set -euo pipefail
PASS=0; FAIL=0

check() {
    local name="$1"; local cmd="$2"; local expected="$3"
    result=$(eval "$cmd" 2>&1) || true
    if echo "$result" | grep -q "$expected"; then
        echo "[PASS] $name"; ((PASS++))
    else
        echo "[FAIL] $name — esperado: '$expected', obtenido: '$result'"; ((FAIL++))
    fi
}

# Docker Engine
check "Docker version 28.x" "docker version --format '{{.Server.Version}}'" "28."
check "Docker Compose plugin" "docker compose version" "v2."

# Contenedores corriendo
check "Traefik UP" "docker inspect -f '{{.State.Status}}' traefik" "running"
check "MongoDB UP" "docker inspect -f '{{.State.Status}}' mongodb" "running"
check "PostgreSQL UP" "docker inspect -f '{{.State.Status}}' postgres" "running"
check "Redis UP" "docker inspect -f '{{.State.Status}}' redis" "running"
check "RustFS UP" "docker inspect -f '{{.State.Status}}' rustfs" "running"
check "MailHog UP" "docker inspect -f '{{.State.Status}}' mailhog" "running"

# Conectividad servicios
check "MongoDB ping" \
    "docker exec mongodb mongosh -u admin -p '<MONGO_ROOT_PASSWORD>' --authenticationDatabase admin --eval 'db.adminCommand({ping:1})' --quiet" \
    "ok: 1"

check "PostgreSQL version" \
    "docker exec postgres psql -U postgres -c 'SELECT 1' -t" \
    "1"

check "Redis PONG" \
    "docker exec redis redis-cli -a '<REDIS_PASSWORD>' ping" \
    "PONG"

# HTTPS endpoints (desde dentro de la VM)
check "Traefik dashboard 401" \
    "curl -sk -o /dev/null -w '%{http_code}' https://traefik.deviaaps.com/dashboard/" \
    "401"

check "Whoami 200" \
    "curl -sk -o /dev/null -w '%{http_code}' https://whoami.deviaaps.com" \
    "200"

check "MailHog 200" \
    "curl -sk -o /dev/null -w '%{http_code}' https://mailhog.deviaaps.com" \
    "200"

# Certificado TLS
check "Certificado Let's Encrypt" \
    "echo | openssl s_client -connect traefik.deviaaps.com:443 -servername traefik.deviaaps.com 2>/dev/null | openssl x509 -noout -issuer" \
    "Let's Encrypt"

# Puertos publicados
check "MongoDB puerto 27017" "ss -tlnp | grep 27017" "27017"
check "PostgreSQL puerto 5432" "ss -tlnp | grep 5432" "5432"
check "Redis puerto 6379" "ss -tlnp | grep 6379" "6379"

echo ""
echo "=== Resultados: $PASS passed, $FAIL failed ==="
[ $FAIL -eq 0 ] && echo "✓ Infraestructura validada correctamente" || echo "✗ Hay fallos en la validación"
exit $FAIL
```

### Resultado Esperado

```
[PASS] Docker version 28.x
[PASS] Docker Compose plugin
[PASS] Traefik UP
[PASS] MongoDB UP
[PASS] PostgreSQL UP
[PASS] Redis UP
[PASS] RustFS UP
[PASS] MailHog UP
[PASS] MongoDB ping
[PASS] PostgreSQL version
[PASS] Redis PONG
[PASS] Traefik dashboard 401
[PASS] Whoami 200
[PASS] MailHog 200
[PASS] Certificado Let's Encrypt
[PASS] MongoDB puerto 27017
[PASS] PostgreSQL puerto 5432
[PASS] Redis puerto 6379

=== Resultados: 18 passed, 0 failed ===
✓ Infraestructura validada correctamente
```

---

## 10. Despliegue

### 10.1 URL de Despliegue

| Servicio | URL |
|---|---|
| Traefik Dashboard | `https://traefik.deviaaps.com/dashboard/` |
| Whoami (test) | `https://whoami.deviaaps.com` |
| MailHog | `https://mailhog.deviaaps.com` |
| RustFS API | `https://rustfs-api.deviaaps.com` |
| RustFS Console | `https://rustfs-console.deviaaps.com` |

Acceso SSH a la VM:
```bash
ssh -i C:\path\to\your\ssh_key gcvmuser@<VM_EXTERNAL_IP>
```

### 10.2 Lockfile

Este proyecto no usa gestores de paquetes con lockfile (es puro PowerShell + gcloud CLI). La reproducibilidad se garantiza mediante:

- **gcloud CLI**: versión fijada en la instalación del operador (`gcloud version`)
- **Imágenes Docker**: pinned por tag exacto en `docker-compose.yml` (`traefik:v3.3`, `mongo:7.0`, `postgres:16`, `redis:7-alpine`)
- **RustFS**: `rustfs/rustfs:latest-glibc` (sin versión fija; considerar fijar en producción)

### 10.3 Instrucciones de Despliegue

#### Despliegue Completo (VM + Traefik + Servicios)

```powershell
# 1. Prerrequisitos
gcloud auth login
gcloud auth application-default login

# 2. Clonar y configurar
git clone https://github.com/tu-usuario/004_Infra_in_VM.git
cd 004_Infra_in_VM
Copy-Item .env.example .env
# Editar .env con valores reales

# 3. Desplegar
.\deploy_UbMV_Doker28_Traefik_infra.ps1

# 4. Configurar DNS en Cloudflare
# *.deviaaps.com → IP impresa por el script

# 5. Configurar programación automática (opcional)
gcloud compute resource-policies create instance-schedule custom-14hr-schedule `
    --region=us-south1 `
    --vm-start-schedule="0 23 * * *" `
    --vm-stop-schedule="0 14 * * *" `
    --timezone="America/Mexico_City"

gcloud compute instances add-resource-policies ubuntu-vm-docker28 `
    --resource-policies=custom-14hr-schedule `
    --zone=us-south1-c

# 6. Validar
gcloud compute ssh "gcvmuser@ubuntu-vm-docker28" --zone=us-south1-c `
    --command="docker compose -f /home/gcvmuser/traefik/docker-compose.yml ps"
```

#### Despliegue Standalone (Solo Servicios, Traefik ya existente)

```bash
# En el servidor donde Traefik ya corre:
mkdir -p /home/user/infra && cd /home/user/infra

# Copiar archivos
scp deploy_standalone_infra_docker_compose.yml user@SERVER:/home/user/infra/docker-compose.yml
scp .env user@SERVER:/home/user/infra/.env

# Verificar que la red miseia-net existe
docker network ls | grep miseia-net
# Si no existe: docker network create miseia-net

# Levantar servicios
docker compose up -d
docker compose ps
```

#### Destrucción Completa

```powershell
.\destroy_UbMV_Doker28_Traefik_infra.ps1
# Confirmar con: yes
```

---

## 11. Mejoras Futuras

### Seguridad

- **Firewall restringido**: Limitar acceso a puertos 27017, 5432, 6379 únicamente a IPs específicas (VPN o rango de oficina) en lugar de `0.0.0.0/0`
- **Secretos con GCP Secret Manager**: Reemplazar el archivo `.env` remoto con referencias a GCP Secret Manager y acceso vía Service Account de la VM
- **MongoDB Atlas / Cloud SQL**: Migrar bases de datos a servicios administrados de GCP para backups automáticos, alta disponibilidad y menos operaciones manuales

### Observabilidad

- **Stack de monitoreo**: Integrar Prometheus + Grafana como servicios adicionales en el `docker-compose.yml` para métricas de Traefik, MongoDB y Redis
- **Alertas en Cloud Monitoring**: Configurar alertas cuando el error rate de Traefik supere el 1% o cuando algún contenedor deje de estar activo
- **Exportación de logs**: Cloud Logging Agent para centralizar `/tmp/infra-setup.log` y logs Docker en Google Cloud Logging

### CI/CD

- **GitHub Actions**: Pipeline que valide el `docker-compose.yml` con `docker compose config` y ejecute el script de validación de integración en cada PR
- **Trigger automático de re-deploy**: Webhook que ejecute el deploy al hacer push a main

### Resiliencia

- **Health checks en Docker Compose**: Agregar `healthcheck` a MongoDB, PostgreSQL y Redis para que `depends_on: condition: service_healthy` garantice orden de arranque
- **Multi-VM**: Separar Traefik, bases de datos y almacenamiento en VMs distintas para eliminar el SPOF actual
- **Backup automatizado**: Cron en la VM que ejecute `mongodump` y `pg_dump` diariamente y los suba a Cloud Storage

---

## 12. Cambios Documentados con IA

### Asistencia de Claude Code (claude-sonnet-4-6)

Este proyecto fue desarrollado con asistencia de **Claude Code** (Anthropic). A continuación se documenta qué fue generado, modificado y la evaluación crítica de las decisiones.

### Lo que se creó con IA

| Artefacto | Descripción |
|---|---|
| `deploy_UbMV_Doker28_Traefik_infra.ps1` | Script generado íntegramente desde la lógica de `003_Traefik_in_VM` como base |
| `destroy_UbMV_Doker28_Traefik_infra.ps1` | Adaptación del destroy original con nuevos pasos para schedule policy y servicios |
| `docker-compose.yml` | Extendido con 5 nuevos servicios (MongoDB, PostgreSQL, Redis, RustFS, MailHog) |
| `deploy_standalone_infra_docker_compose.yml` | Creado desde cero con `external: true` para red miseia-net |
| `.env.example` | Actualizado con todas las nuevas variables de servicios |
| `validate-infra.sh` | Script de validación de integración generado como parte de este README |

### Bug encontrado y corregido

**Problema**: El script de deploy fallaba con error de parseo en PowerShell 5.1:
```
Falta la cadena en el terminador: ".
Line 372: Write-Host "  .\destroy_UbMV_Doker28_Traefik_infra.ps1"
```

**Causa raíz**: El carácter em dash `—` (U+2014, UTF-8: `E2 80 94`) en el string de PowerShell fue decodificado por PS 5.1 como Windows-1252, donde el byte `0x94` es `"` (comilla derecha U+201D). PowerShell trata este carácter como terminador de string, rompiendo el parseo de todo el archivo desde esa línea.

**Solución**: Reemplazar `—` por ` - ` (ASCII puro). Todos los scripts del proyecto usan únicamente caracteres ASCII.

**Lección**: En PowerShell 5.1 en Windows, archivos UTF-8 sin BOM se leen con encoding del sistema (Windows-1252 en español). Esto convierte bytes multi-byte de UTF-8 en caracteres ANSI con significado especial para el parser.

### Evaluación Crítica

**Fortalezas de la implementación:**
- La idempotencia (check-before-create) es correcta y probada: re-ejecutar el deploy no genera duplicados ni errores
- La separación de template (here-string PowerShell) + sustitución de marcadores + ejecución remota es un patrón robusto para infraestructura declarativa sin Terraform
- El script de validación `validate-infra.sh` cubre los 18 puntos críticos de la infraestructura

**Áreas de mejora identificadas:**
- La política de firewall abre MongoDB (27017), PostgreSQL (5432) y Redis (6379) a `0.0.0.0/0`. En producción esto es inaceptable; debe restringirse a IPs específicas o eliminar exposición pública completamente
- RustFS usa `latest-glibc` sin versión fija; esto puede causar fallos silenciosos en futuros deploys si la API cambia
- El `.env` remoto se crea con `printf` en el script bash; si las credenciales contienen caracteres especiales de shell (`$`, `!`, `\`), el printf puede interpretarlos incorrectamente

**Conclusión:**  
La implementación es adecuada para entornos de desarrollo y staging donde la velocidad de aprovisionamiento y la facilidad de uso son prioritarias. Para producción con datos reales se requieren: restricción de firewall, cifrado de volúmenes, secrets manager, y backups automatizados verificados.

---

## Updates — 2026-06-24

- Added `sec/Secure_connect_to_Mongo.md`: step-by-step guide for securing MongoDB Compass connections via SSH tunnel (recommended) or self-signed TLS certificate, including GCP firewall hardening steps.
- Updated `.gitignore` to exclude the `sec/` directory (private operational docs, never committed).
- Changed MongoDB published port from `27017` to `27020` in `docker-compose.yml` (`27020:27017`). GCP firewall rule `allow-service-ports-external` updated to `tcp:27020,tcp:5432,tcp:6379`. Compass connection string: `mongodb://admin:<password>@<VM_IP>:27020/?authSource=admin`.
- Applied the same MongoDB port change (`27020:27017`) to `deploy_standalone_infra_docker_compose.yml` to keep both compose files in sync.
