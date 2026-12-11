#!/usr/bin/env bash
#=============================================================================
# 💬 ConnectChats — Inner-Setup (läuft INNERHALB des LXC)
# MARKER: CONNECTCHATS-INNER-VERSION 1.0.0
#-----------------------------------------------------------------------------
# Wird vom Outer-Script (install/connectchats.sh) per pct push + pct exec ausgeführt.
# Modus/Parameter kommen als Umgebungsvariablen (MODE, PORT, TZ, IMAGE_TAG,
# PUBLIC_URL, TELEGRAM_API_ID/HASH, APP_DIR, DATA_DIR, HOST_NS).
# Idempotent: kann beliebig oft erneut ausgeführt werden (Install == Update).
#=============================================================================
set -euo pipefail

MODE="${MODE:-install}"
PORT="${PORT:-8080}"
PUBLIC_URL="${PUBLIC_URL:-}"
TELEGRAM_API_ID="${TELEGRAM_API_ID:-}"
TELEGRAM_API_HASH="${TELEGRAM_API_HASH:-}"
GIVEN_ENCRYPTION_SECRET="${CONNECTCHATS_ENCRYPTION_SECRET:-}"
GIVEN_ACCESS_TOKEN="${CONNECTCHATS_ACCESS_TOKEN:-}"
TZ="${TZ:-Europe/Berlin}"
IMAGE_TAG="${IMAGE_TAG:-latest}"
APP_DIR="${APP_DIR:-/opt/connectchats}"
DATA_DIR="${DATA_DIR:-/var/lib/connectchats}"
HOST_NS="${HOST_NS:-}"
COMPOSE_FILE="${APP_DIR}/docker-compose.yml"
ENV_FILE="${APP_DIR}/.env"
UNIT_FILE="/etc/systemd/system/connectchats.service"
LOG_FILE="/var/log/connectchats-setup.log"

#--- Ausgabe-Helper (VOR dem ersten Aufruf definieren — Grube 22) -------------
C_INFO='\033[1;36m'; C_OK='\033[1;32m'; C_WARN='\033[1;33m'; C_ERR='\033[1;31m'; C_0='\033[0m'
info() { printf "${C_INFO}ℹ️${C_0}  %b\n" "$*"; }
ok()   { printf "${C_OK}✔${C_0}  %b\n" "$*"; }
warn() { printf "${C_WARN}⚠️${C_0}  %b\n" "$*"; }
err()  { printf "${C_ERR}✖${C_0}  %b\n" "$*" >&2; }
die()  { err "$*"; exit 1; }

#--- DNS/apt-Härtung (ZeitTracking/NodeN8N-Muster: chmod 0644 + _apt-Selbsttest
#    + APT::Sandbox::User=root-Fallback + 3 konsekutive getent-Erfolge) -------
verify_dns_or_fix() {
  local ok_count=0 tries=0
  while (( tries < 10 )); do
    if getent hosts deb.debian.org >/dev/null 2>&1; then
      ok_count=$((ok_count+1))
      if (( ok_count >= 3 )); then
        ok "DNS-Auflösung stabil (3 aufeinanderfolgende Erfolge)."
        return 0
      fi
    else
      ok_count=0
    fi
    sleep 2
    tries=$((tries+1))
  done
  warn "DNS flaky — schreibe Fallback-Nameserver nach /etc/resolv.conf ..."
  {
    if [[ -n "$HOST_NS" ]]; then echo "nameserver ${HOST_NS}"; fi
    echo "nameserver 1.1.1.1"
    echo "nameserver 8.8.8.8"
  } > /etc/resolv.conf
  chmod 0644 /etc/resolv.conf
  ok_count=0
  tries=0
  while (( tries < 5 )); do
    if getent hosts deb.debian.org >/dev/null 2>&1; then
      ok_count=$((ok_count+1))
      if (( ok_count >= 3 )); then
        ok "DNS-Fallback wirksam."
        return 0
      fi
    else
      ok_count=0
    fi
    sleep 2
    tries=$((tries+1))
  done
  die "DNS endgültig defekt — im CT prüfen: 'cat /etc/resolv.conf' und 'getent hosts deb.debian.org'."
}

