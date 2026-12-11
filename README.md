# 💬 ConnectChatServer — LXC-Installer

[![ConnectChats](https://img.shields.io/badge/ConnectChats-Selfhost-blue)](https://github.com/ConnectChats/ConnectChats)
[![Lizenz Installer](https://img.shields.io/badge/Installer-MIT-green)](LICENSE)
[![Upstream](https://img.shields.io/badge/Upstream-AGPL--3.0-orange)](https://github.com/ConnectChats/ConnectChats/blob/main/selfhost/LICENSE)

Ein-Klick-Installer für **[ConnectChats](https://github.com/ConnectChats/ConnectChats)** (Selfhost-Version) —
WhatsApp, Telegram, Slack & mehr verschlüsselt speichern und per **MCP** von der eigenen KI
(Claude, ChatGPT, Claude Code …) durchsuchen lassen — als **LXC-Container** auf Proxmox VE,
im Stil der Proxmox VE Community Scripts.

## Einzeiler

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/ConnectChatServer/main/install/connectchats.sh)"
```

Das Script muss **auf dem Proxmox-Host** (als root) ausgeführt werden.

> Offline-/Kopie-Start (ohne GitHub): Ordner auf den Proxmox-Host kopieren und mit
> Asset-Verzeichnis starten: `CONNECTCHATS_ASSET_DIR=$PWD/install bash install/connectchats.sh`

## Was passiert

| Schritt | Details |
|---|---|
| CT-ID | automatisch die nächste freie (überschreibbar via `--ctid`) |
| Template | Debian 13 (falls nicht vorhanden: `pveam download`, arch-geprüft) |
| Ressourcen | 2 vCPU · 2048 MB RAM · 512 MB Swap · 10 GB Disk |
| Features | unprivileged, `nesting=1,keyctl=1` (Docker-in-LXC), `onboot=1` |
| Hostname | `connectchats` |
| Stack | Docker CE + Compose: `ghcr.io/connectchats/connectchats` + Postgres 17 |
| Web-UI | `http://<CT-IP>:8080` (Passkey nur über HTTPS/localhost, siehe unten) |
| Daten | Postgres unter `/var/lib/connectchats/postgres` im CT |
| Secrets | generiert in `/opt/connectchats/.env` (chmod 600), beim Update **nie rotiert** |
| Reboot-sicher | `onboot=1` + systemd-Unit `connectchats.service` + `restart: always` |
| Verifikation | Docker-Check + HTTP-Check (localhost **und** CT-IP) am Ende |

Die Compose-Datei (`install/connectchats-compose.yml`) basiert auf dem offiziellen
Selfhost-Compose von ConnectChats. Abweichungen (dokumentiert, absichtlich):

- Postgres-Daten als **Bind-Mount** `/var/lib/connectchats/postgres` statt Named Volume
  (im CT sichtbar, CT-Backup umfasst sie mit)
- Secrets aus der `.env` des CT statt hartcodierter Werte; `DATABASE_URL` wird aus
  `POSTGRES_USER`/`POSTGRES_PASSWORD` zusammengesetzt
- Host-Port per `APP_PORT`/`PORT=` steuerbar (Container bleibt 8080)
- Logging-Limits (`max-size: 10m`) gegen volle Platten

## ⚠️ Passkey braucht HTTPS oder localhost

Der Login läuft **nur per Passkey** (Fingerprint/Gesicht/PIN, WebAuthn). Browser akzeptieren
das nur in sicheren Kontexten — eine LAN-IP per HTTP geht **nicht**.

- **Schnelltest** (vom eigenen PC):

  ```bash
  ssh -L 8080:<CT-IP>:8080 root@<Proxmox-Host-IP>   # Tunnel via Proxmox-Host (CT-root hat kein Login-Passwort/Key)
  ```

  dann `http://localhost:8080` im Browser öffnen → Passkey anlegen.

- **Dauerhaft:** Reverse-Proxy (Caddy/NPM/…) mit eigener Domain + TLS davor, dann den
  Installer (oder ein Update) mit `--public-url https://<domain>` laufen lassen.
  Damit zeigt ConnectChats auch die korrekte MCP-Adresse an.

Die erste Passkey-Erstellung fragt einmal nach dem `ACCESS_TOKEN` (steht in der `.env`,
siehe unten) — damit nicht jemand anders die Instanz kapert, der die URL zuerst findet.

## 🔑 Secrets — wichtigste Regeln

Der Installer generiert beim ersten Lauf drei Secrets in `/opt/connectchats/.env` (chmod 600)
und gibt sie **nicht** im Log aus:

- **`ENCRYPTION_SECRET`** — öffnet alle gespeicherten Nachrichten. **Niemals ändern**
  (Änderung = alle Chats unlesbar) und **extern sichern** (Passwortmanager).
  Ansehen: `pct exec <CT-ID> -- cat /opt/connectchats/.env`
- **`ACCESS_TOKEN`** — autorisiert KI-Apps am MCP-Endpunkt (`/mcp`) und schaltet die
  erste Passkey-Erstellung frei. Wird vom Installer generiert — du musst ihn **nicht**
  selbst erzeugen. Nur den Token ausgeben (auf dem Proxmox-Host):

  ```bash
  pct exec <CT-ID> -- grep '^ACCESS_TOKEN=' /opt/connectchats/.env | cut -d= -f2-
  ```
- **`POSTGRES_PASSWORD`** — nur für die interne DB-Verbindung.

Beim Update bleiben alle drei Secrets unverändert erhalten (per Harness-Test abgesichert).

## Erste Schritte

1. Nach der Installation Passkey per Schnelltest-SSH-Tunnel oder HTTPS-Domain anlegen
2. In der Web-UI **WhatsApp** verlinken (QR-Code: WhatsApp → Einstellungen → Verknüpfte Geräte),
   **Telegram** (eigene API-ID/Hash von [my.telegram.org](https://my.telegram.org/apps), siehe
   unten) und **Slack** (App aus der UI erstellen, `xoxp-…`-Token einfügen)
3. KI-App per MCP verbinden — die UI zeigt den Endpunkt; per CLI z. B.:

   ```bash
   claude mcp add --transport http connectchats https://<deine-url>/mcp \
     --header "Authorization: Bearer <ACCESS_TOKEN>"
   ```

   Für Apps, die nur eine URL akzeptieren: `https://<deine-url>/mcp/<ACCESS_TOKEN>` (privat halten!)

4. DHCP-Reservierung für die CT-IP im Router setzen

Verfügbare MCP-Tools (nur lesend — es wird nie aus deinen Konten gesendet):
`list_chats`, `read_chat`, `search_messages`.

### Telegram (optional, beim Install mitgeben)

Ohne eigene API-Credentials geht die Telegram-Bridge nicht. App auf my.telegram.org anlegen, dann:

```bash
... " --telegram-api-id 12345 --telegram-api-hash abcdef..."
```

oder später per Update nachreichen.

## Sicherheitshinweise

- Die **DB enthält die Session-Schlüssel** der verlinkten Konten (WhatsApp-Gerät etc.)
 halbschlüsselt — wer die DB kopiert, kann ggf. als diese Konten auftreten. Datenbank wie
  ein Passwort behandeln, nur **eine** ConnectChats-Instanz pro WhatsApp-Konto betreiben.
- Nach außen nur über Reverse-Proxy mit TLS freigeben, nie den rohen Port 8080 ins Internet.
  Ohne Cloud-KI-Anbindung (ChatGPT/Claude-Connector) bleibt der CT komplett im LAN.
- Chatnamen, Zeiten und Dateigrößen/Metadaten liegen unverschlüsselt vor (wie upstream).

## Optionen

```text
--ctid <ID>              CT-ID festlegen (existierender CT => Update)
--update                 ConnectChats im bestehenden CT aktualisieren (Image-Pull)
--status                 Status von CT, Stack und Web-UI anzeigen
--uninstall --yes        CT samt Daten löschen
--public-url <URL>       Öffentliche URL (Reverse-Proxy), z. B. https://chat.example.de
--telegram-api-id <ID>   Telegram-API-ID (my.telegram.org)
--telegram-api-hash <H>  Telegram-API-Hash
--debug                  bash -x-Log nach /tmp/connectchats-install.log
```

Umgebungsvariablen (Defaults): `CT_ID`, `CORES=2`, `RAM=2048`, `DISK=10`, `PORT=8080`,
`TZ=Europe/Berlin`, `CONNECTCHATS_IMAGE_TAG=latest`, `STORAGE=auto`, `BRIDGE=vmbr0`,
`PUBLIC_URL=`, `TELEGRAM_API_ID=`, `TELEGRAM_API_HASH=`.

## Tests

Mock-Harness (kein echter Proxmox nötig, Outer gegen Mocks, Inner echt mit Pfad-Umschreibung):

```bash
bash harness/run.sh   # 26 Fälle, u. a. Secret-Erhalt, DNS-/apt-Fallbacks, Spawn-Fail
```

## Lizenz

Installer: MIT (siehe [LICENSE](LICENSE)). Upstream ConnectChats (selfhost): AGPL-3.0 —
als eigener Server betreiben ist damit unproblematisch.
