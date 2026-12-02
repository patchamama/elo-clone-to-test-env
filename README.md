# ELO Clone to Test

Copia un sistema ELO a un entorno de test **sin los archivos de documentos del cliente**, y conserva todo lo necesario para que el test se comporte como producción: estructura de carpetas, metadatos, máscaras, listas de palabras clave, workflows, scripts (Java Client, IX, AS), formularios, paquetes, configuración del repositorio, usuarios, grupos y permisos.

Se usa en dos pasos y en dos equipos distintos:

1. **Exportar** en el sistema de origen: genera un paquete `<nombre>.elotest` (carpeta, opcionalmente `.zip`).
2. **Importar** en el sistema de test: eliges el paquete y qué partes restaurar. Los usuarios se anonimizan al importar.

El backend está escrito en PowerShell 5.1 (viene con Windows). No necesita Node, Java ni módulos externos.

## Por qué no un `.eloinst` ni el Export/Import del Java Client

| Mecanismo | Usuarios y grupos | Workflows activos y plantillas | Configuración de la Admin Console | Escala |
|---|---|---|---|---|
| Export/Import del Java Client | no | no | no | falla con repositorios grandes |
| `.eloinst` / ELO Transport | parcial | plantillas | no | por paquete, se programa a mano |
| **elo-clone-to-test** (BD + archivos de sistema) | sí | sí | sí, lo que está en la BD | lo que tarde `pg_dump` / `BACKUP` |

## Qué copia exactamente

- **Bases de datos completas** del repositorio y del Access Manager (`eloam`):
  - PostgreSQL: `pg_dump -Fc`.
  - SQL Server: `BACKUP ... WITH COPY_ONLY`, que no rompe la cadena de copias de producción.
- **Archivos de sistema**: todas las versiones, versiones actuales y adjuntos de las entradas que cuelgan de las carpetas marcadas (por defecto *Administration* y *Administration Spaces*), **estén en la ruta de almacenamiento que estén**.
  - La selección se hace por documento (`dochistory` → `elodmdocs` → `elodmpath`), no por carpeta.
  - En el sistema de prueba (ELO 25) había 3.727 archivos de *Administration* en la ruta `basis` y no en `elosys`. Copiar solo `elosys` habría dejado el test con scripts y formularios rotos.
- **No copia** los archivos de documentos de las demás carpetas. Esas entradas existen en el test (con sus metadatos), pero al abrirlas ELO indica que falta el archivo.

> El paquete contiene la base de datos completa: nombres de entradas, campos de índice y usuarios con el hash de su contraseña. Trátalo como información confidencial. La anonimización se aplica al importar.

## Anonimización (al importar)

Se aplica en la base de datos `eloam` restaurada, antes de que ELO la use:

- **Contraseña igual para todos** (por defecto `elo`), incluidos Administrator y ELO Service. Se guarda como bcrypt `$2a$10$` con sal propia por usuario, el mismo formato que usa el Access Manager. Después se verifica usuario por usuario.
  - Por eso el sistema de test debe instalarse con la contraseña de servicio `elo`, o cambiarse después en el Server Setup.
- **Sin e-mail**: se vacía `userdata.prop2` (`UserInfoC.PROP_NAME_EMAIL`).
- **Sin datos LDAP/AD**: se vacía `ldapuserprops`.
- **Sin cambio de contraseña forzado**: se quita `PW`/`PWf` de `prop4` (`UserInfoC.PROP_ACTION`).
- **Se conservan** los nombres, los grupos, la pertenencia a grupos (`userrel`), los permisos y las sustituciones.

## Uso