fix_dns() {
  info "DNS/Rechte-Härtung (resolv.conf 0644, nsswitch.conf 0644, apt-Sandbox-Test) ..."
  local f
  for f in /etc/resolv.conf /etc/nsswitch.conf /etc/hosts; do
    if [[ -e "$f" ]]; then chmod 0644 "$f" 2>/dev/null || true; fi
  done
  # apt-Sandbox-Selbsttest: _apt muss selbst auflösen können
  local sandbox_ok=0
  if command -v runuser >/dev/null 2>&1 && id _apt >/dev/null 2>&1; then
    if runuser -u _apt -- getent hosts deb.debian.org >/dev/null 2>&1; then
      sandbox_ok=1
    fi
  fi
  if (( sandbox_ok != 1 )); then
    warn "apt-Sandbox (_apt) löst DNS nicht selbst auf — setze APT::Sandbox::User=root."
    printf 'APT::Sandbox::User "root";\n' > /etc/apt/apt.conf.d/99connectchats-sandbox
  fi
  verify_dns_or_fix
}

#--- curl sicherstellen, BEVOR irgendetwas heruntergeladen wird (Grube 21) ----
ensure_curl() {
  if command -v curl >/dev/null 2>&1; then
    ok "curl vorhanden."
    return 0
  fi
  info "curl fehlt auf dem nackten Template — installiere ..."
  if ! DEBIAN_FRONTEND=noninteractive apt-get install -y -qq curl ca-certificates; then
    apt-get update -qq
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq curl ca-certificates
  fi
  ok "curl installiert."
}

#--- apt ----------------------------------------------------------------------
apt_update_with_retries() {
  local attempt=1
  while (( attempt <= 5 )); do
    if apt-get update -qq; then
      ok "apt-get update erfolgreich."
      return 0
    fi
    warn "apt-get update Versuch ${attempt}/5 fehlgeschlagen — Retry in 5 s ..."
    sleep 5
    attempt=$((attempt+1))
  done
  die "apt-get update endgültig fehlgeschlagen (5 Versuche) — DNS prüfen: 'getent hosts deb.debian.org'."
}

#--- Basis-Pakete -------------------------------------------------------------
base_packages() {
  info "Installiere Basis-Pakete (ca-certificates, gnupg, openssl) ..."
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq ca-certificates curl gnupg openssl
}

#--- Docker CE + Compose ------------------------------------------------------
install_docker() {
  if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
    local ver
    ver="$(docker --version 2>/dev/null | awk '{print $3}' | tr -d ',' || true)"
    ok "Docker + Compose bereits installiert (${ver:-unbekannt})."
    systemctl enable --now docker >/dev/null 2>&1 || true
    return 0
  fi
  info "Installiere Docker CE (download.docker.com) ..."
  local codename arch
  codename="$(. /etc/os-release && printf '%s' "${VERSION_CODENAME:-bookworm}")"
  arch="$(dpkg --print-architecture)"
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL --proto '=https' --tlsv1.2 https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian %s stable\n' "$arch" "$codename" > /etc/apt/sources.list.d/docker.list
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  systemctl enable --now docker
  ok "Docker CE + Compose-Plugin installiert."
}

