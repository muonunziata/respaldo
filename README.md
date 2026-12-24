# Respaldo de GitHub en Google Drive

Copia **todos tus repositorios** de GitHub a tu Google Drive como archivos `.zip`, en la
carpeta `Respaldo GitHub/<fecha>`:

```
Respaldo GitHub/2026-12-19_0600/
  magenmail.zip
  prymebase.zip
  ...
  wakoo/
    proyectos/serenna.art.zip      ← un zip por proyecto
    proyectos/prymebase.com.zip
    instaladores/glamix.zip
    wakoo.zip, docs.zip, ...       ← un zip por cada otra carpeta
    archivos-raiz.zip
  LEEME.txt
```

Los zips tienen los archivos de la rama principal. Si marcas *Guardar también el historial*,
se añade `historial-git/<repo>.bundle` con todas las ramas y commits.

Para cambiar qué repos se guardan por carpetas, edita `DIVIDIR` en
`.github/workflows/respaldar.yml`. Se guardan los 4 respaldos más recientes; los anteriores
van a la papelera de Drive (cámbialo con `MANTENER`).

## Cómo hacer un respaldo (un clic)

1. Abre **Actions → Respaldar GitHub en Google Drive**.
2. Pulsa **Run workflow** → **Run workflow**.

Además se hace una copia automática cada lunes a las 06:00 UTC. Para quitarla, borra el
bloque `schedule` de `.github/workflows/respaldar.yml`.

Para respaldar solo algunos repos, escribe sus nombres separados por coma en el campo
del botón (por ejemplo `wakoo, prymebase`).

## Instaladores y plugins (un clic)

**Actions → Copiar instaladores y plugins a Google Drive → Run workflow** deja en
`Respaldo GitHub/Instaladores y plugins/<fecha>/` la última versión de todo lo instalable:

```
Instaladores y plugins/2026-12-19_0250/
  Plugins/            ← todos los plugins de WordPress (zip con "Plugin Name:")
  Instaladores/wakoo/ ← paquetes de sitios y demás, por proyecto
  Releases/<repo>/    ← archivos de la última release de cada repo, si tiene
  LEEME.txt           ← lista de lo copiado
```

Los zips van tal cual, listos para instalar. Los archivos sueltos (PDF, audios, videos) van comprimidos en un
`<carpeta>-archivos.zip` por carpeta, que se descomprime en vez de instalarse.

Toma la carpeta `instaladores/` (o `instalar/` o `instalador/`) de cada repo sin `old/` (las versiones anteriores). Usa los
mismos tres secretos. Cada ejecución crea una carpeta nueva con fecha y hora; las anteriores
se pueden borrar a mano.

## Configuración (solo una vez)

La app necesita tres secretos en **Settings → Secrets and variables → Actions → New repository secret**.

### 1. `BACKUP_GITHUB_TOKEN`: para leer tus repos

1. Ve a https://github.com/settings/personal-access-tokens/new
2. Nombre: `respaldo-drive`. Caducidad: la que prefieras (1 año, por ejemplo).
3. **Repository access**: *All repositories*.
4. **Permissions → Repository permissions → Contents**: *Read-only* (Metadata se marca sola).
5. Genera el token, cópialo y guárdalo como secreto `BACKUP_GITHUB_TOKEN`.

### 2. El puente con Google Drive (todo en el navegador)

1. Abre https://script.new con tu cuenta de Google. Se crea un proyecto de Apps Script.
2. Ponle de nombre `Respaldo GitHub` (arriba a la izquierda).
3. Borra el código que trae y pega todo el contenido de [`drive/Codigo.gs`](drive/Codigo.gs). Guarda (Ctrl+S).
4. Arriba, en el selector de funciones, elige **crearClave** y pulsa **Ejecutar**.
   Google pedirá permiso: *Revisar permisos* → tu cuenta → *Configuración avanzada* →
   *Ir a Respaldo GitHub (no seguro)* → *Permitir*. (Sale "no seguro" porque el script es tuyo
   y Google no lo ha revisado.)
5. Abajo, en el *Registro de ejecución*, aparece tu clave. Cópiala y guárdala en GitHub como
   secreto `DRIVE_APP_CLAVE`.
6. Pulsa **Implementar → Nueva implementación**. En el engranaje elige **Aplicación web**.
   - *Ejecutar como*: **Yo**
   - *Quién tiene acceso*: **Cualquier usuario**
7. Pulsa **Implementar**, copia la **URL de la aplicación web** (termina en `/exec`) y guárdala
   en GitHub como secreto `DRIVE_APP_URL`.

"Cualquier usuario" es necesario para que GitHub pueda llamarlo, pero sin la clave el script
no hace nada.

Listo. Pulsa **Run workflow** para el primer respaldo.

## Cómo recuperar un proyecto

Descarga el `.zip` de Drive y descomprímelo. Para recuperar un repo con todo su historial
(si activaste esa opción), descarga su `.bundle` y ejecuta `git clone wakoo.bundle wakoo`.

## Notas

- Los archivos guardados con Git LFS (si algún repo los usa) no se incluyen.
- Cada respaldo es una carpeta nueva con fecha. Solo se guardan las 4 más recientes.
