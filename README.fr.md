# Billdesk

[English](README.md) · [简体中文](README.zh-CN.md) · [Español](README.es.md) · [العربية](README.ar.md) · [Português (Brasil)](README.pt-BR.md) · **Français** · [Deutsch](README.de.md) · [日本語](README.ja.md) · [한국어](README.ko.md)

Billdesk est un espace de travail dédié à la facturation qui privilégie le traitement local. L’application de bureau Flutter permet d’importer, de classer, de vérifier, de rapprocher et d’exporter des factures et des reçus. Le service de l’espace de travail conserve les originaux, les champs extraits et l’historique des vérifications dans une base SQLite sur l’ordinateur qui l’héberge. Vous pouvez y associer un téléphone pour photographier des reçus et les ajouter au même registre.

![Vue d’ensemble de Billdesk avec les totaux mensuels par entreprise et par catégorie de dépenses et leur évolution sur six mois](docs/screenshots/overview-en.png)

*L’application de bureau est disponible en anglais et en chinois simplifié. Les captures d’écran présentent des données fictives.*

<details>
<summary>Voir la boîte de réception et la vérification des factures</summary>

![Deux documents importés en attente de vérification dans la boîte de réception](docs/screenshots/inbox-en.png)

![Facture originale à côté des champs extraits à vérifier](docs/screenshots/review-en.png)

</details>