### Interfaz web (recomendado)

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File Start-EloClone.ps1          # abre http://localhost:8790/
```

Solo escucha en `localhost`. Las contraseñas se pasan a cada trabajo en un archivo temporal que el trabajo borra nada más leerlo. No se guardan.

**Exportar**

1. Indica la carpeta de ELO (`C:\ELO`, o `\\SERVIDOR\C$\ELO` desde otro equipo) y pulsa **Detectar**. Se leen `config\ix-*` y `config\am-*`.
2. Escribe la contraseña de la base de datos. ELO la guarda cifrada, así que hay que darla.
3. Pulsa **Analizar**. Verás qué carpetas se tratan como sistema y cuántos archivos se copian por ruta. Puedes marcar más carpetas, por ejemplo una con plantillas.
4. Pulsa **Exportar**.

**Importar**

1. Busca los paquetes de una carpeta o indica la ruta de un `.elotest` o `.zip`, y pulsa **Abrir**.
2. Elige qué restaurar: BD del repositorio, BD del Access Manager (con el nombre que quieras) y archivos por ruta, con su carpeta de destino.
   - Si cambias la carpeta de una ruta, también se actualiza `elodmpath` en la BD restaurada.
3. Indica la conexión de destino y las opciones de anonimización, y pulsa **Importar**.
   - Si una base de datos ya existe, solo se continúa si lo permites, y entonces **se renombra** (`<nombre>_before_clone_<fecha>`). Nunca se borra.

### Línea de comandos

```powershell
# request.json: mismos campos que envía la interfaz (ver ejemplos abajo)
powershell -NoProfile -File Invoke-CloneJob.ps1 -Action export -RequestFile export.json
powershell -NoProfile -File Invoke-CloneJob.ps1 -Action import -RequestFile import.json
```

Ejemplo de exportación (PostgreSQL):

```json
{
  "source": { "engine": "postgresql", "host": "localhost", "port": 5432, "user": "elodb", "password": "…", "postgresBin": "C:\\Program Files\\PostgreSQL\\17\\bin" },
  "repository": "Repo1", "repositoryDb": "Repo1", "accessManagerDb": "eloam",
  "roots": [], "outputDir": "D:\\clones", "packageName": "Repo1-20261202", "zip": false
}
```

Ejemplo de importación (SQL Server, con autenticación de Windows):

```json
{
  "package": "D:\\clones\\Repo1-20261202.elotest",
  "target": { "engine": "sqlserver", "host": "localhost", "instance": "SQLEXPRESS", "user": "", "password": "" },
  "importRepository": true, "repositoryDb": "Repo1", "importAccessManager": true, "accessManagerDb": "eloam",
  "paths": [ { "pathid": 1, "copyFiles": true, "fullpath": "D:\\ELO\\archive\\Repo1\\basis\\data" },
             { "pathid": 2, "copyFiles": true, "fullpath": "D:\\ELO\\archive\\Repo1\\elosys\\data" } ],
  "anonymize": { "password": "elo", "clearEmail": true, "clearLdap": true, "clearPasswordActions": true },
  "replaceExisting": false, "clearCloudCredentials": true
}
```

## Interfaz

- **Idiomas:** inglés, alemán y español. Se elige abajo a la izquierda y se recuerda. Los mensajes de los trabajos (progreso, registro y verificación) llegan en el mismo idioma.
- **Diseño:** barra lateral con iconos, tema claro u oscuro, barra de progreso con la lista de tareas completadas y el registro detallado plegable.

## Sistemas de origen y destino

En **Exportar** (origen) e **Importar** (test) se elige dónde corre ELO:

| Sistema | Cómo se usa |
|---|---|
| **Este equipo** | si existe `\ELO\config` en alguna unidad |
| **Hyper-V** | lista de máquinas con estado e IP, arrancar y parar. Requiere ser administrador o pertenecer a *Hyper-V Administrators*; si no, se usa por nombre o IP como servidor remoto |
| **VirtualBox** | lista de máquinas (`VBoxManage`), arrancar en modo *headless* y parar |
| **Docker** | instancias ELO de esta app y de otras herramientas (`elo-stack-installer`). Arrancar y parar. La BD se maneja con las herramientas del propio contenedor de PostgreSQL (`docker exec`), así coincide siempre la versión (ELO en Docker usa PostgreSQL 18), y los archivos se leen o escriben en los volúmenes |
| **Servidor remoto** | nombre o IP, más usuario y contraseña de Windows para el recurso administrativo `C$` |
| **Manual** | carpeta de ELO, URL del IX y BD (local o externa) escritas a mano |

Al pulsar **Usar** se detectan la carpeta de ELO, los repositorios, la BD y la URL del IX. Para la URL se toma el Tomcat que aloja `ix-<repositorio>`, con preferencia por el 9090.

## Caché de imágenes

**Ajustes → Carpeta de caché de imágenes.** Por defecto es `C:\ollama-ssl\elo-stack-installer\backup` si existe; si no, `runtime/images`. Usa el mismo formato que `elo-stack-installer` (`registro~ruta@etiqueta.tar` y `manifest-<versión>.json`):

- Las versiones de los manifests aparecen como opciones de instalación. En el equipo de prueba fueron ELO 21 `v21-4.4` y ELO 23 `v23-6.6`, ambas completas.
- Para cada versión se indica cuántas imágenes hay ya en la caché.
- Orden de carga de cada imagen: Docker → caché (`docker load`) → registro. Lo descargado se guarda en la caché.

## Historial de cambios

Pestaña **Historial de cambios**: las versiones de documentos más recientes (scripts, formularios, configuración…) con fecha, tipo, nombre, carpeta, usuario y versión. Se puede filtrar:

- por tipo (`.js`, `.json`, `.xml`, `.html`, `.properties`, `.css`, `.pdf`, todos u otros que escribas);
- por ámbito (carpetas de sistema o todo el repositorio).

Funciona contra el origen o contra el test y sirve para ver qué ha cambiado en producción desde la última copia.

## Verificar origen ↔ test

Pestaña **Verificar**. Compara fila a fila y por clave, con independencia de la intercalación, de modo que un origen en `German_Germany.1252` se compara bien con un destino en `en_US.utf8`:

| Grupo | Qué se compara |
|---|---|
| Repositorio | entradas (id, GUID, padre, nombre, tipo, máscara, documento), permisos (ACL), metadatos, versiones, archivos registrados (docid, md5) |
| Configuración | máscaras y sus campos, listas de palabras clave, plantillas de workflow, workflows, colores, paquetes |
| Usuarios | id, nombre, GUID y derechos; pertenencia a grupos por id y por nombre |
| Anonimización | todos entran con la contraseña de test (salvo los que se conservan), nadie tiene e-mail, el origen no se ha tocado |
| Archivos (opcional) | cada archivo de sistema existe en el destino con su md5 |
| Indexserver del test (opcional) | login del Administrator y de un usuario normal, entradas leídas por id con su GUID, grupos según el Access Manager, descarga de un script con su md5 |

Las filas que solo están en el origen se marcan como **aviso** y no como error: un origen en uso sigue cambiando después de exportar.

## ELO en Docker como sistema de test

Pestaña **ELO en Docker**. Instala ELO 25, 23 o 21 con el `docker-compose.yml` de [elo-stack-installer](https://github.com/patchamama/elo-stack-installer), que se descarga en `runtime/`, más un *override* propio con:

- **una etiqueta por servicio**: en 21 y 23 las imágenes no comparten etiqueta (por ejemplo `server v23-0.34` y `tr2 v23-0.30`);
- **puertos desplazados**, para no chocar con otro ELO;
- el **PostgreSQL publicado solo en `127.0.0.1`**, para poder importar.

Las contraseñas internas se generan una vez y se guardan en `runtime/docker/<instancia>/.env`, que git ignora.

Para migrar a la instancia: **Usar como destino** rellena la pestaña Importar (PostgreSQL, contenedor y la opción de conservar la instalación). Después:

1. Para los servicios de ELO de la instancia (server, as, flows).
2. Importa con **"El destino es un ELO ya instalado"**. Se conservan del destino:
   - `amoptions` (licencia, claves, carpeta de datos, URL del IX);
   - las rutas de almacenamiento (`elodmpath`);
   - la contraseña de **ELO Service**, con la que entran AS, Flows e iSearch.
   
   Los archivos se copian al volumen con `docker cp` y se les da el propietario de la carpeta.
3. Arranca los servicios y verifica con la URL del IX de la instancia.

> Las imágenes requieren tu cuenta de `registry.elo.com`. El archivo de credenciales es un JSON con `username` y `cli-secret` (CLI secret del perfil de Harbor).
>
> Con Docker Desktop 29, `docker login registry.elo.com` puede devolver *unauthorized* aunque el registro acepte esas mismas credenciales.
> - En el equipo de prueba, desde un contenedor, todo el flujo de login funcionaba (token y `/v2/` = 200); el rechazo venía del daemon.
> - En ese caso la app descarga cada imagen de ELO con [crane](https://github.com/google/go-containerregistry/tree/main/cmd/crane) dentro de un contenedor y la carga con `docker load`.
> - Las credenciales llegan al contenedor solo como variables de entorno.
> - `keepImageCache: true` conserva los `.tar` en `runtime/images` para reinstalar sin conexión.

## SQL Server

- `BACKUP` y `RESTORE` los ejecuta el propio servidor SQL, así que el archivo `.bak` tiene que estar en una carpeta que vea el servidor. Por defecto se usa `InstanceDefaultBackupPath`.
- Si la app no corre en el servidor SQL, indica también cómo ve esa carpeta este equipo (por ejemplo `\\SQL01\D$\Backup`). Si no la indicas, se prueba el recurso administrativo.
- Al restaurar, los archivos van a las carpetas por defecto de la instancia y el usuario de ELO se vuelve a enlazar con su login si existe uno con el mismo nombre.
- No se admite pasar de PostgreSQL a SQL Server ni al revés.

## Después de importar

1. Ejecuta el **ELO Server Setup** del sistema de test apuntando a las bases de datos restauradas, o ajusta `config\ix-<repositorio>\<instancia>\config.xml` y `config\am-<nombre>\<instancia>\config.xml`.
2. Importa la **licencia de test** en la Administration Console. La BD restaurada trae la de producción.
3. Antes de abrir el test, revisa todo lo que pueda actuar hacia fuera: reglas de ELOas que envían correos o escriben en otros sistemas, ELOxc, ELO Flows, DocXtractor (carpetas de intercambio) y las interfaces (DATEV, SAP…).
4. Reconstruye el índice de búsqueda (iSearch).

## Comparación con el ELO OpS-Letter 9

[`docs/ELO_MOPS_Letter_-_9_-_Aufbau_Testumgebung_auf_Basis_Produktivumgebung_-_DE.pdf`](docs/) es la guía de ELO para montar un test a partir de producción. Qué hace la app de cada punto:

| OpS-Letter 9 | elo-clone-to-test |
|---|---|
| 2.2.1 Mover los scripts de *Administration* a la ruta `elosys` | No hace falta: el paquete toma cada archivo de sistema de la ruta en la que esté (`elodmpath`), incluidos los de `basis`. |
| 2.2.2 Copiar la ruta `elosys` | Se copian solo los archivos de los árboles de sistema, de todas las rutas. |
| 2.2.3 Copiar el texto completo (`ft*.txt`) | No se copia: es contenido de los documentos del cliente. |
| 3.1 Backups de ELO y ELOAM con poca diferencia de tiempo | Ambas BD se copian una tras otra en el mismo trabajo. |
| 3.2 Restaurar sin pisar el test; parar los servicios | Las BD existentes se renombran (`*_before_clone_*`), nunca se borran. Con ELO en Docker se paran y arrancan los servicios. |
| 3.2.1 Usuario de la BD tras el restore | PostgreSQL: `--no-owner`. SQL Server: se vuelve a enlazar con el login del mismo nombre. |
| 4.1 Vaciar `report` | Opción "Vaciar la tabla report" (activada por defecto): es el registro de actividad de los usuarios. |
| 4.2.1 `amoptions`: quitar instancias, carpeta de datos | Quita las filas de instancias de producción. Con un ELO ya instalado como destino se conservan sus `amoptions`. |
| 4.3.1 `elodmopt`: quitar instancias, desactivar el servidor de backup (optno 13) | Hecho. |
| 4.3.2 `elodmpath`: rutas del test | Hecho (rutas que eliges, o las del ELO de destino). |
| 4.3.3 `eloixopt`: quitar instancias, índice de iSearch propio | Hecho: el índice pasa a `<nombre>_test` o al que indiques. Con un ELO ya instalado se conservan sus opciones. |
| 4.3.4 `eloftopt` (rutas del Textreader antiguo) | No se cambia; si nombra al servidor de producción, aparece en la lista de referencias. |
| 4.3.5 Renombrar la entrada raíz (objid 1) | No se hace: el nombre del repositorio queda igual que en producción. |
| 4.3.6 `profileopts`: quitar la URL de ELOwf | Hecho, también la de ELO Analytics. Con un ELO ya instalado se conservan las suyas. |
| 5.1 ELO Server Setup | Paso siguiente indicado; con ELO en Docker no hace falta. |
| 5.2 Revisar `as.config`, `base.config`, `mail.config`, importaciones de ELOas, scripts | La importación busca en las opciones de la BD y en todos los archivos de sistema de texto los nombres de los servidores de producción (tomados de las URLs del origen) y lista las entradas que los contienen. Cambiarlos es manual. |
| 5.2 LDAP y plantillas de workflow | Se puede borrar `ldapuserprops`; lo demás queda como paso siguiente. |
| 5.3 Reindexar iSearch | Paso siguiente indicado. |
| 6 Documentos ficticios (ruta MD5) | No se hace: los documentos del cliente quedan como entradas sin archivo. |

## Limitaciones conocidas

- La regla del nombre de archivo en disco (`UPR{docid>>12:X5}\{docid:X8}.{ext}`, o `relfilepath`) está verificada en ELO 25 con la estructura de ruta por defecto. Si algún archivo no aparece, se lista en `missing-files.json` del paquete y no se inventa.
- Rutas de almacenamiento en la nube (`cloudtype` ≠ 0): sus archivos no se copian, y sus credenciales se borran en el test si así se indica.
- Las vistas previas y el texto completo no se copian: ELO los regenera.
- La base de datos conserva los metadatos del cliente. Si el test no puede contenerlos, hace falta además una anonimización de metadatos, que esta herramienta no hace.

## Pruebas

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File test\Run-Tests.ps1
```

Pruebas sin red: bcrypt (vectores de OpenBSD), URLs JDBC, reglas de nombre de archivo, rutas, paquetes, ZIP y la configuración Docker de 25, 23 y 21.

La prueba completa se hizo con una VM con ELO 25 y PostgreSQL 17 como origen, y como destino un PostgreSQL 17 en Docker y una instalación de ELO 25 en Docker.
