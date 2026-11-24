# Kintura

Termine, Aufgaben, Listen und mehr für den ganzen Kreis.
Frontend: Flutter (`app/`), Backend: Go mit SQLite oder Postgres (`backend/`).

## Starten

Backend:

```powershell
cd backend
go run ./cmd/kintura
```

Ohne `SMTP_HOST` werden Mails samt Login-Code nur ins Server-Log geschrieben.

App:

```powershell
cd app
flutter run -d chrome
```

Die App spricht standardmäßig mit `http://localhost:8080`. Andere Adresse:
`flutter run --dart-define=APP_URL=http://192.168.1.10:8080`
(der Android-Emulator erreicht den PC über `http://10.0.2.2:8080`).

## Version

Die Version steht in der Datei `VERSION`. `make build` gibt sie an App und Backend
weiter, die Build-Nummer ist die Anzahl der Commits. Das Backend nennt seine Version
unter `GET /api/version`, ohne `make build` heißt sie dort `dev`.

### Updates der Apps

Jede Anfrage der App nennt ihre Version und Plattform (`X-App-Version: 0.0.13+7`, `X-App-Platform: android`).
Die älteste App, mit der das Backend noch funktioniert, steht als `minAppVersion` in
`backend/internal/server/appversion.go`. **Bricht eine Änderung ältere Apps** (eine Route fällt weg oder ändert sich
unverträglich), wird sie dort auf die Version des anstehenden Releases gesetzt. Ältere Apps bekommen dann auf jede Anfrage
`426` und zeigen die Seite „Update nötig“: im Web mit „Neu laden“, bei Android und Windows mit dem Download der neuen Version.
`GET /api/version` bleibt für sie erreichbar. Anfragen ohne Version, etwa von Apps vor dieser Prüfung, lässt das Backend durch.

Ohne Sperre zeigen die Apps einen Hinweis „Eine neue Version von Kintura ist da“: die Web-App, sobald der Server eine
andere Version hat, Android und Windows, sobald es auf GitHub ein neueres veröffentlichtes Release `v…` mit
APK bzw. `…-windows-setup.exe` gibt. Sie fragen dafür die GitHub-API öffentlich und höchstens alle 10 Minuten
(`--dart-define=RELEASES_REPO=owner/name` für einen Fork, Standard `kinturas/kintura`). Auf Android lädt „Installieren“ die APK
in der App herunter und öffnet den Installationsdialog von Android (Berechtigung `REQUEST_INSTALL_PACKAGES`, beim ersten
Mal fragt Android, ob Kintura Apps installieren darf). Auf Windows öffnet „Herunterladen“ den Installer im Browser.
Beides installiert über die alte Version, die Daten bleiben. Unter Profil, Über lässt sich mit „Nach Updates suchen“ auch von Hand prüfen.

## Docker

`make docker` baut das Image `kintura:<version>` mit Backend und Web-App. `make build-android` baut zum Testen nur die
Android-APK in Docker und legt sie als `builds/kintura-<version>-<build>.apk` ab, ohne lokales Android-SDK. Die APK spricht
mit der `APP_URL` aus der `.env`, sie muss also vom Handy aus erreichbar sein. `make build-windows` legt die Windows-App als Zip ebenfalls
in `builds` ab. Das läuft ohne Docker und nur unter Windows mit lokalem Flutter, weil Flutter Windows-Apps nur dort bauen kann.
`make build-windows-installer` legt dort zusätzlich einen Installer als einzelne Datei ab und braucht Inno Setup (`winget install JRSoftware.InnoSetup`).

```powershell
docker run -p 1316:8080 -v kintura-data:/data -e APP_URL=http://192.168.1.10:1316 kintura:1.0.0
```

Die Web-App liegt unter `/` und spricht mit demselben Server. Datenbank und Dateien liegen im Volume unter `/data`.

`make deploy-dev` baut dasselbe Image wie `make docker` und pusht es als `$DOCKER_HUB_URL:dev`.
`DOCKER_HUB_URL` steht in der `.env`, etwa `DOCKER_HUB_URL=meinname/kintura`; vorher einmal `docker login` ausführen.

## Deploy

Jeder Befehl setzt einen Tag und pusht ihn, den Rest erledigt GitHub Actions ([deploy.yml](.github/workflows/deploy.yml)).
Es muss auf `main` alles committet sein.

| Befehl | Tag | Ergebnis |
| --- | --- | --- |
| `make deploy` | `v1.2.3` | Ein GitHub-Release `v1.2.3` mit APK (`kintura-1.2.3.apk`) und Windows-Installer (`kintura-1.2.3-windows-setup.exe`), dazu das Image `ghcr.io/kinturas/kintura:1.2.3` und `:latest`; danach die Website |
| `make deploy-website` | `website-v1.2.3-5` | Nur die Website: Image `ghcr.io/kinturas/kintura-website:1.2.3-5` und `:latest` |

`make deploy` erhöht die Version in `VERSION`, standardmäßig die letzte Stelle, sonst etwa `make deploy BUMP=minor` oder `BUMP=major`.
Das Release entsteht als Entwurf, Web, Android und Windows bauen parallel und laden ihre Dateien hoch; erst wenn alle drei fertig sind,
wird es veröffentlicht. Entwürfe sehen weder die Apps noch die Website. Schlägt ein Build fehl, bleibt der Entwurf liegen, „Re-run failed jobs“
in GitHub Actions macht dort weiter.

Die Build-Nummer ist auf allen Plattformen die Zahl der Commits (`git rev-list --count HEAD`), die App meldet sich also etwa als `1.2.3+130`.
Sie steigt immer, das braucht Android, das kein Update mit kleinerer Nummer annimmt.
Android und Windows brauchen die Adresse des Backends als Repository-Variable `APP_URL` in GitHub, im Betrieb `https://app.kintura.de`.
Bis 0.0.16 gab es je Plattform ein eigenes Release (`web-v…`, `android-v…-7`, `windows-v…-7`); App und Website kennen beide Formen.

## Website

`website/` ist eine eigenständige statische Seite, unabhängig vom Backend. Die Anmelde-Links zeigen auf die Repository-Variable
`APP_URL`, lokal auf `APP_URL` aus der `.env`.

`make deploy-website` zählt eine eigene Build-Nummer hoch, GitHub baut die Seite dann als nginx-Image
(`website/Dockerfile`) und pusht es nach `ghcr.io/kinturas/kintura-website`. Nach jedem `make deploy` wird `:latest`
automatisch neu gebaut, damit die Download-Links stimmen; der Server muss das Image danach neu ziehen. Die Downloads stehen in
`website/public/releases.json`, die der Workflow vor dem Bauen aus den veröffentlichten GitHub-Releases neu schreibt. Die Datei im
Repository ist nur für lokale Builds und darf veralten.

