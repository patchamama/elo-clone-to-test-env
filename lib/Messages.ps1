# Translations of the messages that jobs report (progress, log, verification). The code writes Spanish; each entry
# is a regular expression on the Spanish text with its English and German form ($1, $2... are the captured parts).
# Messages without an entry stay in Spanish.
$script:MessageTable = @(
    # progress and log: export
    @('^Preparando el paquete (.+)$', 'Preparing package $1', 'Paket $1 wird vorbereitet'),
    @('^Paquete: (.+)$', 'Package: $1', 'Paket: $1'),
    @('^Conectado a la base de datos de origen$', 'Connected to the source database', 'Mit der Quelldatenbank verbunden'),
    @('^Conectado: (.+)$', 'Connected: $1', 'Verbunden: $1'),
    @("^Copiando la base de datos '(.+)' \((\d+) MB\)\.\.\.$", "Copying database '`$1' (`$2 MB)...", "Datenbank '`$1' wird kopiert (`$2 MB)..."),
    @("^Copiando la base de datos '(.+)'$", "Copying database '`$1'", "Datenbank '`$1' wird kopiert"),
    @("^  '(.+)' lista: (.+) MB en (\d+) s$", "  '`$1' done: `$2 MB in `$3 s", "  '`$1' fertig: `$2 MB in `$3 s"),
    @('^Buscando los documentos de sistema.*$', 'Looking for the system documents (scripts, forms, configuration)', 'Systemdokumente werden gesucht (Skripte, Formulare, Konfiguration)'),
    @('^  (\d+) archivos en los árboles de sistema$', '  $1 files in the system trees', '  $1 Dateien in den Systembäumen'),
    @('^Copiando (\d+) archivos de sistema$', 'Copying $1 system files', '$1 Systemdateien werden kopiert'),
    @('^Copiando archivos de sistema: (\d+) de (\d+)$', 'Copying system files: $1 of $2', 'Systemdateien werden kopiert: $1 von $2'),
    @('^  (\d+) de (\d+) archivos\.\.\.$', '  $1 of $2 files...', '  $1 von $2 Dateien...'),
    @("^Copiando (\d+) archivos de '(.+)' desde el contenedor (.+)$", "Copying `$1 files of '`$2' from container `$3", "`$1 Dateien von '`$2' werden aus Container `$3 kopiert"),
    @('^Archivos de sistema copiados: (\d+) \((.+) MB\)\. Sin archivo: (\d+)$', 'System files copied: $1 ($2 MB). Without file: $3', 'Systemdateien kopiert: $1 ($2 MB). Ohne Datei: $3'),
    @('^Comprimiendo el paquete.*$', 'Compressing the package (.zip)', 'Paket wird komprimiert (.zip)'),
    @('^Exportación terminada$', 'Export finished', 'Export abgeschlossen'),
    # import
    # import: test preparation (ELO OpS-Letter 9) and references to production
    @('^Preparando las bases de datos como sistema de test.*$', 'Preparing the databases as a test system (ELO OpS-Letter 9)', 'Datenbanken werden als Testsystem vorbereitet (ELO OpS-Letter 9)'),
    @('^\s*elodmopt: (\d+) opciones de instancias de producción quitadas$', 'elodmopt: $1 options of production instances removed', 'elodmopt: $1 Optionen von Produktionsinstanzen entfernt'),
    @('^\s*elodmopt: servidor de backup desactivado$', 'elodmopt: backup server switched off', 'elodmopt: Backup-Server abgeschaltet'),
    @('^\s*eloixopt: (\d+) opciones de instancias de producción quitadas.*$', 'eloixopt: $1 options of production instances removed (the Server Setup creates them again)', 'eloixopt: $1 Optionen von Produktionsinstanzen entfernt (das Server Setup legt sie neu an)'),
    @("^\s*iSearch: índice '(.*)' -> '(.+)'$", "iSearch: index '`$1' -> '`$2'", "iSearch: Index '`$1' -> '`$2'"),
    @('^\s*profileopts: (\d+) direcciones de producción quitadas \(ELOwf, Analytics\)(; (\d+) del destino conservadas)?$', 'profileopts: $1 production addresses removed (ELOwf, Analytics)$2', 'profileopts: $1 Produktionsadressen entfernt (ELOwf, Analytics)$2'),
    @('^\s*report: (\d+) filas del registro de actividad borradas$', 'report: $1 rows of the activity log deleted', 'report: $1 Zeilen des Aktivitätsprotokolls gelöscht'),
    @('^\s*amoptions: (\d+) opciones de instancias de producción quitadas$', 'amoptions: $1 options of production instances removed', 'amoptions: $1 Optionen von Produktionsinstanzen entfernt'),
    @('^\s*amoptions: carpeta de datos del Access Manager -> (.+)$', 'amoptions: data folder of the Access Manager -> $1', 'amoptions: Datenordner des Access Managers -> $1'),
    @('^Buscando referencias a los servidores de producción$', 'Looking for references to the production servers', 'Verweise auf die Produktionsserver werden gesucht'),
    @('^Siguen nombrando a producción \((.+)\): (\d+) opciones y (\d+) archivos de sistema\. Revísalos antes de usar el test\.$', 'Still naming production ($1): $2 options and $3 system files. Check them before using the test.', 'Nennen noch Produktion ($1): $2 Optionen und $3 Systemdateien. Vor der Nutzung des Tests prüfen.'),
    @('^Sin referencias a los servidores de producción \((.+)\)$', 'No references to the production servers ($1)', 'Keine Verweise auf die Produktionsserver ($1)'),
    @('^Destino: (.+)$', 'Target: $1', 'Ziel: $1'),
    @('^Paquete verificado \(SHA-256\)$', 'Package verified (SHA-256)', 'Paket geprüft (SHA-256)'),
    @("^Parando los servicios de ELO de (la instancia )?'(.+)'(\.\.\.)?$", "Stopping the ELO services of '`$2'", "ELO-Dienste von '`$2' werden gestoppt"),
    @("^Restaurando el Access Manager (en )?'(.+)'(\.\.\.)?$", "Restoring the Access Manager '`$2'", "Access Manager '`$2' wird wiederhergestellt"),
    @("^Restaurando el repositorio (en )?'(.+)'(\.\.\.)?$", "Restoring the repository '`$2'", "Repository '`$2' wird wiederhergestellt"),
    @("^La base de datos existente '(.+)' se ha renombrado a '(.+)'$", "The existing database '`$1' was renamed to '`$2'", "Die vorhandene Datenbank '`$1' wurde in '`$2' umbenannt"),
    @('^La intercalación del origen \((.+)\) no existe en el destino; se usa la del servidor$', 'The source collation ($1) does not exist on the target; the server default is used', 'Die Sortierung der Quelle ($1) gibt es im Ziel nicht; die des Servers wird verwendet'),
    @('^Anonimizando (\d+) usuarios$', 'Anonymizing $1 users', '$1 Benutzer werden anonymisiert'),
    @('^Fijando la contraseña de (\d+) usuarios\.\.\.$', 'Setting the password of $1 users...', 'Kennwort von $1 Benutzern wird gesetzt...'),
    @('^Usuarios: (\d+) contraseñas, (\d+) e-mails quitados$', 'Users: $1 passwords, $2 e-mails removed', 'Benutzer: $1 Kennwörter, $2 E-Mails entfernt'),
    @('^Verificado: los (\d+) usuarios entran con la contraseña indicada y ninguno tiene e-mail$', 'Verified: all $1 users log in with the given password and none has an e-mail', 'Geprüft: alle $1 Benutzer melden sich mit dem Kennwort an, keiner hat eine E-Mail'),
    @('^Contraseña del destino conservada para: (.+)$', 'Target password kept for: $1', 'Kennwort des Ziels behalten für: $1'),
    @('^Se conservan del destino: (\d+) opciones del Access Manager \(licencia, claves, URLs\) y la contraseña de (.+)$', 'Kept from the target: $1 Access Manager options (license, keys, URLs) and the password of $2', 'Vom Ziel behalten: $1 Access-Manager-Optionen (Lizenz, Schlüssel, URLs) und das Kennwort von $2'),
    @('^Se conservan las rutas de almacenamiento del destino: (.+)$', 'Storage paths of the target kept: $1', 'Ablagepfade des Ziels behalten: $1'),
    @('^Opciones del Indexserver de la instalación de destino conservadas: (\d+).*$', 'Indexserver options of the target installation kept: $1 (URLs, folders, iSearch, Textreader, service account)', 'Indexserver-Optionen der Zielinstallation behalten: $1 (URLs, Ordner, iSearch, Textreader, Dienstkonto)'),
    @("^Ruta '(.+)': (.+) -> (.+) \(la del destino\)$", "Path '`$1': `$2 -> `$3 (the target's)", "Pfad '`$1': `$2 -> `$3 (der des Ziels)"),
    @("^Ruta '(.+)': (.+) -> (.+)$", "Path '`$1': `$2 -> `$3", "Pfad '`$1': `$2 -> `$3"),
    @("^Copiando (\d+) archivos de la ruta '(.+)'$", "Copying `$1 files of path '`$2'", "`$1 Dateien des Pfads '`$2' werden kopiert"),
    @("^Copiando (\d+) archivos de '(.+)' (al contenedor|a) (.+?)(\.\.\.)?$", "Copying `$1 files of '`$2' to `$4", "`$1 Dateien von '`$2' werden nach `$4 kopiert"),
    @('^  copiados \(propietario (.+)\)$', '  copied (owner $1)', '  kopiert (Besitzer $1)'),
    @('^Arrancando ELO y esperando al Indexserver$', 'Starting ELO and waiting for the Indexserver', 'ELO wird gestartet, Warten auf den Indexserver'),
    @("^Arrancando los servicios de ELO de '(.+)'\.\.\.$", "Starting the ELO services of '`$1'...", "ELO-Dienste von '`$1' werden gestartet..."),
    @('^Indexserver respondiendo tras (\d+) s: (.+)$', 'Indexserver answering after $1 s: $2', 'Indexserver antwortet nach $1 s: $2'),
    @('^El Indexserver compila los scripts del repositorio \(primer arranque\)$', 'The Indexserver compiles the repository scripts (first start)', 'Der Indexserver kompiliert die Skripte des Repositorys (erster Start)'),
    @('^Login de Administrator correcto tras (\d+) s$', 'Administrator login works after $1 s', 'Anmeldung als Administrator nach $1 s erfolgreich'),
    @('^Importación terminada$', 'Import finished', 'Import abgeschlossen'),
    # docker
    @("^Configuración de la instancia '(.+)' \(ELO (.+)\)$", "Configuring instance '`$1' (ELO `$2)", "Instanz '`$1' wird konfiguriert (ELO `$2)"),
    @('^Caché de imágenes: (.+)$', 'Image cache: $1', 'Image-Cache: $1'),
    @('^Imagen (\d+) de (\d+): (.+)$', 'Image $1 of $2: $3', 'Image $1 von $2: $3'),
    @('^\[(\d+)/(\d+)\] ya está en Docker: (.+)$', '[$1/$2] already in Docker: $3', '[$1/$2] bereits in Docker: $3'),
    @('^\[(\d+)/(\d+)\] cargando desde la caché: (.+)$', '[$1/$2] loading from the cache: $3', '[$1/$2] wird aus dem Cache geladen: $3'),
    @('^\[(\d+)/(\d+)\] descargando (.+)\.\.\.$', '[$1/$2] downloading $3...', '[$1/$2] $3 wird heruntergeladen...'),
    @('^Arrancando los contenedores de ELO$', 'Starting the ELO containers', 'ELO-Container werden gestartet'),
    @('^ix-setup está creando el repositorio.*$', 'ix-setup is creating the repository (several minutes)', 'ix-setup legt das Repository an (einige Minuten)'),
    @('^Esperando al Indexserver$', 'Waiting for the Indexserver', 'Warten auf den Indexserver'),
    @('^ELO (.+) en marcha(: .+)?$', 'ELO $1 running$2', 'ELO $1 läuft$2'),
    # verification
    @('^Comparando origen y test\.\.\.$', 'Comparing source and test...', 'Quelle und Test werden verglichen...'),
    @('^Comparando: (.+)$', 'Comparing: $1', 'Vergleich: $1'),
    @('^Comprobando el Indexserver del test.*$', 'Checking the Indexserver of the test (logins, entries, documents)', 'Indexserver des Tests wird geprüft (Anmeldungen, Einträge, Dokumente)'),
    @('^Verificación correcta$', 'Verification passed', 'Prüfung erfolgreich'),
    @('^Verificación terminada con diferencias$', 'Verification finished with differences', 'Prüfung mit Abweichungen abgeschlossen'),
    @('^La verificación encontró diferencias$', 'The verification found differences', 'Die Prüfung hat Abweichungen gefunden'),
    # names of checks and groups
    @('^Repositorio$', 'Repository', 'Repository'), @('^Configuración$', 'Configuration', 'Konfiguration'), @('^Usuarios$', 'Users', 'Benutzer'),
    @('^Anonimización$', 'Anonymization', 'Anonymisierung'), @('^Archivos$', 'Files', 'Dateien'), @('^Indexserver del test$', 'Indexserver of the test', 'Indexserver des Tests'),
    @('^Entradas: id, GUID, padre, nombre, tipo, máscara, documento actual$', 'Entries: id, GUID, parent, name, type, mask, current document', 'Einträge: ID, GUID, Eltern, Name, Typ, Maske, aktuelles Dokument'),
    @('^Permisos de entradas \(ACL\)$', 'Entry permissions (ACL)', 'Berechtigungen der Einträge (ACL)'),
    @('^Metadatos \(campos de índice\)$', 'Metadata (index fields)', 'Metadaten (Indexfelder)'),
    @('^Versiones de documentos$', 'Document versions', 'Dokumentversionen'),
    @('^Archivos registrados \(docid, md5, extensión\)$', 'Registered files (docid, md5, extension)', 'Registrierte Dateien (docid, md5, Endung)'),
    @('^Máscaras$', 'Metadata forms', 'Masken'), @('^Campos de máscaras$', 'Form fields', 'Maskenfelder'), @('^Listas de palabras clave$', 'Keyword lists', 'Stichwortlisten'),
    @('^Plantillas de workflow \(nodos\)$', 'Workflow templates (nodes)', 'Workflow-Vorlagen (Knoten)'), @('^Workflows$', 'Workflows', 'Workflows'), @('^Colores$', 'Colors', 'Farben'), @('^Paquetes$', 'Packages', 'Pakete'),
    @('^Usuarios y grupos: id, nombre, tipo, GUID, derechos$', 'Users and groups: id, name, type, GUID, rights', 'Benutzer und Gruppen: ID, Name, Typ, GUID, Rechte'),
    @('^Pertenencia a grupos \(id usuario → id grupo\)$', 'Group membership (user id → group id)', 'Gruppenmitgliedschaft (Benutzer-ID → Gruppen-ID)'),
    @('^Pertenencias por nombre \(usuario → grupo\)$', 'Memberships by name (user → group)', 'Mitgliedschaften nach Name (Benutzer → Gruppe)'),
    @('^Derechos ampliados \(flags2\)$', 'Extended rights (flags2)', 'Erweiterte Rechte (flags2)'),
    @('^Filas solo en origen$', 'Rows only in the source', 'Zeilen nur in der Quelle'),
    @('^Todos los usuarios entran con la contraseña de test$', 'All users log in with the test password', 'Alle Benutzer melden sich mit dem Testkennwort an'),
    @('^Ningún usuario conserva e-mail$', 'No user keeps an e-mail', 'Kein Benutzer behält eine E-Mail'),
    @('^El origen no se ha modificado$', 'The source was not changed', 'Die Quelle wurde nicht verändert'),
    @('^Archivos de sistema presentes con su md5$', 'System files present with their md5', 'Systemdateien mit ihrem md5 vorhanden'),
    @('^Login de (.+)$', 'Login of $1', 'Anmeldung von $1'),
    @('^Usuarios entran con la contraseña de test, con su id y sus grupos \(muestra\)$', 'Users log in with the test password, with their id and groups (sample)', 'Benutzer melden sich mit dem Testkennwort an, mit ID und Gruppen (Stichprobe)'),
    @('^Entradas por id: mismo GUID y nombre \(muestra\)$', 'Entries by id: same GUID and name (sample)', 'Einträge per ID: gleiche GUID und gleicher Name (Stichprobe)'),
    @('^Descarga de un script de Administration \(objid (\d+)\) con el mismo md5$', 'Download of an Administration script (objid $1) with the same md5', 'Download eines Administration-Skripts (objid $1) mit gleichem md5'),
    @('^el origen ha cambiado después de exportar.*$', 'the source changed after the export (new entries); not a copy error', 'die Quelle hat sich nach dem Export geändert (neue Einträge); kein Kopierfehler')
)

