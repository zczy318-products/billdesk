# Billdesk

[English](README.md) · [简体中文](README.zh-CN.md) · [Español](README.es.md) · [العربية](README.ar.md) · [Português (Brasil)](README.pt-BR.md) · [Français](README.fr.md) · **Deutsch** · [日本語](README.ja.md) · [한국어](README.ko.md)

Billdesk ist eine Arbeitsumgebung für Rechnungen, die Daten vorrangig lokal verarbeitet. Mit der Flutter-Desktop-App können Sie Rechnungen und Belege importieren, klassifizieren, prüfen, miteinander verknüpfen und exportieren. Der Arbeitsbereichsdienst speichert Originale, extrahierte Felder und den Prüfverlauf in einer SQLite-Datenbank auf dem Rechner, auf dem er läuft. Sie können ein Smartphone mit dem Dienst koppeln, um Belege für dasselbe Rechnungsbuch zu erfassen.

![Billdesk zeigt die Monatssummen nach Unternehmen und Ausgabenkategorie sowie den Verlauf der letzten sechs Monate](docs/screenshots/overview-en.png)

*Die Desktop-App ist auf Englisch und in vereinfachtem Chinesisch verfügbar. Die Screenshots zeigen fiktive Daten.*

<details>
<summary>Posteingang und Rechnungsprüfung anzeigen</summary>

![Zwei importierte Dokumente im Posteingang warten auf die Prüfung](docs/screenshots/inbox-en.png)

![Originalrechnung neben den extrahierten Feldern zur Prüfung](docs/screenshots/review-en.png)

</details>