Impressum und Datenschutz sind nicht im Image, sie kommen beim Start des Containers dazu (siehe unten). Ohne sie zeigt die Seite die
Beispieldaten aus dem Repository.

Lokal startet `docker compose --env-file ../.env up --build` im Ordner `website` die Seite auf Port 8088.

```powershell
make docker-website
docker run -p 8088:80 kintura-website
```

Impressum und Datenschutz stehen als Markdown in `website/content/impressum.md` und `website/content/datenschutz.md`, im Repository nur mit
Beispieldaten. `page.js` lädt sie beim Aufruf der Seite. Im Image liegen sie unter `/usr/share/nginx/html/content`, im Betrieb werden sie dort
mit den echten Dateien überdeckt, ohne neuen Build:

```powershell
docker run -p 8088:80 -v ${PWD}/content:/usr/share/nginx/html/content:ro kintura-website
```

Verstanden werden `#`-Überschriften, Absätze, Listen mit `- `, `**fett**`, `*kursiv*` und `[Links](https://…)`. Ein einfacher Zeilenumbruch bleibt
ein Zeilenumbruch, etwa in einer Anschrift.

Statt der Dateien geht auch der ganze Inhalt als Umgebungsvariable: `CONTENT_IMPRESSUM` und `CONTENT_DATENSCHUTZ`, allgemein
`CONTENT_<NAME>` für `content/<name>.md`. Beim Start des Containers schreibt `website/content-from-env.sh` sie in die Dateien; leere Variablen
zählen nicht. Mit einem schreibgeschützten Volume auf `content` zusammen bricht der Start ab. In Compose geht mehrzeilig mit `|`:

```yaml
environment:
  CONTENT_IMPRESSUM: |
    # Impressum

    ## Angaben gemäß § 5 DDG

    Max Mustermann
    Musterstraße 1
```

Die Download-Links setzt die Seite aus `REPO_URL` und den Einträgen in `releases.json` zusammen. Lokal steht `REPO_URL` in der `.env`, in GitHub gilt das
aktuelle Repository, solange keine Repository-Variable `REPO_URL` gesetzt ist.

## Android-Release-Schlüssel

`make android-key` erzeugt einmalig `app/android/app/release.keystore` und `app/android/key.properties` mit zufälligem Passwort.
Beide Dateien sind nicht im Git und müssen sicher gesichert werden: Ohne sie kann die installierte App nie wieder aktualisiert werden.

Für GitHub Actions gehören sie als Repository-Secrets hinterlegt. Diese Befehle legen den Inhalt in die Zwischenablage:

```powershell
# Secret ANDROID_KEYSTORE_BASE64
[Convert]::ToBase64String([IO.File]::ReadAllBytes("app/android/app/release.keystore")) | Set-Clipboard
# Secret ANDROID_KEY_PROPERTIES
Get-Content app/android/key.properties -Raw | Set-Clipboard
```

## Konfiguration des Backends

| Variable | Standard | Bedeutung |
| --- | --- | --- |
| `ADDR` | `:8080` | Adresse des HTTP-Servers |
| `DATA_DIR` | `data` | Ablage für die SQLite-Datenbank und lokale Dateien |
| `DB_DRIVER` | `sqlite` | Datenbank: `sqlite` oder `postgres` |
| `DATABASE_URL` | | Bei Postgres die Adresse, etwa `postgres://user:pass@host:5432/kintura` |
| `STORAGE_DRIVER` | `local` | Dateiablage: `local` (in `DATA_DIR/files`) oder `s3` |
| `S3_BUCKET` | | Bei S3 der Bucket, er muss schon existieren |
| `S3_CREATE_BUCKET` | `false` | `true` legt einen fehlenden Bucket an, etwa auf einem eigenen Dienst |
| `S3_ENDPOINT` | `https://s3.amazonaws.com` | Adresse des Dienstes, auch S3-kompatible wie MinIO oder RustFS |
| `S3_REGION` | | Region des Buckets |
| `S3_ACCESS_KEY`, `S3_SECRET_KEY` | | Zugangsdaten; ohne sie gilt die Rolle der Maschine (AWS IAM) |
| `S3_PREFIX` | | Ordner im Bucket, für mehrere Installationen in einem Bucket |
| `S3_PATH_STYLE` | `false` | `true` für Dienste ohne Bucket-Subdomains |
| `APP_URL` | `http://localhost:8080` | Basis für Links in Mails und Downloads |
| `CORS_ORIGIN` | `*` | Erlaubter Ursprung der Web-App |
| `WEBSITE_URL` | | Website mit den Downloads, etwa `https://kintura.de`; Android und Windows verweisen für Updates dorthin, falls GitHub nicht erreichbar ist |
| `SMTP_HOST`, `SMTP_PORT` | Port `587` | Mailserver (Port 465 nutzt direktes TLS) |
| `SMTP_USER`, `SMTP_PASS` | | Zugangsdaten |
| `SMTP_FROM` | `SMTP_USER` | Absenderadresse |
| `ADMIN_API_KEY` | | API-Token des Admin-Dashboards, mindestens 16 Zeichen |
| `DEFAULT_TIMEZONE` | `Europe/Berlin` | Vorgabe für die Zeitzone neuer Termine (IANA-Name) |
| `FCM_CREDENTIALS` | | Schlüssel eines Firebase-Dienstkontos für Push-Nachrichten an Android, als JSON oder Base64, siehe „Benachrichtigungen“ |
| `FCM_CREDENTIALS_FILE` | | Derselbe Schlüssel als Datei, wenn `FCM_CREDENTIALS` leer ist |

Ein Beispiel für den Betrieb mit Postgres liegt in `example/`: `.env.example` nach `.env` kopieren, anpassen und dort
`docker compose up -d` starten.

Für den Betrieb außerhalb des Heimnetzes gehört das Backend hinter einen
HTTPS-Reverse-Proxy. Zur Sicherung `DATA_DIR` kopieren, bei Postgres und S3 die jeweiligen Dienste sichern.

Dateien laufen immer durch das Backend, das auch die Rechte prüft. Der Bucket muss also nicht öffentlich sein und sollte es
auch nicht. Beim Start prüft das Backend den Zugriff auf Datenbank und Bucket und bricht bei einer falschen Einstellung ab.

