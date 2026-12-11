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

## ✅ Empfohlene Einrichtung: HTTPS-Adresse (Tailscale) + Passkey je Gerät

Der Server läuft immer im CT (LAN-IP, Port 8080) — MCP-KIs verbinden sich dort per
`ACCESS_TOKEN`, ganz ohne Passkey. Der Passkey ist nur der **Dashboard-Login** und eine
reine Browser-Sache: WebAuthn erlaubt Passkeys nur in sicheren Kontexten (HTTPS-Name oder
`localhost`), und **jeder Browser/jedes Gerät braucht seinen eigenen Passkey**, der nur für
genau diese eine Adresse (Origin) gilt — ein `localhost`-Passkey funktioniert nicht unter
einer HTTPS-Adresse und umgekehrt. Der einfachste dauerhafte Weg: feste HTTPS-Adresse per
Tailscale Serve, Passkey einmal am iPhone (Face ID) und einmal am Laptop (Firefox) anlegen.

### Schritt 1: Tailscale im CT installieren (Userspace-Modus)

Der CT ist unprivilegiert und hat kein `/dev/net/tun` — Tailscale muss deshalb im
Userspace-Modus laufen. **Falle:** Das Install-Script startet den Dienst sofort, er crasht
ohne TUN in eine Restart-Schleife; danach kommt „start of the service was attempted too
often“. Deshalb Config **komplett** schreiben (die `PORT=`-Zeile gehört zwingend dazu —
ohne sie ist der übergebene `--port=` leer und der Dienst ungültig) und `reset-failed` nicht vergessen:

```bash
pct exec <CT-ID> -- bash -c 'curl -fsSL https://tailscale.com/install.sh | sh'
pct exec <CT-ID> -- bash -c 'printf "PORT=\"41641\"\nFLAGS=\"--tun=userspace-networking\"\n" > /etc/default/tailscaled'
pct exec <CT-ID> -- bash -c 'systemctl reset-failed tailscaled.service; systemctl enable --now tailscaled.service; systemctl is-active tailscaled.service'
```

### Schritt 2: Tailscale-Login

```bash
pct exec <CT-ID> -- tailscale up --hostname=connectchats --accept-dns=false
```

Der Befehl gibt einen Login-Link (`https://login.tailscale.com/a/…`) aus — im Browser öffnen,
mit dem eigenen Tailscale-Konto einloggen und das Gerät **connectchats** autorisieren.
(`--accept-dns=false` verhindert, dass MagicDNS die DNS-Auflösung im CT umschreibt.)
Läuft der Befehl im Hintergrund (`nohup … &`), bleibt der Link gültig, bis der Login durch ist.
Falls `tailscale serve` später über „MagicDNS not enabled“ meckert: in der Admin-Konsole
unter **DNS → MagicDNS** aktivieren.

### Schritt 3: HTTPS-Adresse freischalten

```bash
pct exec <CT-ID> -- tailscale serve --bg http://localhost:8080
pct exec <CT-ID> -- tailscale serve status   # zeigt https://connectchats.<tailnet>.ts.net
```

Handy und Laptop müssen mit demselben Tailscale-Konto eingeloggt sein (Tailscale-App),
damit sie die Adresse erreichen. Die Serve-Konfiguration bleibt im CT-State gespeichert
(`/var/lib/tailscale`) und überlebt Reboots; `tailscaled` ist per `systemctl enable` aktiv.

### Schritt 4: PUBLIC_URL auf die HTTPS-Adresse setzen

```bash
bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/ConnectChatServer/main/install/connectchats.sh)" --update --public-url https://connectchats.<tailnet>.ts.net
```

(Secrets bleiben dabei unverändert erhalten.) Danach zeigt das Dashboard die korrekte
MCP-Adresse. Wer die Adresse später wechselt, braucht für jede neue Adresse einen neuen Passkey.

### Schritt 5: Passkey je Gerät anlegen

Die erste Passkey-Erstellung fragt einmal nach dem `ACCESS_TOKEN` (Befehl im Abschnitt
„Secrets“ unten) — damit nicht jemand anders die Instanz kapert, der die URL zuerst findet.

- **iPhone/iPad (Safari) — der einfachste Weg:** Tailscale-App einloggen, HTTPS-Adresse in
  Safari öffnen, `ACCESS_TOKEN` eintragen, Face ID → Passkey landet in der iCloud Keychain
  (gilt für Apple-Geräte). Safari braucht iOS 16+.
- **Linux-Laptop:** Firefox an der HTTPS-Adresse verwenden — Firefox speichert den Passkey
  über den OS-Keyring, auch ohne Fingerabdruckleser/USB-Schlüssel. Brave/Chrome auf Linux
  bieten stattdessen „Telefon verwenden“ (QR-Code scannen, Android-Handy bestätigt) oder
  einen echten USB-Sicherheitsschlüssel; ohne eines davon hängt der Dialog bei
  „Sicherheitsschlüssel verwenden“ — dann abbrechen (Esc) und Firefox/Handy nehmen.
