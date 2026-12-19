/**
 * Puente entre GitHub y tu Google Drive.
 *
 * GitHub le pide a este script una "dirección de subida" para cada archivo y
 * después sube el archivo directamente a tu Drive. Los archivos no pasan por
 * este script ni por tu computadora.
 *
 * Configuración (una sola vez):
 *   1. Ejecuta la función crearClave y copia la clave que aparece en el registro.
 *   2. Implementar > Nueva implementación > Aplicación web
 *      (Ejecutar como: Yo, Quién tiene acceso: Cualquier usuario).
 */

const CARPETA_PRINCIPAL = 'Respaldo GitHub';

function crearClave() {
  const clave = Utilities.getUuid() + Utilities.getUuid().replace(/-/g, '');
  PropertiesService.getScriptProperties().setProperty('CLAVE', clave);
  // Toca Drive una vez para que Google pida el permiso al ejecutar esta función.
  DriveApp.getRootFolder().getName();
  console.log('Tu clave (guárdala como secreto DRIVE_APP_CLAVE en GitHub):\n' + clave);
}

function doPost(e) {
  try {
    const pedido = JSON.parse(e.postData.contents);
    const clave = PropertiesService.getScriptProperties().getProperty('CLAVE');
    if (!clave || pedido.clave !== clave) return responder({ error: 'Clave incorrecta' });

    if (pedido.accion === 'carpeta') {
      // ruta: lista de carpetas dentro de "Respaldo GitHub", p. ej. ["2026-12-19_0600", "wakoo", "proyectos"]
      const ruta = pedido.ruta || [pedido.nombre];
      let carpeta = buscarOCrear(DriveApp.getRootFolder(), CARPETA_PRINCIPAL);
      ruta.forEach(function (n) { carpeta = buscarOCrear(carpeta, String(n)); });
      return responder({ id: carpeta.getId(), url: carpeta.getUrl() });
    }

    if (pedido.accion === 'limpiar') {
      // Manda a la papelera los respaldos automáticos más antiguos y deja los N más recientes.
      // Solo toca carpetas con nombre de fecha de la app (AAAA-MM-DD_HHMM).
      const mantener = Math.max(1, Number(pedido.mantener) || 0);
      const principal = buscarOCrear(DriveApp.getRootFolder(), CARPETA_PRINCIPAL);
      const nombres = [];
      const it = principal.getFolders();
      while (it.hasNext()) {
        const f = it.next();
        if (/^\d{4}-\d{2}-\d{2}_\d{4}$/.test(f.getName())) nombres.push(f);
      }
      nombres.sort(function (a, b) { return a.getName() < b.getName() ? 1 : -1; });
      const borradas = nombres.slice(mantener).map(function (f) { f.setTrashed(true); return f.getName(); });
      return responder({ papelera: borradas });
    }

    if (pedido.accion === 'subida') {
      const r = UrlFetchApp.fetch(
        'https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable', {
          method: 'post',
          contentType: 'application/json; charset=UTF-8',
          headers: {
            Authorization: 'Bearer ' + ScriptApp.getOAuthToken(),
            'X-Upload-Content-Type': 'application/octet-stream',
            'X-Upload-Content-Length': String(pedido.tamano),
          },
          payload: JSON.stringify({ name: String(pedido.nombre), parents: [String(pedido.carpeta)] }),
          muteHttpExceptions: true,
        });
      if (r.getResponseCode() !== 200) return responder({ error: r.getContentText() });
      const h = r.getHeaders();
      return responder({ url: h.Location || h.location });
    }

    return responder({ error: 'Acción desconocida' });
  } catch (err) {
    return responder({ error: String(err) });
  }
}

function doGet() {
  return responder({ ok: true, mensaje: 'El puente de respaldo está funcionando.' });
}

function buscarOCrear(padre, nombre) {
  const it = padre.getFoldersByName(nombre);
  return it.hasNext() ? it.next() : padre.createFolder(nombre);
}

function responder(obj) {
  return ContentService.createTextOutput(JSON.stringify(obj))
    .setMimeType(ContentService.MimeType.JSON);
}