#--- Konfiguration ------------------------------------------------------------
write_env() {
  # Secrets NUR beim ersten Anlegen generieren und danach NIE rotieren:
  # ENCRYPTION_SECRET oeffnet alle gespeicherten Nachrichten — aendern = Datenverlust.
  local existing_enc="" existing_tok="" existing_pg=""
  if [[ -f "$ENV_FILE" ]]; then
    existing_enc="$(grep -E '^ENCRYPTION_SECRET=' "$ENV_FILE" | tail -1 | cut -d= -f2- || true)"
    existing_tok="$(grep -E '^ACCESS_TOKEN=' "$ENV_FILE" | tail -1 | cut -d= -f2- || true)"
    existing_pg="$(grep -E '^POSTGRES_PASSWORD=' "$ENV_FILE" | tail -1 | cut -d= -f2- || true)"
  fi
  local enc="$existing_enc" tok="$existing_tok" pg="$existing_pg"
  if [[ -z "$enc" || ${#enc} -lt 16 ]]; then
    enc="${GIVEN_ENCRYPTION_SECRET:-}"
    [[ -n "$enc" && ${#enc} -ge 16 ]] || enc="$(openssl rand -hex 32)"
  elif [[ -n "$GIVEN_ENCRYPTION_SECRET" && "$GIVEN_ENCRYPTION_SECRET" != "$enc" ]]; then
    warn "CONNECTCHATS_ENCRYPTION_SECRET gesetzt, weicht aber vom Bestand ab — BESTAND wird behalten (Schutz vor Datenverlust)."
  fi
  if [[ -z "$tok" || ${#tok} -lt 16 ]]; then
    tok="${GIVEN_ACCESS_TOKEN:-}"
    [[ -n "$tok" && ${#tok} -ge 16 ]] || tok="$(openssl rand -hex 32)"
  elif [[ -n "$GIVEN_ACCESS_TOKEN" && "$GIVEN_ACCESS_TOKEN" != "$tok" ]]; then
    warn "CONNECTCHATS_ACCESS_TOKEN gesetzt, weicht aber vom Bestand ab — BESTAND wird behalten."
  fi
  [[ -n "$pg" && ${#pg} -ge 8 ]] || pg="$(openssl rand -hex 24)"
  info "Schreibe ${ENV_FILE} (APP_PORT=${PORT}, Image=${IMAGE_TAG}, PUBLIC_URL=${PUBLIC_URL:-<Host-Header>}) ..."
  {
    echo "# Verwaltet vom ConnectChatServer-Installer — Secrets beim Update erhalten, NICHT von Hand aendern!"
    echo "# ENCRYPTION_SECRET unbedingt extern sichern (Passwortmanager) — ohne ihn oeffnen gespeicherte Nachrichten nicht."
    echo "ENCRYPTION_SECRET=${enc}"
    echo "ACCESS_TOKEN=${tok}"
    echo "POSTGRES_PASSWORD=${pg}"
    echo "APP_PORT=${PORT}"
    echo "TZ=${TZ}"
    echo "IMAGE_TAG=${IMAGE_TAG}"
    echo "PUBLIC_URL=${PUBLIC_URL}"
    echo "TELEGRAM_API_ID=${TELEGRAM_API_ID}"
    echo "TELEGRAM_API_HASH=${TELEGRAM_API_HASH}"
  } > "$ENV_FILE"
  chmod 0600 "$ENV_FILE"
  ok ".env geschrieben (0600). Secrets wurden NICHT ausgegeben — ansehen mit: cat ${ENV_FILE}"
}

# Detached Unit (Grube 23): oneshot + RemainAfterExit — NIE attached compose up
# als Main-Process; Ausfallsicherung über restart: always im Compose-File.
write_unit() {
  info "Schreibe systemd-Unit ${UNIT_FILE} (detached, oneshot+RemainAfterExit) ..."
  cat > "$UNIT_FILE" <<'UNIT'
[Unit]
Description=ConnectChats (Docker Compose)
Wants=network-online.target
After=network-online.target docker.service
Requires=docker.service

[Service]
Type=oneshot
RemainAfterExit=yes
TimeoutStartSec=600
ExecStart=/usr/bin/docker compose -f /opt/connectchats/docker-compose.yml --project-directory /opt/connectchats up -d --pull=missing
ExecStop=/usr/bin/docker compose -f /opt/connectchats/docker-compose.yml --project-directory /opt/connectchats stop

[Install]
WantedBy=multi-user.target
UNIT
  systemctl daemon-reload
  ok "Unit geschrieben."
}

#--- Stack --------------------------------------------------------------------
compose_cmd() {
  docker compose -f "$COMPOSE_FILE" --project-directory "$APP_DIR" "$@"
}

stack_up() {
  info "Ziehe ConnectChats-Image (${IMAGE_TAG}) + Postgres ..."
  if ! compose_cmd pull; then
    warn "Image-Pull fehlgeschlagen — fahre mit lokalem Image fort (falls vorhanden)."
  fi
  info "Starte ConnectChats-Stack (docker compose up -d) ..."
  compose_cmd up -d --remove-orphans
  ok "Stack gestartet."
}

wait_health() {
  local tries=0 code=""
  info "Warte auf ConnectChats-Weboberfläche (localhost:${PORT}) ..."
  while (( tries < 90 )); do
    # curl -sL: 2xx/3xx zählen (Grube 24 — kein Health-Check ohne -L)
    code="$(curl -sL -o /dev/null -m 5 -w '%{http_code}' "http://localhost:${PORT}/" || true)"
    if [[ "$code" =~ ^(2|3)[0-9][0-9]$ ]]; then
      ok "Web-UI antwortet (HTTP ${code})."
      return 0
    fi
    sleep 2
    tries=$((tries+1))
  done
  return 1
}

die_diagnostics() {
  err "ConnectChats-Weboberfläche antwortet nicht auf localhost:${PORT}."
  err "--- Container-Status (lock-frei) ---"
  timeout 15 docker ps -a --filter label=com.docker.compose.project=connectchats --format 'table {{.Names}}\t{{.Status}}' 2>/dev/null || true
  err "--- Letzte 30 Zeilen der ConnectChats-Logs ---"
  timeout 15 docker logs --tail 30 connectchats 2>&1 || true
  die "Stack nicht erreichbar — Logs oben lesen. Danach Outer erneut ausführen: --update"
}

stack_status() {
  info "Container-Status:"
  docker ps --filter label=com.docker.compose.project=connectchats --format '  {{.Names}}: {{.Status}}' || true
  local img
  img="$(docker images --format '{{.Repository}}:{{.Tag}} ({{.Size}})' ghcr.io/connectchats/connectchats 2>/dev/null | head -1 || true)"
  if [[ -n "$img" ]]; then
    info "Image: ${img}"
  fi
}

print_inner_summary() {
  echo ""
  ok "${MODE} abgeschlossen: ConnectChats läuft im CT."
  ok "Web-UI:     http://<CT-IP>:${PORT}  (lokal: http://localhost:${PORT})"
  ok "Daten:      ${DATA_DIR}/postgres (Postgres-Volume im CT)"
  ok "Secrets:    ${ENV_FILE} (0600) — ENCRYPTION_SECRET extern sichern!"
  ok "Log:        ${LOG_FILE}"
  echo "  Passkey geht nur ueber https oder localhost — Schnelltest:"
  echo "    ssh -L ${PORT}:<CT-IP>:${PORT} root@<Proxmox-Host-IP>  ->  http://localhost:${PORT}"
  echo "  ACCESS_TOKEN anzeigen (fuer Passkey-Erstellung + MCP):"
  echo "    grep '^ACCESS_TOKEN=' ${ENV_FILE} | cut -d= -f2-"
  echo ""
}

#--- Main (Funktionen zuerst, dann Aufrufe — Grube 22) ------------------------
assert_root() {
  if [[ $EUID -ne 0 ]]; then
    die "Inner-Script muss als root laufen (Outer ruft es per pct exec als root auf)."
  fi
}

main() {
  assert_root
  info "ConnectChats-Inner-Setup (Modus: ${MODE}) gestartet."
  ensure_curl
  fix_dns
  apt_update_with_retries
  base_packages
  install_docker

  if [[ ! -f "$COMPOSE_FILE" ]]; then
    die "Compose-Datei fehlt: ${COMPOSE_FILE} — Outer hat sie nicht gepusht? Outer erneut ausführen: --update"
  fi
  mkdir -p "$APP_DIR" "$DATA_DIR/postgres"
  write_env
  write_unit
  stack_up
  systemctl enable connectchats.service >/dev/null 2>&1 || true
  if ! wait_health; then
    die_diagnostics
  fi
  systemctl enable connectchats.service >/dev/null 2>&1 || true
  stack_status
  print_inner_summary
}

main