$script:Lang = 'es'

function Set-CloneLanguage([string]$Language) { if ($Language -in 'es', 'en', 'de') { $script:Lang = $Language } }

function Get-CloneLanguage { $script:Lang }

function ConvertTo-CloneText([string]$Text) {
    if ($script:Lang -eq 'es' -or -not $Text) { return $Text }
    $col = if ($script:Lang -eq 'en') { 1 } else { 2 }
    foreach ($m in $script:MessageTable) {
        if ($Text -match $m[0]) { return [regex]::Replace($Text, $m[0], $m[$col]) }
    }
    # Details of verification rows: translate the recurring words.
    if ($script:Lang -eq 'en') { return $Text -replace '\borigen\b', 'source' -replace 'solo en origen', 'only in source' -replace 'solo en test', 'only in test' -replace '\bdistintas\b', 'different' -replace 'p\. ej\.', 'e.g.' -replace '\bcomprobadas\b', 'checked' -replace 'con e-mail', 'with e-mail' }
    $Text -replace 'solo en origen', 'nur in der Quelle' -replace 'solo en test', 'nur im Test' -replace '\borigen\b', 'Quelle' -replace '\bdistintas\b', 'abweichend' -replace 'p\. ej\.', 'z. B.' -replace '\bcomprobadas\b', 'geprüft' -replace 'con e-mail', 'mit E-Mail'
}