- **Weitere Geräte:** im Dashboard unter **Passkeys** zusätzlich hinzufügen (jeder Browser/
  jedes Gerät bekommt einen eigenen Passkey für dieselbe Adresse).

### Schritt 6: Chats verlinken + MCP verbinden

In der Web-UI WhatsApp (QR-Code), Telegram (API-ID/Hash von my.telegram.org, s. u.) und
Slack (App aus der UI, `xoxp-…`-Token) verlinken. MCP-Verbindung für lokale Agenten im LAN
direkt über die CT-IP (kein Passkey nötig):

```bash
claude mcp add --transport http connectchats http://<CT-IP>:8080/mcp \
  --header "Authorization: Bearer <ACCESS_TOKEN>"
```

Geräte im Tailnet können stattdessen auch `https://connectchats.<tailnet>.ts.net/mcp`
nutzen. Für Apps, die nur eine URL akzeptieren: `…/mcp/<ACCESS_TOKEN>` (privat halten!).
Wolken-KIs (ChatGPT-/Claude-Connector) bräuchten zusätzlich eine öffentliche HTTPS-Adresse
(Funnel/eigene Domain) — nicht empfohlen, solange es nicht nötig ist.

### Fallback: SSH-Tunnel (localhost)

Ohne Tailscale geht der Dashboard-Login auch per Tunnel vom PC (der CT-root selbst hat kein
Login-Passwort — der Tunnel läuft deshalb über den Proxmox-Host):

```bash
ssh -L 8080:<CT-IP>:8080 root@<Proxmox-Host-IP>   # Terminal offen lassen
```

Dann `http://localhost:8080` in einem **externen** Browser (Brave/Firefox — In-App-Panels
(z. B. ZCode) haben keinen Authenticator und zeigen immer „This browser cannot use passkeys“).
Der so erstellte Passkey gilt **nur** für `localhost`, nicht für die spätere HTTPS-Adresse.

### Fehlerbehebung

| Symptom | Ursache | Lösung |
|---|---|---|
| „This browser cannot use passkeys“ | UI per HTTP-LAN-IP geöffnet, In-App-Browser ohne Authenticator, oder Uralt-Browser | HTTPS-Adresse (Tailscale) in aktuellem externen Browser öffnen |
| Hängt bei „Sicherheitsschlüssel verwenden“ | Brave/Chrome-Linux ohne Fingerprint/FIDO-Key wartet auf USB-Key | Abbrechen (Esc) → Firefox (Keyring-Passkey) oder „Telefon verwenden“ (QR) |
| `tailscaled.service failed` direkt nach der Installation | Kein TUN im unprivilegierten CT + Restart-Limit | Schritt 1: `/etc/default/tailscaled` komplett (PORT **und** FLAGS) + `systemctl reset-failed` |
| `tailscale serve`: „MagicDNS not enabled“ | MagicDNS im Tailnet aus | Admin-Konsole → DNS → MagicDNS aktivieren |
| Passkey existiert, Login an neuer Adresse schlägt fehl | Passkeys sind an die exakte Adresse (Origin) gebunden | Zweiten Passkey für die neue Adresse anlegen (Dashboard → Passkeys) |
| CT-IP ändert sich nach Reboot | DHCP ohne Reservierung | DHCP-Reservierung für die CT-IP im Router setzen |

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

1. Einrichtung nach dem Abschnitt „Empfohlene Einrichtung“ oben: Tailscale-HTTPS-Adresse, `PUBLIC_URL` setzen, Passkey je Gerät anlegen (iPhone/Face ID + Laptop/Firefox)
2. In der Web-UI **WhatsApp** verlinken (QR-Code: WhatsApp → Einstellungen → Verknüpfte Geräte),
   **Telegram** (eigene API-ID/Hash von [my.telegram.org](https://my.telegram.org/apps), siehe
   unten) und **Slack** (App aus der UI erstellen, `xoxp-…`-Token einfügen)
3. KI-App per MCP verbinden — die UI zeigt den Endpunkt; per CLI z. B.:

   ```bash
   claude mcp add --transport http connectchats https://<deine-url>/mcp \
     --header "Authorization: Bearer <ACCESS_TOKEN>"
   ```

   Für Apps, die nur eine URL akzeptieren: `https://<deine-url>/mcp/<ACCESS_TOKEN>` (privat halten!)

4. DHCP-Reservierung für die CT-IP im Router setzen (sonst wandert die MCP-Adresse im LAN)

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
 liegen unverschlüsselt in der DB — wer die DB kopiert, kann ggf. als diese Konten auftreten. Datenbank wie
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