Beginnen Sie mit der [chinesischsprachigen Kurzanleitung für die Desktop-App](docs/quickstart.zh-CN.md). Verwenden Sie für den ersten Durchlauf fiktive Dokumente. Wie Sie den Dienst aus dem Quellcode starten, erfahren Sie in der [Anleitung zur Einrichtung des Dienstes](#den-gemeinsamen-dienst-aus-dem-quellcode-starten). Wenn Sie ein Rechnungsbuch gemeinsam nutzen möchten, lesen Sie die [Anleitung zur Einrichtung im Büronetz](#den-arbeitsbereich-im-büronetz-öffnen).

**Die Community-Vorschau [v0.5.0](CHANGELOG.md)** verwendet [Build 11](mobile/pubspec.yaml) und steht unter der [Apache-Lizenz 2.0](LICENSE). Diese Vorschau ist ausschließlich als Quellcode erhältlich. Um sie lokal auszuprobieren, folgen Sie der [Build-Anleitung für die Desktop-App](#unter-macos-kompilieren-und-paketieren) oder [starten Sie den Dienst](#den-gemeinsamen-dienst-aus-dem-quellcode-starten).

Lesen Sie [Daten und Datenschutz](PRIVACY.md), bevor Sie einen Anbieter anbinden oder ein Rechnungsbuch freigeben. Melden Sie vermutete Schwachstellen über den [vertraulichen Meldeweg für Sicherheitsprobleme](SECURITY.md). Hinweise zu anderen Änderungen finden Sie im [Leitfaden für Beiträge](CONTRIBUTING.md).

## Desktop-Einstellungen und Sprache der Benutzeroberfläche

Öffnen Sie **Settings** über das Zahnrad oben rechts oder mit **Command + ,** unter macOS bzw. **Ctrl + ,** unter Windows und Linux. Die App ist ausschließlich auf vereinfachtem Chinesisch und Englisch verfügbar. Wählen Sie unter **General** als Sprache Simplified Chinese oder English und als Erscheinungsbild System, Light oder Dark. Standardmäßig richtet sich die Darstellung nach dem Betriebssystem. Die Desktop-App speichert diese Einstellungen lokal. Das Menü mit dem Globussymbol bleibt auf dem Anmeldebildschirm und im mobilen Posteingang verfügbar.

Unter **Workspace connection** können Sie vor dem Wechsel eine lokale Adresse oder eine Adresse im Büronetz testen. **About Billdesk** zeigt die App-Version, den Aktualisierungskanal und die Lizenztexte an. Lokale Builds ohne Update-Feed zeigen den Kanalstatus an. Administratoren können **Data and backups**, **Devices and sync**, **Recognition and AI**, **Invoice mailbox** und **Integrations** verwalten. Der Dienst liest die Odoo-Zugangsdaten aus seiner Prozessumgebung. Die Odoo-Statusprüfung überprüft diese Einstellungen lokal, ohne eine Verbindung zu Odoo herzustellen.

Billdesk startet zunächst in vereinfachtem Chinesisch. Die Einladungsseite, die Seite zur Smartphone-Kopplung und der optionale Web-Arbeitsbereich bieten eine Sprachauswahl. Die Auswahl wird für jede App und im Browser für jeden Ursprung separat gespeichert. Speichern Sie Änderungen vor dem Sprachwechsel im Web-Arbeitsbereich, da die aktuelle Seite neu geladen wird.

Die Auswahl betrifft die Beschriftungen der Benutzeroberfläche und die unterstützten Meldungen des Dienstes. Originaldokumente, erkannter Text, Firmennamen, gespeicherte Klassifizierungswerte und Tabellenformate bleiben unverändert.

## Daten und Sicherungen

Beim Start aus dem Quellcode verwendet der Dienst standardmäßig `data/`. Die paketierte Desktop-App startet ihr Backend mit dem Ordner `billdesk-workspace` im Verzeichnis für Anwendungsdaten, sofern `BILLDESK_DATA` nicht gesetzt ist. Der Dienst nimmt HTTPS-Verbindungen von Smartphones über einen separaten Listener auf der Loopback-Schnittstelle und der gewählten Netzwerkadresse entgegen, auch wenn die Freigabe im Büronetz deaktiviert ist.

Die optische Zeichenerkennung (OCR) der Desktop-App läuft auf dem Rechner, der den Dienst ausführt. Wenn **AI fill** aktiviert ist und aufgerufen wird, sendet die Funktion den erkannten Rechnungstext an den konfigurierten Anbieter. Der Dienst speichert den KI-Schlüssel und das Postfachkennwort im Klartext in lokalen Dateien unter `data/*.secret` mit dem POSIX-Modus `0600`. Beschränken Sie den Zugriff auf das Dienstkonto und seine Dateien.

Unter **Settings → Data and backups** können Administratoren verschlüsselte SQLite-Snapshots erstellen und ausgewählte Tabellen des Rechnungsbuchs wiederherstellen. Separate Dateien mit Zugangsdaten sind von diesen Snapshots ausgenommen. Eine vollständige Verzeichniskopie kann die aktive Datenbank, unverschlüsselte Geheimnisse und den Sicherungsschlüssel zusammen enthalten. Beachten Sie die [Grenzen der Sicherung und Wiederherstellung](PRIVACY.md#backup-and-recovery-boundaries).

## Rechnungseingang

Laden Sie eine PDF-Datei, ein Foto oder eine XML-Rechnung in den Posteingang hoch. Der Dienst liest eingebetteten PDF-Text und unterstützte XML-Dateien direkt aus und verarbeitet Scans mit lokaler OCR. Er erkennt elektronische Mehrwertsteuerrechnungen aus Festlandchina, englischsprachige Handelsrechnungen sowie UBL-Rechnungen und -Gutschriften nach Peppol BIS Billing 3. OFD-Originale und nicht erkannte XML-Originale bleiben zur Prüfung verfügbar. Die Peppol-Unterstützung beschränkt sich auf den Dateiimport.

Prüfen Sie Rechnungsbetrag, Währung und Ausstellungsdatum, bevor Sie eine Ausgabe freigeben. Der gezahlte Betrag und der Restbetrag stehen in getrennten Feldern. Mehrdeutige Datums- und Währungsangaben müssen bestätigt werden. Angebote, Pro-forma-Rechnungen und Gutschriften zählen nicht zu den regulären Ausgaben. Übereinstimmende PDF- und XML-Originale teilen sich einen Datensatz. Bei Abweichungen werden die Originale zur Prüfung gekennzeichnet. Das Rechnungsbuch summiert die Beträge nach Währung und gibt die Währung in jeder exportierten Zeile an. Die aktuelle Odoo-Anbindung für Entwürfe von Lieferantenrechnungen akzeptiert ausschließlich CNY.

### Zuordnung zu Mandanten und Klassifizierung

Administratoren können dem gemeinsamen Arbeitsbereich Unternehmen als Mandanten hinzufügen. Importieren Sie eine Datei wie gewohnt oder wählen Sie vor dem Import oder der Aufnahme einen Mandanten aus. Billdesk gleicht Käufer und Verkäufer mit dem Verzeichnis ab. Stimmt der Käufer mit einem Mandanten überein, handelt es sich für diesen um einen Einkauf. Stimmt der Verkäufer überein, handelt es sich um einen Verkauf. Kommen mehrere Unternehmen infrage oder widerspricht das Ergebnis der Mandantenauswahl, wird die Rechnung zur Prüfung vorgelegt. Die prüfende Person kann den Grund einsehen und die Rechnung ausdrücklich einem Unternehmen zuordnen.

Jede Rechnung gehört genau einem Unternehmen und hat eine Geschäftsrichtung, eine Belegart, eine Ausgabenkategorie und optional mehrere Projekt-Tags. Die Tags dienen der Gruppierung, ohne den Rechnungsbetrag aufzuteilen oder zu vervielfachen. Bei der Prüfung kann ein Mitglied für die gewählte Kombination aus Mandant, Lieferant und Artikelstichwort eine Regel festlegen. Sie übernimmt die korrigierte Kategorie und die Tags für spätere passende Rechnungen. Filtern Sie den Posteingang oder das Buch der geprüften Rechnungen nach diesen Merkmalen und exportieren Sie die freigegebene Auswahl als CSV- oder Excel-Datei.

Mandantenbezeichnungen dienen innerhalb des bestehenden gemeinsamen Arbeitsbereichs als Klassifizierungsmerkmale. Die Mitgliedschaft im Arbeitsbereich und die Gerätekopplung regeln den Zugriff. Administratoren können den Zugriff eines Mitglieds auf bestimmte Unternehmen beschränken (siehe **Members**). Der Odoo-Konnektor für Lieferantenrechnungen akzeptiert eine klassifizierte Rechnung nur, wenn sie einen Einkauf des in Odoo konfigurierten Unternehmens betrifft.

## Aufbau des Repositorys

- Der [Desktop-Dienst](serve.py) stellt die gemeinsame lokale API für die Flutter-Clients bereit. Die Dienstressourcen in `resources/` umfassen Übersetzungen, die Seite zur Smartphone-Kopplung und die Anleitung zum Einladen von Mitgliedern. Die [bisherige Web-Oberfläche](static/) ist optional.
- Die [Seitenskripte für Alibaba Cloud](browser/aliyun/) lesen Rechnungslisten, Einzelheiten und PDF-Dateien im verbundenen Browser aus.
- Die [Flutter-App](mobile/) umfasst die Desktop-Oberfläche für macOS, Windows und Linux und die mobilen Clients für Android und iOS. Sofern mitgeliefert, liegen gemeinsame Beispielrechnungen unter `mobile/assets/samples/`.
- Das [Skript zur Desktop-Paketierung](scripts/package_desktop.py) integriert das Backend in das Paket. Das [macOS-Prüfskript](scripts/verify_macos_app.py) testet die paketierte App mit temporären Daten.

Nehmen Sie lokale Arbeitsbereiche (`data/`), heruntergeladene OCR-Modellgewichte (`models/`) und paketierte Builds (`releases/`) nicht in das Quellcodearchiv auf.

## Lizenz

Billdesk steht unter der [Apache-Lizenz, Version 2.0](LICENSE). Für die mitgelieferte Schriftart Barlow Condensed gilt die [SIL Open Font License 1.1](mobile/assets/fonts/OFL.txt). Lesen Sie vor der Weitergabe eines Builds die [Hinweise zu Drittkomponenten](THIRD_PARTY_NOTICES.md) zur Prüfung von Abhängigkeiten, nativen Bibliotheken und Modellen.

## Flutter-Desktop-Oberfläche

Die Flutter-App in `mobile/` startet unter macOS, Windows und Linux die native Desktop-Oberfläche. Unter iOS und Android bleibt der ursprüngliche mobile Posteingang erhalten.

- **Authentifizierung.** Die Desktop-App verwendet Mitgliedssitzungen (`/api/auth/*`, `billdesk_session`). Gekoppelte Smartphones nutzen separate Gerätetoken.
- **Lebenszyklus des Backends.** Beim Start prüft die Desktop-App die konfigurierte Arbeitsbereichs-URL (standardmäßig `http://127.0.0.1:8876`, änderbar über `BILLDESK_DESKTOP_URL` oder die Arbeitsbereichsauswahl in der App). Läuft bereits ein Billdesk-Dienst, verwendet die App diesen und beendet ihn beim Schließen nie. Andernfalls sucht und startet sie bei Loopback-Adressen `serve.py` im mitgelieferten Verzeichnis `backend/` (während der Entwicklung im Stammverzeichnis des Repositorys). Beim Schließen beendet sie nur den eigenen Kindprozess.
- **Lokale Bereitstellung.** Lokale Desktop-Pakete verwenden standardmäßig keinen Online-Update-Feed. Mit `scripts/rehearse_local_update.py` können Sie signierte Updates lokal mit einem temporären Testschlüsselpaar und einem lokalen Feed erproben.

### Betriebsarten für Desktop-App und gemeinsamen Dienst

| Installation | Start | Browseransicht an der Arbeitsbereichsadresse |
| --- | --- | --- |
| Eigenständige Desktop-App | Öffnen Sie Billdesk. Die App startet den mitgelieferten Dienst und liest beim ersten Start ihren eigenen Einrichtungscode aus. | Verbindungsanleitung für die Desktop-App und Schaltfläche zum Kopieren von Mitgliedseinladungen |
| Vorhandener Dienst im Büro oder auf dem lokalen Rechner | Starten Sie `serve.py` separat und verbinden Sie sich über die Desktop-App. | Bisherige Web-Oberfläche, wenn die zugehörigen Dateien installiert sind, oder Einladungsanleitung bei `BILLDESK_LEGACY_WEB=0` |
| Desktop-App mit Browserkompatibilität | Geben Sie die Option `--legacy-web` an, wenn Sie zum Erstellen des Pakets `scripts/package_desktop.py` aufrufen. | Bisherige Web-Oberfläche einschließlich Anmeldung und Aktivierung im Browser |

Wählen Sie das Kompatibilitätspaket für Benutzer, die weiterhin auf den Browser angewiesen sind. Das Standardpaket enthält `static/` nicht. Um die Web-Oberfläche wieder zu aktivieren, verwenden Sie einen Build mit diesen Dateien und entfernen Sie `BILLDESK_LEGACY_WEB=0` aus der Dienstumgebung. Wenden Sie die Einstellung auf den Prozess an, der `serve.py` ausführt. Eine App, die einen bestehenden Dienst nutzt, lässt dessen Konfiguration unverändert. Behalten Sie beim Wechsel der Betriebsart dasselbe Datenverzeichnis für den Arbeitsbereich bei.

Die lokale API, der HTTPS-Listener für das Büronetz, die Berechtigungen und der separate Listener für Smartphones bleiben beim Wechsel erhalten. Die Kopplungsseite lässt sich weiterhin mit der Smartphone-Kamera öffnen. Für die Entwicklung beschränkt `BILLDESK_AUTOSTART=0` die Desktop-App auf bereits laufende Dienste.

Neue Arbeitsabläufe werden für Flutter entwickelt. Pflegen Sie die bisherige Web-Oberfläche während des Übergangs weiter, um die Kompatibilität zu gewährleisten und Sicherheitslücken zu beheben. Die Prüfung auf dem Desktop umfasst Käufer- und Lieferantendaten, Steuerkennungen, Belegart, Zwischensumme, gezahlten Betrag, Restbetrag und alle sechs Ausgabenkategorien. Bei der Stapelprüfung können Sie Unternehmen einzeln bestätigen und die gemeinsame Liste der Rechnungsarten verwenden. Der Dateiauswahldialog der Desktop-App unterstützt die Mehrfachauswahl. Prüfen Sie vor der Abschaltung der Web-Oberfläche noch die Unterschiede beim Ziehen und Ablegen von Dateien im Browser und beim Durchblättern mehrerer Originale direkt in der Ansicht.

<a name="build-and-package-on-macos-arm64--built-and-verified"></a>

### Unter macOS kompilieren und paketieren

Für einen lokalen Build auf Apple Silicon folgen Sie zunächst der [Anleitung zur Einrichtung aus dem Quellcode](#den-gemeinsamen-dienst-aus-dem-quellcode-starten), um `.venv` anzulegen und die Modelle herunterzuladen. Installieren Sie Flutter, Xcode, `uv` und eine eigenständige, verschiebbare Python-3.11-Installation (`uv python install 3.11 --python-preference only-managed`). Führen Sie die Befehle im Stammverzeichnis des Repositorys aus. Der Zielpfad `releases/macos/Billdesk.app` muss frei sein. Vor der Weitergabe des erzeugten lokalen Pakets ist eine [Prüfung der nativen Bibliotheken und Modelle](THIRD_PARTY_NOTICES.md#findings-from-a-local-macos-preview) erforderlich.

```sh
cd mobile
flutter pub get
flutter build macos --release
cd ..
mkdir -p releases/macos
cp -a mobile/build/macos/Build/Products/Release/Billdesk.app releases/macos/Billdesk.app
.venv/bin/python scripts/package_desktop.py \
  --platform macos \
  --app releases/macos/Billdesk.app \
  --build-runtime \
  --models models \
  --macos-pkg releases/macos/Billdesk-local.pkg
```

`--macos-pkg` erzeugt zusätzlich ein lokales Installationspaket für das Ziel `/Applications/Billdesk.app`. Für die Installation wird nur das App-Bundle bereitgestellt. Das Installationspaket ist unsigniert, die App hat eine lokale Ad-hoc-Signatur. Lassen Sie diese Option weg, um nur die App zu erstellen.

Verwenden Sie diesen Build nur lokal. Das separate Verfahren zur Weitergabe für macOS nutzt `--public-opencv` mit einer eingefrorenen Laufzeitumgebung. Die Schritte zur Bestandsaufnahme, Lizenzprüfung und Verifizierung finden Sie in der [Checkliste für die Veröffentlichung](docs/release-checklist.md#macos-apple-silicon-installer).

Der mitgelieferte Interpreter liegt unter `Contents/Resources/backend/runtime/bin/`. Überprüfen Sie die Signatur und den Start auf dem Zielsystem. Während der Entwicklung können Sie die automatisch ermittelten Pfade mit `BILLDESK_PYTHON`, `BILLDESK_BACKEND_DIR`, `BILLDESK_MODELS` oder `BILLDESK_DATA` überschreiben.

### Eigenständige Builds für Windows und Linux

Erstellen Sie den Build mit Flutter und `uv` auf dem Zielbetriebssystem. Führen Sie im Stammverzeichnis des Repositorys `uv python install 3.11` aus, um einen eigenständigen Interpreter zu erhalten. Bereiten Sie das Verzeichnis `models/` mit dem [Skript zur Modelleinrichtung](setup_models.py) vor. Die Optionen `--build-runtime --models models` nehmen Python und die Offline-OCR-Modelle in das Desktop-Paket auf. Prüfen Sie jeden Build vor der Weitergabe separat auf der jeweiligen Zielplattform.

- **Windows x64.** Installieren Sie Visual Studio mit der Workload Desktop development with C++ sowie CMake. Führen Sie diese Befehle in PowerShell aus.

  ```powershell
  Set-Location mobile
  flutter build windows --release
  Set-Location ..
  uv run --no-project --python 3.11 python scripts/package_desktop.py --platform windows --app mobile/build/windows/x64/runner/Release --build-runtime --models models
  ```

  Prüfen Sie unter Windows das native Installationsprogramm oder das Bundle sowie das Starten und Beenden des Backends.

- **Linux.** Installieren Sie die GTK-3-Entwicklungsheader (`libgtk-3-dev`), Clang, CMake, Ninja und `pkg-config`. Auf ARM64 fügt das Paketierungswerkzeug für die eingebettete Laufzeitumgebung eine Quelle für CPU-Wheels von PaddlePaddle hinzu.

  ```sh
  cd mobile && flutter build linux --release && cd ..
  python3 scripts/package_desktop.py \
    --platform linux \
    --app mobile/build/linux/x64/release/bundle \
    --build-runtime \
    --models models
  ```
  (Ersetzen Sie auf Linux-Rechnern mit ARM64 `x64` durch `arm64`.)

## Den gemeinsamen Dienst aus dem Quellcode starten

Verwenden Sie Python 3.11, wenn Sie den Dienst für die Entwicklung oder eine Büroinstallation separat ausführen möchten. Die folgenden Befehle sind für eine POSIX-Shell vorgesehen. Bei der Installation werden die Abhängigkeiten sowie die PP-OCRv5-Modelle zur Textdetektion und Texterkennung heruntergeladen.

```sh
python3.11 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
.venv/bin/python setup_models.py
```

Starten Sie den Dienst im Stammverzeichnis des Repositorys. Wählen Sie für die Entwicklung ein entbehrliches Testverzeichnis für `BILLDESK_DATA`, setzen Sie `BILLDESK_LAN_IP=127.0.0.1` und prüfen Sie, ob die Ports frei sind.

```sh
.venv/bin/python serve.py
```

Öffnen Sie die Flutter-Desktop-App. Über **Connection settings** auf dem Anmeldebildschirm verbinden Sie sich per HTTPS mit einem anderen Arbeitsplatzrechner. Bei einem separat gestarteten Dienst kopieren Sie den Einrichtungscode aus der Datei `bootstrap.token` im Datenverzeichnis des Dienstes und legen das Administratorkonto mit einer geschäftlichen E-Mail-Adresse und einem Kennwort an. Die Desktop-App füllt dieses Feld nur bei einem lokalen Dienst automatisch aus, den sie selbst gestartet hat. Behandeln Sie den Code vertraulich. Der Dienst entfernt ihn nach der Einrichtung.

Die E-Mail-Domäne des Administrators ist die Domäne des Arbeitsbereichs. Geben Sie unter **Members** die geschäftliche E-Mail-Adresse eines Kollegen ein und wählen Sie **Invite from my work email**, um einen Entwurf im Standard-E-Mail-Programm zu öffnen. Empfänger, Betreff und einmalig verwendbarer Aktivierungslink sind bereits eingetragen. Wählen Sie Ihr Firmenkonto als Absender und senden Sie die E-Mail. Wenn Sie Webmail ohne Standard-E-Mail-Programm nutzen, können Sie die Nachricht in den Webmail-Client kopieren. Für den Versand dieser Einladung ist in Billdesk keine SMTP-Konfiguration erforderlich.

Die Einladung läuft nach 72 Stunden ab. Wählen Sie auf dem Anmeldebildschirm der Desktop-App unter **Connection settings** die Arbeitsbereichsadresse aus der Einladung aus. Wählen Sie **Activate with link**, fügen Sie den vollständigen Link ein, überprüfen Sie die E-Mail-Adresse und legen Sie ein Kennwort fest. Die App prüft die Adresse des Arbeitsbereichs, bevor sie das Token sendet. Wenn Sie ein Mitglied deaktivieren, werden seine Anmeldesitzungen für den Arbeitsbereich widerrufen. Auch seine verknüpften Smartphones verlieren den Zugriff auf den Arbeitsbereich. Verwalten Sie die separaten Gerätezugangsdaten unter **Settings → Devices and sync**.

Steuern Sie den Zugriff in **Members** über **Assigned entities**. Die Standardeinstellung ist **All entities**. Wählen Sie **Selected entities**, um den Zugriff auf bestimmte Unternehmen zu beschränken, und aktivieren Sie bei Bedarf **Allow access to unassigned invoices**. Diese Beschränkungen gelten für die Prüfwarteschlange, Exporte, Monatsübersichten, den Odoo-Status und das Postfachprotokoll. Ein Upload, der einem anderen Unternehmen zugeordnet ist, bleibt im Arbeitsbereich für berechtigte Kollegen verfügbar. Administratoren haben uneingeschränkten Zugriff. Beim Zusammenführen von Mandanten gehen die Zugriffsberechtigungen des zusammengeführten Mandanten auf den Zielmandanten über. Beim Löschen eines Mandanten entfallen seine Zugriffsberechtigungen.

Für ein gekoppeltes Smartphone gelten die Zugriffsrechte des verknüpften Mitglieds. Ein nach dem früheren Verfahren gekoppeltes Smartphone ohne zugeordnetes Mitglied behält weitreichende Leserechte und kann Dateien hochladen und Entwürfe speichern, aber keine Entwürfe freigeben. Ordnen Sie es unter **Settings → Devices and sync** einem Mitglied zu oder widerrufen Sie dort seinen Zugriff.

Wählen Sie nach der Anmeldung im Posteingang PDF-Dateien oder Bilder aus. Prüfen Sie die Felder neben dem jeweiligen Original und geben Sie die Rechnung frei, damit sie in den Excel-Export aufgenommen wird. Verwenden Sie für Tests fiktive Belege. Jede Datei darf höchstens 20 MB groß sein. Auf dem Desktop werden PDF-Dateien mit bis zu 25 Seiten unterstützt. Eingebetteter PDF-Text wird lokal ausgelesen. Scans und Fotos werden mit den lokalen PaddleOCR-Modellen verarbeitet.

### Den Arbeitsbereich im Büronetz öffnen

Um ein Rechnungsbuch mit anderen Desktop-Clients zu teilen, richten Sie für den Hostrechner einen internen DNS-Namen und ein TLS-Zertifikat ein, dem die anderen Rechner vertrauen. Ihre Kollegen geben die HTTPS-Adresse im Büronetz in der Desktop-App unter **Connection settings** ein. Ersetzen Sie im folgenden Beispiel den Hostnamen und die Pfade zu Zertifikat und Schlüssel.

```sh
BILLDESK_WEB_ORIGIN=https://ledger.example.com:8878 \
BILLDESK_WEB_CERT=/path/to/certificate-chain.pem \
BILLDESK_WEB_KEY=/path/to/private-key.pem \
.venv/bin/python serve.py
```

Der Dienst lauscht auf dem ausgewählten LAN-Adapter und dem in `BILLDESK_WEB_ORIGIN` angegebenen Port. Hat der Rechner mehrere Netzwerkadapter, setzen Sie `BILLDESK_LAN_IP` auf die Adresse der Schnittstelle zum Büronetz. Geben Sie diesen Port für Zugriffe aus dem Büronetz frei. Die Desktop-API auf der Loopback-Schnittstelle und der Listener für Smartphones verwenden separate Ports. Verwenden Sie für Einladungen an Kollegen die URL im Büronetz.

## Lieferantenrechnungen als Entwürfe in Odoo 18

Ein angemeldetes Mitglied des Arbeitsbereichs kann eine freigegebene CNY-Rechnung an eine selbst gehostete Instanz von Odoo 18 Community senden. Dort wird genau ein Entwurf einer Lieferantenrechnung (`account.move`, `in_invoice`) angelegt. Der Konnektor liest vorhandene Stammdaten und erstellt diesen Entwurf. Er bucht, bearbeitet oder löscht keine Rechnungen und legt weder Unternehmen noch Lieferanten, Steuern, Konten oder Journale an. Auf gekoppelten Smartphones steht diese API nicht zur Verfügung.

Testen Sie den [Konnektor](odoo_vendor_bills.py) mit einer entbehrlichen Odoo-Testdatenbank, bevor Sie ihn mit Buchhaltungsdaten verwenden. Geht eine Antwort verloren, prüfen Sie vor einem erneuten Versuch den vorhandenen Entwurf und den Übermittlungsstatus.

### Einschränkungen

- Ziel ist eine selbst gehostete Instanz von Odoo 18 Community über XML-RPC. Als URL dient die Stammadresse der Website. Der Konnektor ruft `/xmlrpc/2/common` und `/xmlrpc/2/object` auf. Odoo Online und andere Hauptversionen werden nicht unterstützt.
- Der Konnektor akzeptiert einen einzigen prozentualen Steuersatz auf den Nettobetrag und rundet auf 0,01, bei genau halben Einheiten aufwärts. Bei einem Nettobetrag von 100,00 und 6 % Steuer ergeben sich 6,00 Steuer und ein Gesamtbetrag von 106,00. Der angelegte Entwurf wird erneut ausgelesen und muss mit den übermittelten Werten übereinstimmen.
- Im Preis enthaltene, gruppierte, zusammengesetzte, feste, per Division berechnete und aufgeteilte Steuern werden abgelehnt. Auch ein leeres Steuerfeld ist unzulässig. Geben Sie vor dem Senden `0.00` oder den bekannten Steuerbetrag ein. Die ausdrückliche Eingabe von `0.00` erzeugt eine Rechnungszeile ohne Steuer.
- Als Unternehmenswährung muss CNY mit einer Rundung von 0,01 aktiviert sein. Der Lieferant muss bereits unter genau diesem Namen existieren, als Lieferant geführt werden und darf keine Steuerposition haben.
- Bei mehreren Einkaufsjournalen ist `BILLDESK_ODOO_PURCHASE_JOURNAL` erforderlich. Bei mehr als acht Einkaufssteuern muss `BILLDESK_ODOO_PURCHASE_TAX` auf den genauen Namen einer einzelnen Steuer gesetzt sein.
- Bei erneutem Senden prüft der Konnektor die Billdesk-Kennzeichnung und die gespeicherte Odoo-ID. Er prüft außerdem, ob bereits eine Lieferantenrechnung desselben Lieferanten mit derselben Rechnungsnummer vorliegt. Prüfen Sie Konflikte und Änderungen am entfernten Datensatz in Odoo. Die Buchung erfolgt weiterhin manuell.

### Zugriff

Verwenden Sie im Zielunternehmen ein bereits vorhandenes, eigens dafür vorgesehenes Odoo-Benutzerkonto. Es benötigt Lesezugriff auf das Unternehmen, die Währung CNY, den Lieferanten, das Aufwandskonto, das Einkaufsjournal, die Einkaufssteuer und die Steuerverteilungszeilen für Rechnungen. Außerdem muss es den Entwurf einer Lieferantenrechnung anlegen können. Speichern Sie den API-Schlüssel dieses Kontos ausschließlich in der Umgebung des Serverprozesses.

Für die folgenden Billdesk-Routen ist eine Mitgliedssitzung erforderlich.

- `GET /api/odoo/vendor-bills?doc_id=1&doc_id=2` fragt den Status für höchstens 200 IDs ab.
- `POST /api/odoo/vendor-bills` mit `{"doc_ids": [1, 2]}` sendet Entwürfe für höchstens 10 IDs.

### Umgebung

Setzen Sie diese Variablen für den Prozess, der `serve.py` ausführt. Das Beispiel enthält Platzhalter. Stellen Sie den API-Schlüssel über die geschützte Prozesskonfiguration bereit. HTTPS ist außer bei Loopback-Adressen (`http://127.0.0.1:8069`, `http://localhost` oder `http://[::1]:8069`) vorgeschrieben. Die URL darf weder einen Benutzernamen noch einen Schlüssel, eine Abfragezeichenfolge oder einen `/xmlrpc`-Pfad enthalten. Das optionale Zeitlimit lässt sich auf 3 bis 30 Sekunden einstellen. Der Standardwert beträgt 15 Sekunden.

```sh
export BILLDESK_ODOO_URL=https://odoo.example.test
export BILLDESK_ODOO_DB=your_database_name
export BILLDESK_ODOO_LOGIN=your_xmlrpc_user
# Supply BILLDESK_ODOO_API_KEY through the service environment.
export BILLDESK_ODOO_COMPANY='Exact Company Name'
export BILLDESK_ODOO_EXPENSE_ACCOUNT=6401
export BILLDESK_ODOO_PURCHASE_TAX='Purchase 6%'
export BILLDESK_ODOO_PURCHASE_JOURNAL=BILL
export BILLDESK_ODOO_TIMEOUT_SECONDS=15
.venv/bin/python serve.py
```

Sie können `BILLDESK_ODOO_PURCHASE_TAX` und `BILLDESK_ODOO_PURCHASE_JOURNAL` weglassen, wenn in Odoo genau eine passende Einkaufssteuer und ein Einkaufsjournal vorhanden sind.

### Einen Entwurf senden

1. Überprüfen Sie in Odoo das Unternehmen, die Währung CNY, den Lieferanten, das Aufwandskonto, das Einkaufsjournal und den einzelnen prozentualen Steuersatz auf den Nettobetrag.
2. Überprüfen Sie in Billdesk Lieferant, Rechnungsnummer, Datum, Beschreibung, Bruttobetrag und Steuer, bevor Sie die CNY-Rechnung freigeben. Geben Sie bei einem bestätigten Steuerbetrag von null ausdrücklich eine Null ein.
3. Beenden Sie Billdesk, falls die App ein lokales Backend betreibt, das sie selbst gestartet hat.
4. Exportieren Sie die Variablen und starten Sie `serve.py`. Öffnen Sie danach Billdesk. Die App verwendet den bereits unter `http://127.0.0.1:8876` laufenden Dienst und beendet diesen Prozess beim Schließen nicht.
5. Senden Sie die Rechnung aus einer Mitgliedssitzung. Geht die Antwort verloren, gleichen Sie den Entwurf in Odoo vor einem erneuten Versuch mit der gesendeten Rechnung ab. Prüfen und buchen Sie den Entwurf in Odoo.

### Mitgeliefertes Backend

Wenn die Desktop-App ein Backend startet, gibt sie ihm eine Kopie ihrer eigenen Prozessumgebung mit und ergänzt `BILLDESK_DATA`, Ports und Cache-Pfade. Beim Start über den Finder oder das Startmenü fehlen möglicherweise die in einem Terminal exportierten Variablen. Starten Sie deshalb `serve.py` vorzugsweise wie oben beschrieben separat, damit die App einen Prozess verwendet, der bereits über die Odoo-Variablen verfügt.

Konfigurieren Sie diesen Prozess so, dass er dasselbe Rechnungsbuch verwendet. Die paketierte App verwendet `BILLDESK_DATA`, sofern die Variable gesetzt ist. Andernfalls nutzt sie das Anwendungsdatenverzeichnis `billdesk-workspace`. Eine Arbeitskopie des Quellcodes verwendet das Verzeichnis `data/` neben `serve.py`.

Um ein mitgeliefertes Backend manuell zu starten, verwenden Sie den Interpreter für Ihre Plattform und legen Sie den mitgelieferten Ordner `backend` als Arbeitsverzeichnis fest.

```sh
# macOS: Billdesk.app/Contents/Resources/backend
./runtime/bin/python3.11 -B serve.py
# Linux: <bundle>/backend
./runtime/bin/python3.11 -B serve.py
# Windows: <bundle>\backend
.\runtime\python.exe -B serve.py
```

Exportieren Sie zunächst dieselben Variablen `BILLDESK_ODOO_*` und setzen Sie `BILLDESK_DATA` auf das vorhandene Arbeitsbereichsverzeichnis. Speichern Sie keine Geheimnisse im App-Bundle.

Prüfen Sie den Konnektor aus einer Arbeitskopie des Quellcodes.

```sh
.venv/bin/python -m unittest discover -s tests -p test_odoo_vendor_bills.py
```

## Rechnungsquellen

Öffnen Sie **Sources** im Desktop-Arbeitsbereich. Wählen Sie unter **Online platforms** entweder **Alibaba Cloud** oder **Mail intake**. Unter **Files and devices** stehen **Intake folder** und **Local files** zur Verfügung. Administratoren können außerdem ein Smartphone koppeln. Im Posteingang und im Buch der geprüften Rechnungen können Sie über **All sources** nach der für jeden Beleg gespeicherten Importquelle filtern.

Der [Flutter-Quellenkatalog](mobile/lib/desktop/desktop_sources.dart) führt die Desktop-Integrationen auf. In der bisherigen Web-Oberfläche registriert der [Quellenkatalog](static/sources.js) jede Ansicht unter `#sources/<key>`. Jeder weitere Online-Anbieter stellt für die Anmeldung, die Listenansicht und den Download eine eigene Ansicht und einen eigenen Controller bereit. Der Controller erhält `setActive(true)`, wenn der Benutzer diese Quelle öffnet, und `setActive(false)`, wenn er sie verlässt. Die Einträge für Upload und Kopplung rufen direkt die bestehenden Aktionen des Arbeitsbereichs auf.

## Fester Ablageordner für Rechnungen

Öffnen Sie **Intake folder**, um den genauen Ordnerpfad innerhalb des Datenverzeichnisses des Dienstes anzuzeigen oder zu kopieren. Ein vorgelagertes System kann dort eine fertig erstellte PDF-, XML-, OFD- oder ZIP-Datei ablegen. Führen Sie für eine atomare Übergabe den folgenden Befehl auf dem Rechner aus, auf dem der Dienst läuft.

```sh
.venv/bin/python invoice_drop.py --workspace "/path/to/workspace" "/path/to/download.zip"
```

Das Übergabeprogramm bereitet die Datei in einem privaten Bereich vor und macht den endgültigen Namen erst nach Abschluss des Schreibvorgangs sichtbar. Ist der Name bereits vorhanden, prüft es, ob die Inhalte übereinstimmen. Die Desktop-App prüft diesen Ordner, solange die zugehörige Registerkarte sichtbar ist. Wählen Sie die gewünschten Originale aus und klicken Sie auf **Import selected**, um sie zur Prüfung einzureichen. Die Originale bleiben im Ablageordner. Auch die Liste von Alibaba Cloud bietet für ausgewählte Originale die Aktion **Export to intake folder** an. Decken die sichtbaren Bestellpositionen auf der offiziellen Website die gesamte Rechnung ab, fasst diese Aktion die PDF-Datei und die monatlichen Zuordnungen der Positionen in einem Paket zusammen.

PDF-Dateien dürfen höchstens 20 MB groß sein. ZIP-Archive dürfen entpackt bis zu 80 MB Daten enthalten. Eine optionale UTF-8-kodierte CSV-Datei im Stammverzeichnis des ZIP-Archivs kann die Aufteilung der Rechnungsbeträge enthalten. Verwenden Sie exakt den Dateinamen und die Spaltenüberschriften, die `MANIFEST` und `COLUMNS` in [invoice_drop.py](invoice_drop.py) festlegen. Jede Zeile verweist auf eine Rechnung in diesem ZIP-Archiv. Aussteller, Ausstellungsdatum und Bruttobetrag müssen mit den Angaben in der PDF-Datei übereinstimmen. Fehlende Abrechnungszeiträume bleiben unbekannt. Geprüfte Zuordnungen erscheinen in der Detailansicht der Prüfung und beim Export freigegebener Rechnungen auf einem separaten Tabellenblatt.

## Rechnungen von Alibaba Cloud auswählen

Installieren Sie `agent-browser` und Chrome oder Chromium auf dem Rechner, der den Dienst ausführt. Wählen Sie in der Flutter-Desktop-App **Sources → Alibaba Cloud**, um die Rechnungsliste zu öffnen. Im Browser bleibt die angemeldete Alibaba-Cloud-Sitzung bestehen. Für die lokale Suche nach Monaten oder lokale Prüfvorschläge führen Sie auf dem Dienstrechner Ollama mit `qwen3:4b` aus.

### Ausgestellte Rechnungen importieren

Beantragen Sie die Ausstellung zunächst in der Alibaba-Cloud-Konsole. Billdesk ruft die ausgestellten Originale über die angemeldete Konsolensitzung ab.

| Schritt | Ihre Aktion | Vorgänge im Arbeitsbereich |
| --- | --- | --- |
| Verbinden | Wählen Sie **Connect to Alibaba Cloud**. Melden Sie sich bei entsprechender Aufforderung mit dem richtigen Konto an und schließen Sie die Verifizierung im Chrome-Fenster der offiziellen Website ab. | Der Arbeitsbereich erkennt die Rückkehr von der Anmeldung und lädt die Liste einmal. Seitenwechsel und Detailabfragen erfolgen in Hintergrund-Tabs. |
| Suchen | Blättern Sie durch die Seiten oder geben Sie über **Search with local Qwen** einen einzelnen Ausstellungsmonat ein. | Browserskripte lesen die offizielle Tabelle und die zugehörigen Details aus. Die Monatssuche sendet den Suchtext und den Kalenderkontext an die lokale Qwen-Instanz. Anhand des zurückgegebenen Kalendermonats filtert der Arbeitsbereich die verifizierten Ausstellungsdaten über alle Seiten hinweg. |
| Auswählen und übergeben | Markieren Sie die gewünschten Zeilen. Wählen Sie **Import selected** für die Prüfung im Posteingang oder **Export to intake folder**, um die Originale für später bereitzustellen. | Der Arbeitsbereich ruft die ausgewählten PDF-Dateien ab und überprüft sie. Wenn Sie die bereitgestellten Dateien importieren möchten, öffnen Sie **Intake folder** und wählen Sie **Import selected**. Beim direkten Import speichert **Invoice record only** den sichtbaren Datensatz und einen Screenshot der Quelle. |
| Prüfen | Öffnen Sie **Inbox**, gleichen Sie die Felder mit dem Original ab und wählen Sie dann **Confirm review**. | Der Dienst prüft Text und Beträge lokal. Für lokale Vorschläge und die optionale anbieterbasierte Funktion **AI fill** gelten [unterschiedliche Datenflüsse](PRIVACY.md#when-data-moves). Die prüfende Person entscheidet, welche Werte sie freigibt. |
| Exportieren | Wählen Sie nach der Prüfung **Export Excel**. | Der Arbeitsbereich exportiert das geprüfte Rechnungsbuch in CNY und, sofern vorhanden, die geprüfte Aufteilung nach Verbrauchsmonaten. Eine Rechnung kann einen anderen Monat als den Ausstellungsmonat betreffen. |

**Imported · View** öffnet den vorhandenen Eintrag im Rechnungsbuch. Bis zur Prüfung erscheint er unter **Inbox**, nach der Freigabe unter **Reviewed ledger**. Tritt beim Herunterladen oder Überprüfen ein Fehler auf, bleibt die neue Zeile für einen erneuten Versuch ausgewählt.

Verwenden Sie für ein Foto oder eine reine Bild-PDF den Posteingang der Desktop-App. Bei Seiten mit zu wenig eingebettetem Text startet die lokale Verarbeitung mit PaddleOCR. Die Smartphone-Kamera verwendet die Texterkennung auf dem Gerät. Der Browser liest die offizielle Rechnungstabelle direkt aus.

## Smartphone verbinden

Verbinden Sie das Smartphone, auf dem Billdesk läuft, und den Rechner des Arbeitsbereichs mit demselben vertrauenswürdigen Netzwerk. Öffnen Sie auf dem Desktop **Settings → Devices and sync → Manage phones** und wählen Sie das zu verknüpfende Mitglied aus. Wählen Sie auf dem Smartphone **Connect to workbench → Scan to pair**. Scannen Sie den QR-Code oder wählen Sie das Bild des Codes aus der Smartphone-Galerie aus. Für den Scan und die manuelle Eingabe gilt dieselbe einmalig verwendbare Einladung mit einer Gültigkeitsdauer von fünf Minuten. Behandeln Sie den Link, den Code und das QR-Code-Bild vertraulich.

Auch die Kamera-App des Betriebssystems kann den Link aus dem QR-Code im Browser öffnen. Kopieren Sie die Einladung, öffnen Sie Billdesk, tippen Sie auf **Paste pairing link**, prüfen Sie die Adresse und bestätigen Sie sie. Durch das Öffnen der Seite wird die Einladung noch nicht eingelöst. Wenn der Browser vor dem lokalen Zertifikat warnt, scannen Sie den Code direkt in Billdesk. Die App prüft den Fingerabdruck des Zertifikats. Starten Sie den Dienst nach einem Netzwerkwechsel neu, damit neue Einladungen seine aktuelle Adresse enthalten.

Ein gekoppeltes Smartphone übermittelt neu erfasste Originale und OCR-Felder an den gemeinsamen Posteingang. Rechnungen, die Sie zunächst offline im eigenständigen Posteingang angelegt haben, können Sie im Menü der mobilen App zur Übermittlung auswählen. Solange der gemeinsame Posteingang geöffnet ist, prüft das Smartphone, ob Änderungen vorliegen. Die gemeinsame Datenbank kontrolliert die Versionsstände der Prüfungen und gleicht die Hashwerte der Dateien ab. Das Rechnungsbuch exportiert geprüfte Rechnungen in ihren ursprünglichen Währungen.

Gekoppelte Smartphones verwenden TLS, Zertifikat-Pinning und ein widerrufbares Gerätetoken. Widerrufen Sie den Zugriff eines Smartphones unter **Settings → Devices and sync**. Bereits heruntergeladene Originale bleiben auf dem Smartphone. Die Datenbank und die Identität des Arbeitsbereichs liegen im Datenverzeichnis des Dienstes. Um einen anderen Netzwerkadapter auszuwählen, setzen Sie `BILLDESK_LAN_IP` vor dem Start des Dienstes auf die LAN-IPv4-Adresse dieses Adapters.

## Mitwirken

Hinweise zu Branches, Tests und Pull Requests finden Sie im [Leitfaden für Beiträge](CONTRIBUTING.md). Verwenden Sie fiktive Beispiele und führen Sie die passenden [Prüfungen für die Entwicklung](#prüfungen-für-die-entwicklung) durch. Für vertrauliche Meldungen folgen Sie den Anweisungen in [SECURITY.md](SECURITY.md). Dem Wartungsteam stehen der [Leitfaden zur Veröffentlichung des Quellcodes](docs/source-publication.md) und die [Checkliste für die Veröffentlichung](docs/release-checklist.md) zur Verfügung.

## Prüfungen für die Entwicklung

Führen Sie nach der Installation der Python-Abhängigkeiten die Desktop-Testsuite im Stammverzeichnis des Repositorys aus. Die Browsertests für Rechnungen verwenden agent-browser und Chrome oder Chromium. Der Einladungstest öffnet in Firefox über Playwright ein isoliertes Fenster zum Verfassen einer E-Mail. Installieren Sie diesen Browser mit `.venv/bin/python -m playwright install firefox`, um den Test einzubeziehen.

```sh
.venv/bin/python -m unittest discover -s tests
node --test tests/*.test.mjs
```

Führen Sie die Flutter-Prüfungen für die mobile App und die Desktop-App im Verzeichnis `mobile/` aus.

```sh
flutter pub get
flutter analyze
flutter test
```

Wechseln Sie zurück ins Stammverzeichnis des Repositorys und führen Sie die isolierten End-to-End-Tests für die macOS-Desktop-App mit temporären Rechnungsbüchern, kurzzeitig zugewiesenen Ports und den mitgelieferten Beispielen aus.

```sh
.venv/bin/python scripts/verify_macos_app.py --app releases/macos/Billdesk.app
cd mobile && BILLDESK_BACKEND_DIR="$PWD/.." BILLDESK_PYTHON="$PWD/../.venv/bin/python" BILLDESK_MODELS="$PWD/../models" flutter test integration_test/desktop_e2e_test.dart -d macos
```

Für den optionalen Probelauf des Upgrades benötigen Sie ein separates App-Bundle der Version `0.4.1`. Setzen Sie unten den Pfad zu diesem Bundle ein.

```sh
.venv/bin/python scripts/rehearse_local_update.py --app /path/to/0.4.1/Billdesk.app
```