Commencez par le [guide de démarrage rapide de l’application de bureau en chinois](docs/quickstart.zh-CN.md). Pour un premier essai, utilisez des documents fictifs. Pour exécuter Billdesk à partir du code source, consultez les [instructions de configuration du service](#démarrer-le-service-partagé-à-partir-du-code-source). Pour partager un registre, consultez les [instructions de configuration du réseau de bureau](#ouvrir-lespace-de-travail-sur-le-réseau-du-bureau).

**La préversion communautaire [v0.5.0](CHANGELOG.md)** correspond au [build 11](mobile/pubspec.yaml) et est publiée sous [licence Apache 2.0](LICENSE). Cette préversion est distribuée uniquement sous forme de code source. Pour l’essayer en local, suivez les [instructions de compilation de l’application de bureau](#compiler-et-créer-un-paquet-sous-macos) ou [lancez le service](#démarrer-le-service-partagé-à-partir-du-code-source).

Lisez la page [Données et confidentialité](PRIVACY.md) avant de connecter un fournisseur ou de partager un registre. Si vous soupçonnez une vulnérabilité, utilisez la [procédure de signalement confidentiel](SECURITY.md). Pour toute autre modification, consultez le [guide de contribution](CONTRIBUTING.md).

## Paramètres de l’application de bureau et langue de l’interface

Ouvrez **Settings** en cliquant sur la roue dentée en haut à droite ou en appuyant sur **Command + ,** sous macOS ou sur **Ctrl + ,** sous Windows et Linux. L’application est disponible uniquement en chinois simplifié et en anglais. Dans **General**, choisissez Simplified Chinese ou English, puis sélectionnez le thème System, Light ou Dark. Par défaut, l’apparence suit celle du système d’exploitation. L’application de bureau enregistre ces préférences localement. Le menu représenté par un globe reste accessible sur l’écran de connexion et dans la boîte de réception mobile.

**Workspace connection** permet de tester une adresse locale ou celle du bureau avant de changer de connexion. **About Billdesk** affiche la version de l’application, le canal de mise à jour et le texte des licences. Les versions compilées localement sans flux de mises à jour indiquent l’état du canal. Les administrateurs peuvent gérer **Data and backups**, **Devices and sync**, **Recognition and AI**, **Invoice mailbox** et **Integrations**. Le service lit les identifiants Odoo dans ses variables d’environnement. Le contrôle de l’état d’Odoo valide ces paramètres localement sans contacter Odoo.

Au premier démarrage, Billdesk s’affiche en chinois simplifié. La page d’invitation, la page d’association du téléphone et l’espace de travail web facultatif comportent un sélecteur de langue. Le choix est mémorisé séparément pour chaque application et, dans le navigateur, pour chaque origine web. Dans l’espace de travail web, enregistrez vos modifications avant de changer de langue, car la page en cours sera rechargée.

Ce choix s’applique aux libellés de l’interface et aux messages du service pour lesquels une traduction existe. Les documents originaux, le texte reconnu, les noms des entreprises, les valeurs de classement enregistrées et les formats des feuilles de calcul restent inchangés.

## Données et sauvegardes

Lorsqu’il est exécuté à partir du code source, le service utilise `data/` par défaut. Au démarrage du serveur intégré, l’application de bureau utilise le dossier `billdesk-workspace` du répertoire de données des applications, sauf si la variable `BILLDESK_DATA` est définie. Le service ouvre un port d’écoute HTTPS distinct pour les téléphones sur l’interface de bouclage et à l’adresse réseau sélectionnée, même si le partage au bureau est désactivé.

La reconnaissance optique de caractères (OCR) de l’application de bureau s’exécute sur l’hôte du service. Si la fonction **AI fill** est activée et que vous la sollicitez, elle envoie le texte reconnu de la facture au fournisseur configuré. Le service enregistre la clé d’IA et le mot de passe de la boîte mail en clair dans des fichiers locaux `data/*.secret` en mode POSIX `0600`. Restreignez l’accès au compte de service et à ses fichiers.

Dans **Settings → Data and backups**, les administrateurs peuvent créer des instantanés SQLite chiffrés et restaurer certaines tables du registre. Ces instantanés excluent les fichiers d’identifiants distincts. Une copie intégrale du répertoire peut réunir la base de données en cours d’utilisation, les secrets en clair et la clé de sauvegarde. Consultez les [limites de la sauvegarde et de la restauration](PRIVACY.md#backup-and-recovery-boundaries).

## Réception des factures

Déposez un PDF, une photo ou une facture XML dans la boîte de réception. Le service lit directement le texte intégré aux PDF et les fichiers XML pris en charge. Il utilise l’OCR locale pour les documents numérisés. Il reconnaît les factures électroniques de TVA de Chine continentale, les factures commerciales en anglais ainsi que les factures et avoirs UBL conformes à Peppol BIS Billing 3. Les originaux OFD et les fichiers XML non reconnus restent consultables pour vérification. La prise en charge de Peppol se limite à l’importation de fichiers.

Vérifiez le total, la devise et la date d’émission de la facture avant de valider une dépense. Le montant payé et le solde figurent dans des champs distincts. Les dates et les devises ambiguës doivent être confirmées. Les devis, factures pro forma et avoirs sont exclus des dépenses courantes. Les originaux PDF et XML concordants sont réunis dans une même fiche. Toute divergence entre les originaux est signalée pour vérification. Le registre regroupe les totaux par devise et indique la devise sur chaque ligne exportée. L’intégration actuelle de création de factures fournisseurs en brouillon dans Odoo accepte uniquement le CNY.

### Attribution à un client et classement

Un administrateur peut ajouter des entreprises clientes à l’espace de travail partagé. Importez un fichier comme d’habitude ou sélectionnez un client avant l’importation ou la prise de vue. Billdesk compare l’acheteur et le vendeur aux entreprises du catalogue. Si l’acheteur correspond à un client, il s’agit d’un achat pour ce client. Si c’est le vendeur, il s’agit d’une vente. Lorsque plusieurs identités sont possibles ou que le résultat contredit le choix du client, la facture est soumise à vérification. La personne qui la vérifie peut consulter le motif et choisir explicitement l’entreprise à laquelle rattacher la facture.

Chaque facture est rattachée à une seule entreprise et comporte un sens d’opération, un type de document, une catégorie de dépense et, éventuellement, plusieurs étiquettes de projet. Les étiquettes permettent de regrouper les factures sans diviser ni multiplier leur montant. Lors de la vérification, un membre peut choisir de créer une règle pour le client, le fournisseur et le mot-clé de l’article sélectionnés. La règle applique la catégorie et les étiquettes corrigées aux prochaines factures correspondantes. Filtrez la boîte de réception ou le registre des factures vérifiées selon ces critères et exportez la sélection validée au format CSV ou Excel.

Les libellés des clients constituent des axes de classement au sein de l’espace de travail partagé existant. L’accès dépend de l’appartenance à l’espace de travail et de l’association des appareils. Un administrateur peut restreindre l’accès d’un membre à certaines entités juridiques (voir **Members**). Le connecteur de factures fournisseurs Odoo n’accepte une facture classée que s’il s’agit d’un achat de la société configurée dans Odoo.

## Organisation du dépôt

- Le [service de bureau](serve.py) fournit l’API locale commune aux clients Flutter. Les ressources du service dans `resources/` comprennent les traductions, la page d’association du téléphone et le guide d’invitation des membres. L’[ancienne interface de travail web](static/) est facultative.
- Les [scripts des pages Alibaba Cloud](browser/aliyun/) lisent les listes de factures, leurs détails et les PDF dans le navigateur connecté.
- L’[application Flutter](mobile/) regroupe l’interface de bureau pour macOS, Windows et Linux et les clients mobiles Android et iOS. Les exemples de factures communs aux différentes plateformes, lorsqu’ils sont fournis, se trouvent dans `mobile/assets/samples/`.
- Le [script de création du paquet de bureau](scripts/package_desktop.py) inclut le serveur dans le paquet. Le [script de vérification pour macOS](scripts/verify_macos_app.py) teste l’application ainsi préparée avec des données temporaires.

Excluez de l’archive du code source les espaces de travail locaux (`data/`), les poids des modèles OCR téléchargés (`models/`) et les versions mises en paquet (`releases/`).

## Licence

Billdesk est distribué sous [licence Apache, version 2.0](LICENSE). La police Barlow Condensed fournie est soumise à la [SIL Open Font License 1.1](mobile/assets/fonts/OFL.txt). Avant de distribuer une version, consultez les [mentions relatives aux composants tiers](THIRD_PARTY_NOTICES.md) pour connaître les vérifications à effectuer sur les dépendances, les bibliothèques natives et les modèles.

## Interface de bureau Flutter

L’application Flutter dans `mobile/` lance l’interface de travail native sous macOS, Windows et Linux tout en conservant la boîte de réception mobile d’origine sous iOS et Android.

- **Authentification.** L’application de bureau utilise des sessions de membre (`/api/auth/*`, `billdesk_session`). Les téléphones associés utilisent des jetons d’appareil distincts.
- **Cycle de vie du serveur.** Au démarrage, l’application de bureau teste l’URL configurée pour l’espace de travail (`http://127.0.0.1:8876` par défaut, modifiable avec `BILLDESK_DESKTOP_URL` ou le sélecteur d’espace de travail de l’application). Si un service Billdesk est déjà actif, elle le réutilise et ne l’arrête jamais à sa fermeture. Dans le cas contraire, pour une adresse de bouclage, elle recherche et lance `serve.py` depuis le répertoire `backend/` inclus dans le paquet (ou depuis la racine du dépôt en développement). À la fermeture, elle arrête uniquement le processus enfant qu’elle a lancé.
- **Distribution locale.** Par défaut, les paquets de bureau locaux n’utilisent aucun flux de mises à jour en ligne. Pour simuler localement des mises à jour signées avec une paire de clés de test jetable et un flux local, utilisez `scripts/rehearse_local_update.py`.

### Modes de fonctionnement de l’application de bureau et du service partagé

| Installation | Démarrage | Affichage dans le navigateur à l’adresse de l’espace de travail |
| --- | --- | --- |
| Application de bureau autonome | Ouvrez Billdesk. Au premier lancement, l’application démarre le service intégré et lit elle-même son code de configuration. | Instructions de connexion à l’application de bureau et bouton de copie des invitations destinées aux membres |
| Service existant au bureau ou en local | Exécutez `serve.py` séparément et connectez-vous depuis l’application de bureau. | Ancienne interface web si ses fichiers sont installés, ou guide d’invitation avec `BILLDESK_LEGACY_WEB=0` |
| Application de bureau avec compatibilité navigateur | Ajoutez `--legacy-web` aux arguments de `scripts/package_desktop.py` lors de la création du paquet. | Ancienne interface web, y compris la connexion et l’activation dans le navigateur |

Choisissez le paquet de compatibilité pour les utilisateurs qui dépendent encore du navigateur. Le paquet par défaut exclut `static/`. Pour réactiver l’interface web, utilisez une version contenant ces fichiers et retirez `BILLDESK_LEGACY_WEB=0` de l’environnement du service. Appliquez ce réglage au processus qui exécute `serve.py`. Lorsqu’elle réutilise un service existant, l’application conserve sa configuration intacte. Gardez le même répertoire de données de l’espace de travail lorsque vous changez de mode.

Ce changement préserve l’API locale, le point d’écoute HTTPS du bureau, les autorisations et le point d’écoute distinct des téléphones. L’appareil photo du téléphone permet toujours d’ouvrir la page d’association. En développement, `BILLDESK_AUTOSTART=0` limite l’application de bureau aux services déjà actifs.

Le développement des nouveaux processus de travail se fait sous Flutter. Pendant la transition, continuez à assurer la compatibilité et à appliquer les correctifs de sécurité de l’ancienne interface web. La vérification sur ordinateur couvre les coordonnées de l’acheteur et du fournisseur, les identifiants fiscaux, le type de document, le sous-total, le montant payé, le solde et les six catégories de dépenses. La vérification par lot permet de confirmer chaque entreprise individuellement et d’utiliser la liste commune des types de factures. Le sélecteur de fichiers de l’application de bureau accepte plusieurs fichiers. Avant de retirer l’interface web, examinez les différences qui subsistent concernant le glisser-déposer dans le navigateur et la consultation de plusieurs originaux directement dans la page.

<a name="build-and-package-on-macos-arm64--built-and-verified"></a>

### Compiler et créer un paquet sous macOS

Pour compiler localement sur Apple Silicon, commencez par suivre les [instructions de configuration à partir du code source](#démarrer-le-service-partagé-à-partir-du-code-source) pour créer `.venv` et télécharger les modèles. Installez Flutter, Xcode, `uv` et une version autonome et déplaçable de Python 3.11 (`uv python install 3.11 --python-preference only-managed`). Exécutez les commandes depuis la racine du dépôt en vérifiant que le chemin de destination `releases/macos/Billdesk.app` est libre. Avant toute redistribution du paquet local obtenu, il faut [examiner les bibliothèques natives et les modèles](THIRD_PARTY_NOTICES.md#findings-from-a-local-macos-preview).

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

`--macos-pkg` crée également un paquet local pour le programme d’installation de macOS, avec pour destination `/Applications/Billdesk.app`. Seul le paquet applicatif est préparé pour l’installation. Le paquet d’installation n’est pas signé et l’application porte une signature ad hoc locale. Omettez cette option pour créer uniquement l’application.

Réservez cette version à un usage local. La procédure distincte de distribution pour macOS utilise `--public-opencv` avec un environnement d’exécution figé. Consultez la [liste de contrôle avant publication](docs/release-checklist.md#macos-apple-silicon-installer) pour les étapes d’inventaire, de contrôle des licences et de vérification.

L’interpréteur intégré se trouve dans `Contents/Resources/backend/runtime/bin/`. Vérifiez la signature et le démarrage sur le système cible. En développement, utilisez `BILLDESK_PYTHON`, `BILLDESK_BACKEND_DIR`, `BILLDESK_MODELS` ou `BILLDESK_DATA` pour remplacer les chemins détectés automatiquement.

### Versions autonomes pour Windows et Linux

Compilez sur le système d’exploitation cible avec Flutter et `uv`. Depuis la racine du dépôt, exécutez `uv python install 3.11` pour obtenir un interpréteur autonome. Préparez le répertoire `models/` à l’aide du [script de configuration des modèles](setup_models.py). Les options `--build-runtime --models models` incluent Python et les modèles OCR hors ligne dans le paquet de bureau. Vérifiez séparément la version de chaque plateforme cible avant de la distribuer.

- **Windows x64.** Installez Visual Studio avec la charge de travail Desktop development with C++ et CMake. Exécutez ces commandes dans PowerShell.

  ```powershell
  Set-Location mobile
  flutter build windows --release
  Set-Location ..
  uv run --no-project --python 3.11 python scripts/package_desktop.py --platform windows --app mobile/build/windows/x64/runner/Release --build-runtime --models models
  ```

  Sous Windows, vérifiez le programme d’installation natif ou le paquet applicatif, ainsi que le démarrage et l’arrêt du serveur.

- **Linux.** Installez les en-têtes de développement de GTK 3 (`libgtk-3-dev`), Clang, CMake, Ninja et `pkg-config`. Sur ARM64, l’outil de création du paquet ajoute une source de paquets wheel PaddlePaddle pour processeur (CPU) à l’environnement d’exécution intégré.

  ```sh
  cd mobile && flutter build linux --release && cd ..
  python3 scripts/package_desktop.py \
    --platform linux \
    --app mobile/build/linux/x64/release/bundle \
    --build-runtime \
    --models models
  ```
  (Sur les hôtes Linux ARM64, remplacez `x64` par `arm64`.)

## Démarrer le service partagé à partir du code source

Pour exécuter le service séparément en développement ou dans le cadre d’une installation au bureau, utilisez Python 3.11. Les commandes suivantes s’exécutent dans un shell POSIX. L’installation télécharge les dépendances ainsi que les modèles de détection et de reconnaissance PP-OCRv5.

```sh
python3.11 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
.venv/bin/python setup_models.py
```

Lancez le service depuis la racine du dépôt. En développement, choisissez pour `BILLDESK_DATA` un répertoire que vous pourrez supprimer après les essais, définissez `BILLDESK_LAN_IP=127.0.0.1` et vérifiez que les ports sont libres.

```sh
.venv/bin/python serve.py
```

Ouvrez l’application de bureau Flutter. Sur l’écran de connexion, utilisez **Connection settings** pour vous connecter à un autre poste de travail en HTTPS. Si le service a été lancé séparément, copiez le code de configuration contenu dans `bootstrap.token` dans le répertoire de données du service, puis créez le compte administrateur avec une adresse électronique professionnelle et un mot de passe. L’application de bureau ne renseigne automatiquement ce champ que pour un service local qu’elle a elle-même démarré. Gardez le code confidentiel. Le service le supprime une fois la configuration terminée.

Le domaine de l’adresse électronique de l’administrateur devient celui de l’espace de travail. Dans **Members**, saisissez l’adresse professionnelle d’un collègue et sélectionnez **Invite from my work email** pour ouvrir un brouillon dans votre application de messagerie par défaut. Le destinataire, l’objet et le lien d’activation à usage unique sont déjà renseignés. Choisissez votre compte professionnel comme expéditeur et envoyez le message. Si vous utilisez une messagerie web sans application de messagerie par défaut, vous pouvez y copier le message. L’envoi de cette invitation ne nécessite aucune configuration SMTP dans Billdesk.

L’invitation expire au bout de 72 heures. Sur l’écran de connexion de l’application de bureau, ouvrez **Connection settings** pour sélectionner l’adresse de l’espace de travail figurant dans l’invitation. Choisissez **Activate with link**, collez le lien complet, vérifiez l’adresse électronique et définissez un mot de passe. L’application vérifie l’adresse de l’espace de travail avant d’envoyer le jeton. La désactivation d’un membre révoque ses sessions de connexion à l’espace de travail. Ses téléphones associés perdent également l’accès à cet espace. Gérez les identifiants propres à chaque appareil dans **Settings → Devices and sync**.

Dans **Members**, utilisez **Assigned entities** pour contrôler les accès. L’option par défaut est **All entities**. Choisissez **Selected entities** pour limiter l’accès à certaines entreprises et, si nécessaire, activez **Allow access to unassigned invoices**. Ces restrictions s’appliquent à la file de vérification, aux exportations, aux synthèses mensuelles, à l’état d’Odoo et au journal de la boîte mail. Un fichier déposé et attribué à une autre entreprise reste accessible dans l’espace de travail aux collègues autorisés. Les administrateurs disposent d’un accès intégral. La fusion d’un client avec un autre transfère ses autorisations d’accès au client cible. La suppression d’un client supprime ces autorisations.

Un téléphone associé hérite des droits du membre auquel il est lié. Un téléphone associé selon l’ancienne procédure et non rattaché à un membre conserve des droits de lecture étendus. Il peut envoyer des fichiers et enregistrer des brouillons, mais ne peut pas les valider. Rattachez-le à un membre ou révoquez son accès dans **Settings → Devices and sync**.

Une fois connecté, sélectionnez des PDF ou des images dans la boîte de réception. Vérifiez les champs affichés à côté de chaque original et validez la facture pour l’inclure dans l’exportation Excel. Utilisez des reçus fictifs pour les essais. La taille de chaque fichier est limitée à 20 Mo. Sur ordinateur, les PDF peuvent compter jusqu’à 25 pages. Le texte intégré aux PDF est lu localement. Les documents numérisés et les photos sont traités par les modèles PaddleOCR locaux.

### Ouvrir l’espace de travail sur le réseau du bureau

Pour partager un registre avec d’autres clients de bureau, configurez un nom DNS interne pour l’ordinateur hôte et un certificat TLS reconnu par les autres postes. Vos collègues saisissent l’adresse HTTPS du bureau dans **Connection settings** dans l’application de bureau. Remplacez le nom d’hôte et les chemins des fichiers de certificat et de clé de l’exemple ci-dessous.

```sh
BILLDESK_WEB_ORIGIN=https://ledger.example.com:8878 \
BILLDESK_WEB_CERT=/path/to/certificate-chain.pem \
BILLDESK_WEB_KEY=/path/to/private-key.pem \
.venv/bin/python serve.py
```

Le service écoute sur l’interface du réseau local sélectionnée et sur le port indiqué dans `BILLDESK_WEB_ORIGIN`. Si l’ordinateur possède plusieurs interfaces réseau, définissez `BILLDESK_LAN_IP` sur l’adresse de celle du bureau. Autorisez l’accès à ce port depuis le réseau du bureau. L’API de bureau sur l’interface de bouclage et le point d’écoute des téléphones utilisent des ports distincts. Utilisez l’URL du bureau pour inviter vos collègues.

## Brouillons de factures fournisseurs dans Odoo 18

Un membre connecté à l’espace de travail peut envoyer une facture validée en CNY à une instance auto-hébergée d’Odoo 18 Community pour y créer un seul brouillon de facture fournisseur (`account.move`, `in_invoice`). Le connecteur lit les données de référence existantes et crée ce brouillon. Il ne comptabilise, ne modifie et ne supprime aucune facture. Il ne crée ni société, ni fournisseur, ni taxe, ni compte, ni journal. Cette API n’est pas accessible depuis les téléphones associés.

Testez le [connecteur](odoo_vendor_bills.py) sur une base de données Odoo jetable avant de l’utiliser avec des données comptables. En cas de perte de la réponse, vérifiez le brouillon existant et l’état de l’envoi avant de réessayer.

### Limites

- Le connecteur cible Odoo 18 Community en auto-hébergement via XML-RPC. L’URL est celle de la racine du site. Le connecteur appelle `/xmlrpc/2/common` et `/xmlrpc/2/object`. Odoo Online et les autres versions majeures ne sont pas pris en charge.
- Le connecteur accepte une seule taxe exprimée en pourcentage du montant hors taxes et arrondit au centième (0,01), les valeurs à mi-chemin étant arrondies vers le haut. Pour un montant net de 100,00 à 6 %, la taxe est de 6,00 et le total de 106,00. Le connecteur relit le brouillon créé et exige que les valeurs concordent.
- Les taxes incluses dans le prix, groupées, composées, fixes, calculées par division ou fractionnées sont refusées. Un champ de taxe vide est également refusé. Saisissez `0.00` ou le montant connu de la taxe avant l’envoi. La saisie explicite de `0.00` crée une ligne sans taxe.
- La devise de la société doit être le CNY, actif et configuré avec un arrondi à 0,01. Le fournisseur doit déjà exister sous ce nom exact, avoir le statut de fournisseur et n’avoir aucune position fiscale.
- Si plusieurs journaux d’achats existent, `BILLDESK_ODOO_PURCHASE_JOURNAL` est obligatoire. S’il existe plus de huit taxes sur les achats, `BILLDESK_ODOO_PURCHASE_TAX` doit contenir le nom exact d’une seule taxe.
- À chaque nouvel envoi d’une même facture, le connecteur vérifie le marqueur Billdesk et l’identifiant Odoo enregistré. Il recherche aussi une facture fournisseur existante portant le même numéro pour le même fournisseur. Examinez les conflits et les modifications distantes dans Odoo. La comptabilisation reste manuelle.

### Accès

Utilisez un compte utilisateur Odoo dédié déjà présent dans la société cible. Ce compte doit pouvoir consulter la société, la devise CNY, le fournisseur, le compte de charges, le journal d’achats, la taxe sur les achats et les lignes de répartition des taxes sur les factures. Il doit aussi pouvoir créer un brouillon de facture fournisseur. Conservez sa clé d’API uniquement dans l’environnement du processus serveur.

Les routes Billdesk suivantes nécessitent une session de membre.

- `GET /api/odoo/vendor-bills?doc_id=1&doc_id=2` consulte l’état des envois pour un maximum de 200 identifiants.
- `POST /api/odoo/vendor-bills` avec `{"doc_ids": [1, 2]}` envoie les brouillons pour un maximum de 10 identifiants.

### Environnement

Définissez ces variables pour le processus qui exécute `serve.py`. Remplacez les valeurs fictives de l’exemple. Fournissez la clé d’API au moyen de la configuration protégée du processus. HTTPS est obligatoire, sauf sur l’interface de bouclage (`http://127.0.0.1:8069`, `http://localhost` ou `http://[::1]:8069`). N’incluez dans l’URL ni nom d’utilisateur, ni clé, ni chaîne de requête, ni chemin `/xmlrpc`. Le délai d’attente, facultatif, peut aller de 3 à 30 secondes. Il est fixé à 15 secondes par défaut.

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

Vous pouvez omettre `BILLDESK_ODOO_PURCHASE_TAX` et `BILLDESK_ODOO_PURCHASE_JOURNAL` si Odoo contient une seule taxe sur les achats correspondant aux critères et un seul journal d’achats.

### Envoyer un brouillon

1. Dans Odoo, vérifiez la société, la devise CNY, le fournisseur, le compte de charges, le journal d’achats et la présence d’une seule taxe exprimée en pourcentage du montant hors taxes.
2. Dans Billdesk, vérifiez le fournisseur, le numéro de facture, la date, la description, le montant toutes taxes comprises et la taxe avant de valider la facture en CNY. Si vous avez confirmé que la taxe est nulle, saisissez explicitement zéro.
3. Quittez Billdesk si l’application utilise un serveur local qu’elle a elle-même démarré.
4. Exportez les variables et lancez `serve.py`. Ouvrez ensuite Billdesk. L’application réutilise le service à l’adresse `http://127.0.0.1:8876` et n’arrête pas ce processus à sa fermeture.
5. Envoyez la facture depuis une session de membre. Si la réponse se perd, rapprochez le brouillon dans Odoo de la facture envoyée avant de réessayer. Vérifiez et comptabilisez le brouillon dans Odoo.

### Serveur intégré au paquet

Lorsqu’elle démarre son serveur, l’application de bureau lui transmet une copie de son propre environnement de processus et y ajoute `BILLDESK_DATA`, les ports et les chemins des caches. Les variables exportées dans un terminal peuvent manquer lors d’un lancement depuis le Finder ou le menu Démarrer. Privilégiez le lancement séparé de `serve.py` décrit ci-dessus pour que l’application réutilise un processus disposant déjà des variables Odoo.

Configurez ce processus pour qu’il utilise le même registre. L’application fournie en paquet utilise `BILLDESK_DATA` si cette variable est définie. Sinon, elle utilise le répertoire de données d’application `billdesk-workspace`. Une copie de travail du code source utilise le dossier `data/` situé à côté de `serve.py`.

Pour démarrer manuellement un serveur intégré, utilisez l’interpréteur de votre plateforme en prenant comme répertoire de travail le dossier `backend` fourni dans le paquet.

```sh
# macOS: Billdesk.app/Contents/Resources/backend
./runtime/bin/python3.11 -B serve.py
# Linux: <bundle>/backend
./runtime/bin/python3.11 -B serve.py
# Windows: <bundle>\backend
.\runtime\python.exe -B serve.py
```

Exportez d’abord les mêmes variables `BILLDESK_ODOO_*` et faites pointer `BILLDESK_DATA` vers le répertoire de l’espace de travail existant. N’inscrivez aucun secret dans le paquet applicatif.

Vérifiez le connecteur depuis une copie de travail du code source.

```sh
.venv/bin/python -m unittest discover -s tests -p test_odoo_vendor_bills.py
```

## Sources des factures

Ouvrez **Sources** dans l’espace de travail de l’application de bureau. Sous **Online platforms**, choisissez **Alibaba Cloud** ou **Mail intake**. Sous **Files and devices**, utilisez **Intake folder** ou **Local files**. Les administrateurs peuvent également associer un téléphone. Dans la boîte de réception et le registre des factures vérifiées, **All sources** permet de filtrer les documents selon l’origine d’importation enregistrée pour chacun d’eux.

Le [catalogue des sources Flutter](mobile/lib/desktop/desktop_sources.dart) répertorie les intégrations de l’application de bureau. Dans l’ancienne interface web, le [catalogue des sources](static/sources.js) enregistre chaque panneau à l’adresse `#sources/<key>`. Chaque fournisseur en ligne supplémentaire fournit son propre panneau et son propre contrôleur pour gérer la connexion, l’affichage de la liste et le téléchargement. Le contrôleur reçoit `setActive(true)` lorsque l’utilisateur ouvre cette source et `setActive(false)` lorsqu’il la quitte. Les entrées de dépôt de fichiers et d’association appellent directement les actions existantes de l’espace de travail.

## Dossier de dépôt fixe des factures

Ouvrez **Intake folder** pour consulter ou copier le chemin exact du dossier situé sous le répertoire de données du service. Une application productrice peut y déposer un fichier PDF, XML, OFD ou ZIP dont la création est terminée. Pour effectuer un dépôt atomique, exécutez la commande suivante sur l’hôte du service.

```sh
.venv/bin/python invoice_drop.py --workspace "/path/to/workspace" "/path/to/download.zip"
```

L’outil de dépôt prépare le fichier dans un emplacement privé et ne rend son nom définitif visible qu’une fois l’écriture terminée. Si ce nom existe déjà, il vérifie que les contenus sont identiques. L’application de bureau surveille ce dossier tant que l’onglet correspondant est visible. Sélectionnez les originaux souhaités et cliquez sur **Import selected** pour les soumettre à vérification. Les originaux restent dans le dossier de dépôt. La liste Alibaba Cloud propose aussi **Export to intake folder** pour les originaux sélectionnés. Lorsque les lignes de commande visibles sur le site officiel couvrent l’intégralité de la facture, cette action regroupe le PDF et la ventilation mensuelle de ces lignes dans une même archive.

La taille des PDF est limitée à 20 Mo. Les archives ZIP peuvent contenir jusqu’à 80 Mo de données décompressées. Un fichier CSV facultatif encodé en UTF-8 et placé à la racine du ZIP peut fournir la ventilation de la facturation. Respectez exactement le nom de fichier et les en-têtes définis par `MANIFEST` et `COLUMNS` dans [invoice_drop.py](invoice_drop.py). Chaque ligne renvoie à une facture de cette archive ZIP. L’émetteur, la date d’émission et le montant toutes taxes comprises doivent correspondre à ceux du PDF. Les périodes de facturation manquantes restent indéterminées. Les ventilations vérifiées apparaissent dans le détail de la vérification ainsi que dans une feuille de calcul distincte lors de l’exportation des factures validées.

## Sélectionner des factures Alibaba Cloud

Installez `agent-browser` et Chrome ou Chromium sur l’hôte du service. Dans l’application de bureau Flutter, choisissez **Sources → Alibaba Cloud** pour ouvrir la liste des factures. Le navigateur conserve la session authentifiée d’Alibaba Cloud. Pour effectuer des recherches par mois ou obtenir des suggestions de vérification en local, exécutez Ollama avec `qwen3:4b` sur l’hôte du service.

### Importer des factures émises

Demandez d’abord l’émission des factures dans la console Alibaba Cloud. Billdesk utilise la session ouverte dans la console pour récupérer les originaux émis.

| Étape | Action de l’utilisateur | Fonctionnement de l’espace de travail |
| --- | --- | --- |
| Connexion | Choisissez **Connect to Alibaba Cloud**. Si vous y êtes invité, connectez-vous au bon compte et effectuez la vérification dans la fenêtre Chrome du site officiel. | Détecte le retour après connexion et charge la liste une seule fois. Les changements de page et la consultation des détails s’effectuent dans des onglets en arrière-plan. |
| Recherche | Parcourez les pages ou indiquez un seul mois d’émission avec **Search with local Qwen**. | Lit le tableau officiel et ses détails à l’aide de scripts du navigateur. La recherche par mois envoie le texte de la recherche et le contexte calendaire à l’instance locale de Qwen. L’espace de travail utilise le mois civil renvoyé pour filtrer les dates d’émission vérifiées sur l’ensemble des pages. |
| Sélection et dépôt | Cochez les lignes souhaitées. Choisissez **Import selected** pour envoyer les factures dans la boîte de réception pour vérification ou **Export to intake folder** pour préparer les originaux en vue d’une importation ultérieure. | Récupère et vérifie les PDF sélectionnés. Pour importer les fichiers mis en attente, ouvrez **Intake folder** et choisissez **Import selected** le moment venu. Lors d’une importation directe, **Invoice record only** enregistre la fiche visible et une capture d’écran de la source. |
| Vérification | Ouvrez **Inbox**, comparez les champs à l’original, puis choisissez **Confirm review**. | Le service vérifie localement le texte et les montants. Les suggestions locales et la fonction facultative **AI fill** faisant appel à un fournisseur suivent [des circuits de données différents](PRIVACY.md#when-data-moves). La personne qui effectue la vérification décide des valeurs à valider. |
| Exportation | Choisissez **Export Excel** après la vérification. | Exporte le registre vérifié en CNY et, si elle est disponible, la ventilation vérifiée par mois de consommation. Une facture peut couvrir un mois différent de celui de son émission. |

**Imported · View** ouvre la fiche existante du registre. Elle apparaît dans **Inbox** en attente de vérification, puis dans **Reviewed ledger** une fois validée. En cas d’erreur de téléchargement ou de vérification, la nouvelle ligne reste cochée pour permettre une nouvelle tentative.

Pour une photo ou un PDF constitué uniquement d’images, utilisez la boîte de réception de l’application de bureau. Les pages qui contiennent trop peu de texte intégré déclenchent le traitement local par PaddleOCR. L’appareil photo du téléphone utilise la reconnaissance de texte sur l’appareil. Le navigateur lit directement le tableau officiel des factures.

## Connecter le téléphone

Connectez le téléphone sur lequel s’exécute Billdesk et l’ordinateur de l’espace de travail au même réseau de confiance. Sur l’ordinateur, ouvrez **Settings → Devices and sync → Manage phones** et sélectionnez le membre à associer. Sur le téléphone, choisissez **Connect to workbench → Scan to pair**. Scannez le code QR ou sélectionnez son image dans la galerie du téléphone. La lecture du code et la saisie manuelle utilisent la même invitation à usage unique, valable cinq minutes. Gardez confidentiels le lien, le code et l’image du code QR.

L’application photo du système peut également ouvrir le lien du code QR dans un navigateur. Copiez l’invitation, ouvrez Billdesk, appuyez sur **Paste pairing link**, vérifiez l’adresse et confirmez. L’ouverture de la page ne consomme pas l’invitation. Si le navigateur affiche un avertissement concernant le certificat local, scannez le code dans Billdesk, qui vérifie l’empreinte du certificat. Après un changement de réseau, redémarrez le service pour que les nouvelles invitations affichent son adresse actuelle.

Un téléphone associé envoie les nouveaux originaux photographiés et les champs issus de l’OCR à la boîte de réception partagée. Dans le menu mobile, vous pouvez sélectionner pour envoi des factures initialement créées hors ligne dans la boîte de réception autonome. Le téléphone recherche les changements tant que la boîte de réception partagée est ouverte. La base de données partagée contrôle les versions successives des données de vérification et compare les empreintes des fichiers. Le registre exporte les factures vérifiées dans leur devise d’origine.

Les téléphones associés utilisent TLS, l’épinglage du certificat et un jeton d’appareil révocable. Révoquez l’accès d’un téléphone dans **Settings → Devices and sync**. Les originaux déjà téléchargés restent sur le téléphone. La base de données et l’identité de l’espace de travail résident dans le répertoire de données du service. Pour sélectionner une autre interface réseau, définissez `BILLDESK_LAN_IP` sur son adresse IPv4 locale avant de démarrer le service.

## Contribuer

Consultez le [guide de contribution](CONTRIBUTING.md) pour les consignes relatives aux branches, aux tests et aux demandes de fusion. Utilisez des exemples fictifs et effectuez les [vérifications de développement](#vérifications-de-développement) pertinentes. Pour les signalements confidentiels, suivez les instructions de [SECURITY.md](SECURITY.md). L’équipe de maintenance peut consulter le [guide de publication du code source](docs/source-publication.md) et la [liste de contrôle avant publication](docs/release-checklist.md).

## Vérifications de développement

Après avoir installé les dépendances Python, lancez la suite de tests de l’application de bureau depuis la racine du dépôt. Les tests des factures dans le navigateur utilisent agent-browser et Chrome ou Chromium. Le test d’invitation ouvre une fenêtre de rédaction de courriel isolée dans Firefox piloté par Playwright. Installez ce navigateur avec `.venv/bin/python -m playwright install firefox` pour inclure ce test.

```sh
.venv/bin/python -m unittest discover -s tests
node --test tests/*.test.mjs
```

Exécutez les vérifications Flutter des applications mobile et de bureau depuis `mobile/`.

```sh
flutter pub get
flutter analyze
flutter test
```

Revenez à la racine du dépôt et exécutez les tests de bout en bout de l’application de bureau macOS en environnement isolé, avec des registres temporaires, des ports éphémères et les exemples fournis.

```sh
.venv/bin/python scripts/verify_macos_app.py --app releases/macos/Billdesk.app
cd mobile && BILLDESK_BACKEND_DIR="$PWD/.." BILLDESK_PYTHON="$PWD/../.venv/bin/python" BILLDESK_MODELS="$PWD/../models" flutter test integration_test/desktop_e2e_test.dart -d macos
```

La simulation facultative de mise à niveau nécessite un paquet applicatif distinct de la version `0.4.1`. Remplacez le chemin ci-dessous par celui de ce paquet.

```sh
.venv/bin/python scripts/rehearse_local_update.py --app /path/to/0.4.1/Billdesk.app
```