Jede Datei liegt im Ordner ihres Kreises: `<Kreis-ID>/<Datei-ID>`, lokal also `DATA_DIR/files/<Kreis-ID>/<Datei-ID>`, im
Bucket unter `S3_PREFIX<Kreis-ID>/<Datei-ID>`. Ältere Dateien ohne Ordner findet das Backend nicht mehr; sie müssen in
den Ordner ihres Kreises verschoben werden (`family_id` und `id` der Tabelle `files`).

## Backend-Struktur

| Ordner | Inhalt |
| --- | --- |
| `backend/cmd/kintura` | Einstieg: liest die Umgebungsvariablen und startet den Server |
| `backend/internal/server` | HTTP-Routen und Fachlogik, das Admin-Dashboard in `admin/` |
| `backend/internal/database` | SQLite und Postgres, Migrationen in `migrations/` |
| `backend/internal/storage` | Dateiablage lokal und S3 |
| `backend/internal/mail` | Versand per SMTP oder ins Log |

## Datenbank und Migrationen

Das Schema entsteht und wächst über [goose](https://github.com/pressly/goose): Beim Start wendet das Backend an, was noch fehlt, und
merkt sich den Stand in `goose_db_version`. Für eine Änderung kommt eine neue, fortlaufend nummerierte Datei dazu, und zwar in beiden
Ordnern `migrations/sqlite` und `migrations/postgres`. Bestehende Dateien bleiben unverändert. Eine Datenbank aus der Zeit vor den
Migrationen wird beim Start abgelehnt, dafür `DATA_DIR` löschen oder die Datenbank neu anlegen.

Abfragen stehen nur einmal im Code, in SQL, das beide Datenbanken verstehen: Parameter als `?` oder `?1`, `ON CONFLICT` statt
`INSERT OR REPLACE`, `LOWER(name)` statt `COLLATE NOCASE`. Schalter sind in beiden Schemas ganze Zahlen. Daten von SQLite nach Postgres
zu übernehmen ist nicht vorgesehen.

## Admin-Dashboard

Das Backend liefert unter `/admin` ein Dashboard mit allen Kreisen, allen Mitgliedern, den Seiten und einem Fehler-Log aus.

Unter **Seiten** stehen Impressum und Datenschutzerklärung der App als Markdown. Sie liegen in der Tabelle `pages` und werden beim ersten
Start mit Beispieldaten aus `backend/internal/server/pages/*.md` angelegt; solange eine Seite noch den Beispieltext enthält, warnt das
Backend beim Start. Die App liest sie ohne Anmeldung über `GET /api/pages/{slug}`. Eine weitere Seite braucht einen Eintrag in
`defaultPages` (`pages.go`), eine Vorlage in `pages/` und einen Link in der App.
Zugang hat nur, wer das Flag `is_sysadmin` trägt. Das bekommt automatisch das erste Konto im System; bei bestehenden
Datenbanken das älteste.

- **Anmeldung per Mail:** wie in der App mit Code oder Link. Beim ersten Mal fragt das Dashboard einmalig nach dem Token
  aus `ADMIN_API_KEY`. Das Konto selbst wird in der App registriert.
- **Anmeldung per Token:** `/login/token` muss von Hand aufgerufen werden und ist nirgends verlinkt. Die Maske fragt nur
  den Token ab und meldet als `admin@kintura` an. Dieses Konto legt das Backend selbst an, per Mail ist es nicht
  erreichbar. Die Sitzung gilt 12 Stunden. Nach 10 Fehlversuchen in 15 Minuten ist der Token für alle gesperrt, bis das
  Zeitfenster abgelaufen ist.

Das Log enthält Serverfehler (5xx), fehlgeschlagene Mails und falsche Tokens mit Datum, Benutzer, Kreis, Endpunkt und
Meldung, aber keine Eingaben der Benutzer wie Anfrageinhalte oder Tokens. Einträge bleiben 90 Tage, höchstens die
letzten 10.000.

## Anmeldung

1. Die App schickt die E-Mail-Adresse an `POST /api/auth/request`; die Mail enthält Code und Link.
2. Mit dem Code bestätigt `POST /api/auth/verify`. Der Link öffnet eine Bestätigungsseite im Browser,
   währenddessen fragt die App `POST /api/auth/poll` ab. So funktioniert der Link auf allen Plattformen,
   auch wenn die Mail auf einem anderen Gerät geöffnet wird.
3. Bekannte Benutzer erhalten eine Sitzung. Neue Benutzer registrieren sich über `POST /api/auth/register`,
   dabei entsteht ihr Kreis mit ihnen als Admin. Eingeladene treten dem einladenden Kreis bei.

## Kreise

Jeder Kreis hat einen Typ, der seine Bezeichnung in App und Mails bestimmt: `family` (Familie, Standard), `friends`
(Freundeskreis), `relatives` (Verwandtschaft) oder `workgroup` (Arbeitsgruppe). „Kreis“ erscheint nur dort, wo noch kein
einzelner Kreis gemeint ist, etwa bei „Neuer Kreis“. Admins können den Typ in den Einstellungen ändern.

Mitglieder haben eine Rolle und unabhängig davon ein Admin-Flag. Nur das Flag berechtigt zur Verwaltung des Kreises. Wer
einen Kreis anlegt, wird `manager` und Admin. Admins können sich das Flag nicht selbst entziehen. Die Bezeichnung einer
Person ergibt sich allein aus Rolle und Typ und wird nicht gespeichert.

Eine Einladung lässt sich auf zwei Wegen annehmen: Die Person meldet sich mit der eingeladenen Adresse an, oder sie gibt den Code
aus der Einladungsmail an einen Admin weiter, der ihn unter „Code eingeben“ einträgt. Hat die Adresse noch kein Konto, fragt die App
dabei den Namen ab und legt es an; die Person bekommt in jedem Fall eine Mail, dass sie aufgenommen wurde. Der Code gilt 7 Tage und
für 5 Versuche, nur für diesen Kreis. „Erneut senden“ verschickt eine neue Mail mit neuem Code, der den alten ablöst. Pro Kreis und
Adresse gehen in 24 Stunden höchstens 5 Einladungsmails hinaus, auch wenn die Einladung dazwischen zurückgezogen wird.

Neben „Mitglied einladen“ legen Admins mit „Benutzer hinzufügen“ jemanden ohne E-Mail-Adresse an, etwa ein kleines Kind. So
ein Benutzer erscheint wie jedes Mitglied, bekommt aber keine Mails und kann kein Admin sein. Beim Bearbeiten stehen unter „Verwaltung“
drei Punkte, die nur für solche Benutzer erscheinen: „E-Mail hinzufügen“ schickt einen Code an die Adresse und ordnet sie mit diesem
Code zu. Ist die Adresse neu, wird daraus ein normales Konto. Hat sie schon ein Konto in einem anderen Kreis, übernimmt dieses das
Mitglied samt allem, was dazugehört. Nur im selben Kreis darf sie nicht schon vergeben sein. „Profil bearbeiten“ öffnet dieselbe Seite
wie das eigene Profil. „Anmeldecode erstellen“ zeigt einmalig einen Code, mit dem sich die Person auf der Anmeldeseite unter
„Alternative Anmeldung“ anmeldet (`POST /api/auth/code`). Er gilt einmal und höchstens 7 Tage, ein neuer Code löst den alten ab, und
gespeichert wird nur sein Hash. Nach dem Abmelden oder Ablauf der Sitzung braucht die Person einen neuen Code. Angemeldet kann sie
keinen Kreis anlegen, den Kreis nicht selbst verlassen und weder Adresse noch Mitteilungen einstellen. Anders als bei allen anderen
löscht das Entfernen so einen Benutzer endgültig samt seiner Daten, denn ohne Adresse könnte ihn niemand zurückholen; gemeinsame
Termine und Listen bleiben.

Den Kreis verlässt man über „Profil bearbeiten“, ganz unten. Konten werden dabei nie gelöscht.

- **Nur verlassen** und auch das Entfernen durch einen Admin deaktiviert nur die Mitgliedschaft. Nach einer neuen Einladung sind
  Profil, Termine und alles andere wieder da; Rolle und Admin-Flag bestimmt die Einladung.
  Admins sehen solche Personen weiter in der Mitgliederliste, als „Gelöscht“ markiert, und können sie von dort wieder einladen
  oder endgültig löschen. Letzteres entfernt dasselbe wie die nächste Option; das Konto bleibt für andere Kreise bestehen.
- **Verlassen und alle Daten löschen** löscht endgültig Profil, Nachrichten und Direktnachrichten, Kommentare, hochgeladene Dateien, die eigenen
  Kalender-Einstellungen und Termine, die nur die Person selbst sah. Gemeinsame Termine und Listen bleiben für die anderen, ohne
  Namen. Private Termine anderer werden dadurch nie öffentlich.
- **Letzter Admin mit weiteren Mitgliedern:** kann nicht verlassen und muss zuerst jemand anderen zum Admin machen. Auch wer den
  Kreis verlassen hat und noch als „Gelöscht“ in der Liste steht, muss vorher endgültig gelöscht sein.
- **Letztes Mitglied:** bekommt den Hinweis, dass danach niemand mehr Zugang hat. Bei „Nur verlassen“ bleibt der Kreis bestehen und
  ist höchstens über den Support wieder erreichbar, offene Einladungen entfallen. Mit „alle Daten löschen“ wird der ganze Kreis gelöscht.

| Rolle | Familie | Andere Typen |
| --- | --- | --- |
| `manager` | Eltern | Manager |
| `user` | Erwachsenes Kind | User |
| `restrict_user` | Kind | Restricted |
| `guest` | kommt später mit dem Kiosk-Modus | kommt später mit dem Kiosk-Modus |

Das Profil gilt pro Kreis. Unter „Profil bearbeiten“ stehen Name, Familienrolle, E-Mail-Adresse, Geburtstag, Profilfarbe und
beliebig viele weitere Felder (Telefon, E-Mail, Handy, Telefon Arbeit, Sonstige, Adresse). Ein neuer Kreis startet mit Name und
Geburtstag des Kontos. Die anderen im Kreis sehen davon den Namen und die Farbe, im Geburtstagskalender auch den Geburtstag; die
übrigen Angaben liest bisher nur das Mitglied selbst. Die Anmelde-Adresse bleibt davon unberührt, ein Button fügt sie aber ins
Feld E-Mail-Adresse ein.

Darunter stehen im Profil die Einstellungen für alle Kreise:

- **E-Mail-Adresse:** die Anmelde-Adresse. Geändert wird sie erst mit einem Code, der an die neue Adresse geht; sie darf noch
  nicht vergeben sein. Die alte Adresse bekommt danach einen Hinweis.
- **Mitteilungen erhalten:** Ausgeschaltet gehen keine Erinnerungen mehr per Mail raus. Anmeldecodes kommen weiter an.
- **Dunkelmodus automatisch:** folgt dem Gerät. Ausgeschaltet entscheidet ein eigener Schalter. Das gilt pro Gerät und bleibt
  auch nach dem Abmelden.
- **Feedback:** schickt einen Text samt Name und Adresse per Mail an alle Sysadmins.
- **Über:** Version, Copyright und Datenschutzerklärung.
- **Benachrichtigungen verwalten, Hilfe und Sprache** kommen später.

Die Einstellungen haben die Reiter Mitglieder, den Kreis selbst, Kategorien und Farben. Ändern können dort nur Admins.

- **Farben:** die festen Stammfarben und die eigenen Farben des Kreises, jeweils nach Farbton geordnet. Eigene Farben
  haben Text und Farbwert. Beim Ändern ziehen alle mit, die sie nutzen; löschen lassen sie sich nur ungenutzt.
- **Mitglieder:** Mitglieder einladen und ihnen Rolle, Profilfarbe aus der Tabelle oder keine und das Recht zuweisen, die
  Farbe selbst im Profil zu ändern (Vorgabe: ja); für Admins selbst gilt diese Sperre nicht. Die Farbe gilt pro Kreis.
- **Kategorien:** anlegen, ändern, entfernen und sortieren, jeweils mit oder ohne Farbe. Neue Kreise starten mit
  „Allgemein“ und „Wichtig“. Termine ohne Kategorie oder mit einer Kategorie ohne Farbe zeigen die Farbe ihres
  Kalenders. Kategorien, die Termine verwenden, lassen sich nicht löschen.

## Kalender

Oben rechts wählt man die Ansicht (Tagebuch, Tag, 3 Tage, Woche, Monat) und öffnet die Kalenderverwaltung, die von rechts
hereingleitet. Dort gilt alles pro Benutzer und Kreis, nur die Kalenderbereinigung gilt für den ganzen Kreis.

Der Titel nennt Monat und Jahr und öffnet die Auswahl eines Tages. Im Tagebuch und in der Monatsansicht laufen die Wochen
frei durch, der Monat in der Mitte ist der aktuelle. In Tag, 3 Tage und Woche bewegt Scrollen die Stunden, dort bleiben Pfeile.

Das Tagebuch zeigt unter dem Monat eine fortlaufende Liste, die beim gewählten Tag beginnt. Weil Serien ohne Ende unendlich
viele Termine haben, lädt die App jeweils 6 Monate und beim Scrollen die nächsten. Nach zwei leeren Blöcken hört sie auf und
bietet „Weiter suchen“ an. Die Uhrzeit steht links neben dem farbigen Termin, nicht auf der Farbe.

Die Farbe eines Termins kommt von seiner Kategorie, falls sie eine hat. Sonst nimmt ein Termin mit genau einem Teilnehmer
dessen Farbe in diesem Kreis, und alles Übrige die Farbe des Kalenders.

Die Fußleiste hat „Heute“, „Hinzufügen“ und „Mitgliederfilter“. Der Filter zeigt aus dem Standardkalender nur Termine, bei
denen die gewählten Mitglieder Teilnehmer sind, Termine für alle bleiben. Wer sie angelegt hat, zählt dabei nicht. Alle
anderen Kalender blendet er aus. Er gilt, solange der Kalender offen ist.

Die Rolle Manager (in Familien Eltern) hat dort ganz oben zusätzlich „Alle Einträge anzeigen“, solange der Kalender offen
ist. Das blendet die Auswahl der Mitglieder aus und zeigt alle Termine des Kreises, auch solche nur für Teilnehmer und
Ersteller. Manager können diese Termine samt Anhängen öffnen und bearbeiten. Ohne den Schalter listet der Kalender auch für
sie und für Admins nur, was für jeden sichtbar ist oder wo sie Teilnehmer oder Ersteller sind.

- **Kalender:** der Standardkalender des Kreises, die Standardkalender anderer Kreise des Benutzers (nur lesend und nur mit
  dem, was er dort sehen darf), geplante Aufgaben, Schulferien, Feiertage pro Land, Geburtstage aus Profilen und besonderen
  Tagen, die übrigen besonderen Tage und Kalender per URL. Jeder hat eine Farbe aus der Farbtabelle des Kreises, Stammfarben oder
  eigene. Eine eigene Farbe, die ein Kalender des Kreises nutzt, lässt sich nicht löschen; hat sie nur jemand für einen eigenen
  Kalender gewählt, geht der beim Löschen zurück auf seine Standardfarbe. Die Farbe einer Kategorie geht vor.
  Die Farben von Standardkalender, geplanten Aufgaben, Schulferien, Feiertagen, Geburtstagen und besonderen Tagen gelten für alle
  im Kreis und nur die Rolle Manager ändert sie; das prüft das Backend. Die Farbe anderer Kreise und von Kalendern per URL wählt
  jeder selbst. Persönlich bleiben auch, welche Kalender jemand einblendet, die Bundesländer der Schulferien und die Länder der Feiertage.
  Wer noch nichts gewählt hat, startet in jedem Kreis mit Deutschland und Baden-Württemberg; alles abzuwählen bleibt bestehen.
  Feiertage sind ein einziger Kalender für alle gewählten Länder, der auch ohne gewähltes Land stehen bleibt, samt Farbe und Link. Die
  Länder wählt man auf seiner Seite. Bei mehreren Ländern nennen die Einträge ihr Land im Titel.
- **Ferien und Feiertage:** kommen von der öffentlichen OpenHolidays-API und werden 7 Tage zwischengespeichert. Fällt der
  Dienst aus, bleiben die alten Daten. Regionale Feiertage nennen ihre Region im Titel, etwa „Buß- und Bettag (Sachsen)“; ab 4 Regionen steht dort nur die Anzahl und die Liste in der Beschreibung. Schulferien tragen ihr Bundesland im Titel.
- **Kalender per URL:** Das Backend lädt die Adresse (auch `webcal://`) beim Anzeigen höchstens alle 30 Minuten, in den
  Optionen des Kalenders auch sofort. Adressen im eigenen Netz des Servers werden abgelehnt. Wiederholungen, die der Kalender nicht abbilden kann, zeigen nur ihren ersten Termin.
- **Freigabe-Link:** Standardkalender, Aufgaben, Geburtstage, besondere Tage, Schulferien und Feiertage lassen sich als ICS abonnieren.
  Wer den Link hat, sieht ohne Anmeldung, was der Ersteller sehen darf; Ferien und Feiertage nach dessen aktueller Auswahl, von
  letztem Jahr bis Ende nächsten Jahres. Der Link endet, wenn er gelöscht wird oder der Ersteller den Kreis verlässt. Die Rolle `restrict_user` (in Familien Kind) kann nur Schulferien und Feiertage freigeben, die App
  blendet die Freigabe sonst aus. Wer diese Rolle bekommt, verliert seine übrigen Links in diesem Kreis endgültig.
- **Rolle Kind:** Unter „Meine Kalender“ schaltet `restrict_user` Kalender nur an und aus. Die Seiten der einzelnen Kalender öffnen sich
  nicht, außer bei den Schulferien für die Bundesländer und den Feiertagen für die Länder, jeweils auch mit der Freigabe. Farben ändern und Kalender per URL hinzufügen lehnt auch das Backend ab.
- **Kalenderbereinigung:** Einzelne Termine, die länger als der eingestellte Zeitraum zurückliegen (Standard 1 Jahr),
  löscht das Backend endgültig samt Anhängen. Serien bleiben. Die Bereinigung läuft automatisch (stündlich), manuell
  (nur über „Jetzt bereinigen“) oder ist aus. Einstellen und von Hand starten können sie nur Admins.

Ein Tipp auf einen Eintrag öffnet immer die Seite „Termin“. Beim Standardkalender zeigt sie Zeit, Teilnehmer, Kalender,
Erinnerung, Ersteller und die letzte Änderung, darunter die Kommentare. Das Feld für einen neuen steht fest unten, am PC schickt Umschalt + Enter ihn ab. Oben rechts gibt es „Bearbeiten“ und
ein Menü mit „Duplikat“ (fragt nach dem Tag und öffnet das Formular wie beim Anlegen, erst „Speichern“ legt den Eintrag an),
„In mehrere Termine kopieren“ (bis zu 10 Tage, gleiche Uhrzeit, Serien werden zu einzelnen Terminen),
„In anderen Kreis kopieren“, „Teilen“ (als ICS-Datei, Serien komplett) und „Löschen“. Kopien gehören dem, der sie anlegt,
Anhänge und Kommentare bleiben beim Original. Im anderen Kreis bleiben nur die Teilnehmer, die dort Mitglied sind; ist
niemand übrig, nimmt die Kopie den Kopierenden und vergibt keine Kategorie. Andere Kalender zeigen auf dieser Seite nur
Zeit, Kalender, Ort und Beschreibung. Ihr Menü hat „Duplikat“, das wie oben einen einzelnen Termin im Standardkalender anlegt, und
„Teilen“ für diesen einen Termin. Das Duplikat gilt für alle, außer das Original war nur für Teilnehmer und Ersteller sichtbar:
Dann bleibt es privat bei dem, der es anlegt.

Termine werden auf einer eigenen Seite bearbeitet. Ändern, löschen und Anhänge verwalten darf nur, wer den Termin angelegt hat, und
die Rolle Manager (in Familien Eltern); das prüft das Backend. Termine ohne Ersteller, etwa weil er gelöscht wurde, bleiben den
Managern. Kommentieren, kopieren und teilen kann jeder, der den Termin sieht. Wer mit Änderungen zurückgeht, wird gefragt, ob sie verworfen werden sollen oder es weitergeht. Die Kopfzeile zeigt beim
Anlegen und Bearbeiten sofort die Farbe, die der Termin mit der aktuellen Auswahl bekommt.

- **Zeitzone:** Beginn und Ende gelten in der Zeitzone des Termins, angezeigt werden sie in der des Geräts. Die Vorgabe
  kommt aus `DEFAULT_TIMEZONE`. Zonen mit Sommerzeit behalten ihre Uhrzeit, ein Termin um 10:00 bleibt also um 10:00.
- **Teilnehmer und Sichtbarkeit:** Vorgabe sind alle Mitglieder, auch künftige. Bei „Dich und Teilnehmer“ (beim Bearbeiten „Teilnehmer und Ersteller“) sehen
  nur sie und wer den Termin angelegt hat ihn und seine Anhänge; das prüft das Backend.
- **Ersteller:** Steht für alle unter „Sichtbar für“, auch beim Anlegen. Nur Manager können ihn antippen und auf einer
  eigenen Seite ein anderes Mitglied oder sich selbst wählen; das gilt mit „Speichern“. Danach sieht der bisherige Ersteller einen
  Termin nur für Teilnehmer und Ersteller nicht mehr, wenn er nicht Teilnehmer und nicht Manager ist.
- **Wiederholung:** Eine Serie ist ein Eintrag, den das Backend beim Abruf in einzelne Termine auflöst. Änderungen gelten
  immer für die ganze Serie. Einen Tag, den ein Monat nicht hat, ersetzt sein letzter Tag.
- **Erinnerung:** Neue Termine starten ohne. Das Backend prüft jede Minute und schickt den Teilnehmern eine Mail. War es länger als 10 Minuten
  aus, entfallen verpasste Erinnerungen.
- **Ort:** Die Adresssuche startet nach einer kurzen Tipp-Pause ab 3 Zeichen und läuft über das Backend zum öffentlichen
  Dienst Photon von Komoot, der OpenStreetMap-Daten nutzt; der Suchbegriff geht also an diesen Dienst. Freitext geht auch.
  Der Knopf „In Google Maps öffnen“ braucht keinen API-Schlüssel.
- **Karte:** Ein Ort aus der Suche speichert seine Koordinaten und zeigt einen festen Kartenausschnitt. Die Kacheln lädt
  die App direkt von OpenStreetMap, dieser Dienst sieht also die IP-Adresse des Geräts und den Kartenausschnitt.
- **Anhänge:** Sie liegen wie andere Dateien in der Dateiablage, erscheinen aber nicht unter Dokumenten und sind nur über
  ihren Termin erreichbar.

## Einkaufen

Die Kachel „Einkaufen“ öffnet direkt die zuletzt geöffnete Liste (`GET/PUT …/shopping/last`, je Person und Kreis).
Gibt es keine oder sieht man sie nicht mehr, kommen die Einkaufslisten, die man sehen darf, mit einem Knopf für eine
neue am Ende. In einer Liste führt oben rechts das Listen-Symbol zu allen Listen, links daneben der Stift zum Bearbeiten
(für Ersteller, Manager und Admins). „Zurück“ aus einer Liste geht aufs Dashboard, aus allen Listen in die Liste, aus der
man kam (aufs Dashboard nur, wenn man noch keine gewählt hat). Aus dem Kalender und aus Aktuelles öffnet sich dieselbe
Seite mit der Liste; „Zurück“ führt dann dorthin zurück. Unter „Listen“ gibt es nur noch Aufgabenlisten; das Backend
nimmt dort keine neuen Einkaufslisten mehr an.

- **Kategorie und Fälligkeit:** optional, die Kategorien sind die des Kalenders (eine benutzte Kategorie lässt sich
  nicht löschen). Eine Liste mit Datum steht im Kalender „Geplante Aufgaben“ als ganztägiger Eintrag „Einkaufen: Name“
  in der Farbe der Kategorie, mit der Zahl der offenen Artikel, auch im Kalender-Abo. Sichtbar nur für wen die Liste
  sichtbar ist.

- **Liste:** Name, Farbe aus der Farbtabelle des Kreises, „Betrifft“ (alle oder einzelne Mitglieder) und „Sichtbar für“.
  Vorgabe ist „Zugeteilte und Ersteller“: nur sie sehen die Liste. „Jeden (lesend)“ zeigt sie allen im Kreis, die
  anderen können sie aber nur ansehen (`can_write` false, Schreibzugriffe 403). Artikel hinzufügen, abhaken, Notizen
  und Fotos dürfen die Betroffenen, der Ersteller, Manager und Admins; die Liste selbst ändern und löschen nur
  Ersteller, Manager und Admins.
- **Artikel:** Der Katalog mit Kategorien und Symbolen steht in der App (`app/lib/shopping/shopping_catalog.dart`), die
  Strich-Symbole in `shopping_icons.dart` als SVG-Pfade auf 24 × 24. Das Backend kennt Artikel nur beim Namen. In
  `shopping_articles` stehen die eigenen Artikel eines Kreises (`custom = 1`) und geänderte Symbole oder Kategorien von
  Katalogartikeln. Ohne Symbol zeigt die App den Anfangsbuchstaben.
- **Suche:** „Ich möchte einkaufen …“ findet den Text überall im Namen, Treffer am Anfang zuerst. Gibt es den Namen noch nicht,
  steht er als eigener Artikel am Ende; ein Tipp legt ihn unter „Eigene Artikel“ an, mit großem Anfangsbuchstaben. Umbenennen
  gibt es nicht, eigene Artikel lassen sich löschen.
- **Kacheln:** grau, wenn der Artikel auf der Liste steht, hellgrün zum Hinzufügen; auf jeder Liste gleich. Die Farbe der
  Liste zeigt nur der Streifen unter der Titelleiste.
- **Abhaken:** Ein Tipp auf einen Artikel der Liste hakt ihn ab. Er bleibt mit Menge, Beschreibung und Fotos als „Zuletzt
  verwendet“ an der Liste und kommt mit einem Tipp zurück. Abgehakt wird beim Namen
  (`POST …/shopping/lists/{id}/items/check`), das ändert nur `done`.
- **Ohne Internet:** Beim Öffnen von „Einkaufen“ lädt die App alle Listen samt Artikeln und den Katalog auf das Gerät,
  auch die nie geöffneten. Abhaken, wieder auf die Liste setzen, Artikel aus dem Katalog hinzufügen und eigene Artikel
  anlegen gehen offline (ein neuer eigener Artikel wird beim Senden zuerst angelegt; gibt es ihn dann schon, gilt er):
  Die Änderung gilt sofort auf dem Gerät, bleibt auch nach dem Schließen der App gespeichert
  (`app/lib/shopping/shopping_outbox.dart`) und geht der Reihe nach an den Server, sobald er wieder antwortet. Je Artikel
  wartet nur die letzte Änderung; sie gilt, auch wenn andere den Artikel inzwischen geändert haben. Lehnt der Server
  eine ab, etwa weil die Liste gelöscht wurde, fällt sie weg. Die Liste zeigt, wie viele Änderungen noch warten. Listen
  anlegen oder ändern, Fotos und die Seite eines Artikels (Symbol, Menge, Beschreibung) brauchen weiter eine Verbindung.
- **Langes Drücken:** öffnet die Seite des Artikels mit einem Feld für Menge und Beschreibung (gespeichert in `amount`,
  `note` bleibt leer), Dringlichkeit (dringend, Angebot, wenn’s passt), Kategorie, Fotos und der Liste, auf der er steht.
  Das Symbol lässt sich nur bei eigenen Artikeln ändern, auf einer eigenen Seite mit Suche über die Namen aller Artikel, die
  das Symbol verwenden. Wer mit ungespeicherten Änderungen zurückgeht, wird gefragt. Beim Verschieben in eine Liste, die den
  Artikel schon hat, übernimmt diese die Angaben.
- **Fotos:** höchstens 6 pro Artikel, die App verkleinert sie auf 1280 Pixel. Sie liegen in der Datenbank
  (`shopping_item_photos`), nicht in der Dateiablage.
- **Aktualisieren:** Änderungen anderer kommen per Live-Verbindung sofort an (siehe unten). Ohne Verbindung lädt die
  offene Liste alle 30 Sekunden neu, außerdem mit Herunterziehen.

## Aktuelles

Die erste Kachel zeigt, was ansteht und was passiert ist, mit der Zahl der ungelesenen Einträge.

- **Was steht an:** die Termine der nächsten 7 Tage, an denen man teilnimmt (`GET …/activities/upcoming`, höchstens 10,
  Serien mit jedem Vorkommen).
- **Was ist passiert:** je Empfänger eine Zeile in `activities`. Gespeichert wird nur, was passiert ist (`kind`), wer
  (`actor_id`) und der Name des Termins oder der Liste; den Satz baut die App. Arten: zu einem Termin hinzugefügt,
  herausgenommen, Termin geändert (Titel, Zeit, Ort, Beschreibung oder Wiederholung) oder gelöscht, Termin für alle;
  zu einer Einkaufsliste hinzugefügt, Liste für alle, Liste zum Ansehen freigegeben (lesend), Liste gelöscht; Artikel
  auf eine Liste gesetzt. Wer etwas tut,
  bekommt keinen Eintrag dazu.
- **Wen es betrifft:** bei Terminen die Beteiligten (alle bei „für alle“), bei Einkaufslisten die Zugeteilten und wer
  sie angelegt hat (alle bei „für alle“).
- **Zusammenfassen:** Artikel derselben Person auf derselben Liste werden innerhalb von 2 Stunden ein Eintrag („Ben hat
  5 Artikel auf „Wocheneinkauf“ gesetzt: …“). Mehrere Änderungen an einem Termin in dieser Zeit ersetzen sich.
- **Seiten:** 20 Einträge je Seite, „Ältere anzeigen“ lädt die nächsten (`?before=` mit dem Zeiger aus `next`).
  Zeitstempel in Mikrosekunden, damit die Reihenfolge auch innerhalb einer Sekunde feststeht.
- **Gelesen:** Öffnen der Seite setzt `activity_seen`; die Kachel zählt, was danach kam. Nach 90 Tagen räumt der
  stündliche Aufräumlauf alte Einträge weg.


## Nachrichten

Die Kachel steht gleich nach Aktuelles und zählt die ungelesenen Nachrichten. Es gibt zwei Arten von Chats, beide gehören
zu einem Kreis ([chats.go](backend/internal/server/chats.go), [messages_screen.dart](app/lib/screens/messages_screen.dart)):

- **Direktnachrichten** zwischen zwei Mitgliedern. Für zwei gibt es nur einen; wer ihn noch einmal anlegt, landet im
  bestehenden. Sie haben keine Einstellungen und lassen sich nicht löschen, nur archivieren.
- **Gruppen** wie Einkaufslisten: Titel, Farbe, Kategorie des Kalenders, „Betrifft“ (Alle oder einzelne Personen, wer sie
  anlegt, gehört immer dazu) und „Sichtbar für“: nur die Betroffenen oder „Jeden (lesend)“, dann lesen alle im Kreis mit,
  schreiben aber nicht. Ändern und löschen dürfen sie wer sie angelegt hat, Manager und Admins.

Die Liste zeigt den Chat mit der neuesten Nachricht zuerst. Oben rechts der Filter „Nur <Kreis>“ (Standard) oder „Alle Kreise“,
dann tragen die Chats ihren Kreis als Label; mit nur einem Kreis gibt es den Filter nicht. Darunter die Suche über alle Nachrichten
und Dateinamen der gezeigten Kreise (`GET /api/chats/search`, ab zwei Zeichen), die Filter Alle, Ungelesen und Gruppen und
„Archiviert“. Archivieren gilt nur für einen selbst; eine neue Nachricht holt den Chat für die Betroffenen zurück.

In einem Chat gehen Emojis (`emoji_picker_flutter`), Bilder (verkleinert auf 1600 Pixel) und Dokumente bis 25 MB, jede Datei als
eigene Nachricht. Anhänge liegen in `files` mit `chat_message_id` und erscheinen nicht unter Dokumente. Eigene Nachrichten lassen
sich löschen; an ihrer Stelle steht dann „Nachricht gelöscht“. Gelesen gilt ein Chat, sobald man ihn öffnet.

Nachrichten sind keine Einträge von Aktuelles. Sie kommen als Benachrichtigung, siehe unten. Wer einen Kreis mit „alle Daten löschen“
verlässt, nimmt seine Direktnachrichten mit, auch die Antworten darin; seine Nachrichten in Gruppen werden gelöscht, und eine Gruppe,
die danach niemanden mehr betrifft und nur für die Betroffenen sichtbar war, ebenso.

## Benachrichtigungen

Neues aus „Was ist passiert“ und neue Nachrichten kommen als Benachrichtigung, aus allen Kreisen. Sie sind auf jedem Gerät
standardmäßig an: Nach dem ersten Anmelden schaltet die App sie ein, das System fragt dabei einmal um Erlaubnis (Android ab 13).
Im Browser geht das nur nach einem Klick, deshalb bietet das Dashboard dort „Einschalten“ und „Nicht jetzt“ an. Abschalten lässt
es sich je Gerät im Profil („Benachrichtigungen auf diesem Gerät“); wer ablehnt oder abschaltet, wird nicht wieder gefragt. Eine Nachricht
kommt nur zu den Betroffenen des Chats, nie zu dem, der sie geschrieben hat, und nicht, wenn man sie schon gelesen hat. Antippen
öffnet den Chat, bei Aktuelles die Seite Aktuelles.

- **Solange die App läuft** (Web, Windows): Die App hört über die Live-Verbindung von Änderungen, holt die neuesten
  Einträge und zeigt, was andere getan haben, wenn sie nicht im Vordergrund ist.
- **Android über Firebase Cloud Messaging**, auch bei geschlossener App: Der Server schickt jeden neuen Eintrag als
  Push-Nachricht; die App zeigt dann keine eigenen. Ein Eintrag, der wächst (mehr Artikel), ersetzt die Nachricht davor.
  Das Gerät meldet sich mit `PUT /api/me/push-device` an (je Anmeldung eines, beim Abmelden weg) und mit
  `DELETE /api/me/push-device` ab. Geschickt wird nur, was höchstens eine Stunde alt ist.

Einrichten:

1. In der [Firebase-Konsole](https://console.firebase.google.com) ein Projekt anlegen und eine Android-App mit dem
   Paketnamen `de.kintura.app` hinzufügen.
2. Die `google-services.json` nach `app/android/app/` legen. Ohne sie baut die App wie bisher, ohne Push. Sie ist nicht
   im Git und nicht im Docker-Kontext; `make build-android` reicht sie als Build-Secret durch, wenn sie da ist. Für
   GitHub Actions gehört ihr Inhalt in das Repository-Secret `GOOGLE_SERVICES_JSON`
   (`Get-Content app/android/app/google-services.json -Raw | Set-Clipboard`); fehlt es, kommt die APK ohne Push.
3. Unter Projekteinstellungen → Dienstkonten einen privaten Schlüssel erzeugen. Er ist geheim und gehört weder ins
   Repository noch zu GitHub: Das Docker-Image ist öffentlich, und GitHub startet den Server nicht. Er kommt dorthin,
   wo der Server läuft, am einfachsten als eine Zeile in dessen `.env`: `FCM_CREDENTIALS=` mit der Ausgabe von
   `base64 -w0 firebase-service-account.json` (PowerShell:
   `[Convert]::ToBase64String([IO.File]::ReadAllBytes("firebase-service-account.json"))`). Alternativ als Datei mit
   `FCM_CREDENTIALS_FILE`. Ohne Schlüssel antwortet der Server auf die Anmeldung eines Geräts mit 501, und die App
   zeigt ihre Benachrichtigungen selbst. Beim Start meldet das Log „Push-Nachrichten über Firebase Cloud Messaging
   eingerichtet“.

## Live-Aktualisierung

Die App hält `GET /api/live` offen, einen Strom von Server-Sent Events. Nach jeder erfolgreichen Änderung in einem
Kreis (jede Anfrage außer GET auf `/api/families/{fid}/…`) schickt das Backend allen Mitgliedern, die verbunden sind,
`{"family": "…", "topic": "…"}` mit `shopping`, `calendar`, `messages` oder `family`. Inhalte gehen nie mit; die App lädt die
betroffene Seite über die normalen Routen neu, die weiter über Sichtbarkeit entscheiden. Gelesen-Markieren und die
Auswahl des Kreises melden nichts, ebenso Gelesen und Archivieren bei Nachrichten.

- Alle 25 Sekunden ein Herzschlag, damit Cloudflare die Verbindung nicht nach 100 Sekunden Ruhe schließt. Beim
  Herzschlag prüft das Backend die Sitzung; nach dem Abmelden endet der Strom.
- Bricht die Verbindung ab, verbindet die App neu (2 Sekunden, dann länger bis 1 Minute) und lädt danach einmal alles
  Offene neu. Im Hintergrund trennt sie, beim Zurückkommen verbindet sie sofort.
- Ohne Verbindung fragt die App wie bisher regelmäßig (Einkaufsliste 30 Sekunden, Sitzungsabgleich 30 Sekunden).
- Die Verteilung lebt im Prozess. Laufen einmal mehrere Backends hinter einem Proxy, erreicht eine Änderung nur die
  Apps am selben Backend.

## Mandantentrennung

Alle Fachdaten hängen an `/api/families/{fid}/...`. Die Middleware `member` in `backend/internal/server/server.go` prüft die
Mitgliedschaft, und jede Abfrage ist zusätzlich auf `family_id` eingeschränkt. `TestTenantIsolation` prüft das.

## Tests

```powershell
cd backend; go test ./...
cd app; flutter test
```

`go test` nutzt SQLite und das lokale Dateisystem. `make test-integration` startet mit Docker ein Postgres und ein RustFS (S3) aus
`backend/compose.test.yaml` und führt dieselben Tests dagegen aus. Dafür sorgen `TEST_DATABASE_URL` und `TEST_S3_ENDPOINT`.
