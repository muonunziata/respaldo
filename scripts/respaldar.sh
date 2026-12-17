#!/usr/bin/env bash
# Respalda todos los repositorios de GitHub de la cuenta en Google Drive.
# Cada repo se guarda como un archivo .bundle con todo su historial
# (ramas, tags y commits). Para restaurarlo: git clone repo.bundle
#
# Variables de entorno:
#   GH_TOKEN         token de GitHub con permiso de lectura de tus repos
#   DRIVE_APP_URL    dirección de la aplicación web de Apps Script (drive/Codigo.gs)
#   DRIVE_APP_CLAVE  clave que generó la función crearClave
#   SOLO_REPOS       (opcional) lista separada por comas para respaldar solo esos
set -euo pipefail

: "${GH_TOKEN:?Falta el secreto BACKUP_GITHUB_TOKEN}"
: "${DRIVE_APP_URL:?Falta el secreto DRIVE_APP_URL}"
: "${DRIVE_APP_CLAVE:?Falta el secreto DRIVE_APP_CLAVE}"
FECHA="$(date -u +%Y-%m-%d_%H%M)"
TRABAJO="$(mktemp -d)"
trap 'rm -rf "$TRABAJO"' EXIT

# Llama al puente de Apps Script. Sin -X para que la redirección de Google se siga con GET.
puente() {
  local cuerpo
  cuerpo="$(jq -c --arg clave "$DRIVE_APP_CLAVE" '. + {clave: $clave}' <<<"$1")"
  curl -sSL --fail --retry 3 -H 'Content-Type: application/json' --data-binary "$cuerpo" "$DRIVE_APP_URL"
}

# Sube un archivo local a la carpeta de Drive. Reintenta una vez con una sesión nueva.
subir() {
  local archivo="$1" nombre="$2" intento resp url
  local tamano; tamano="$(stat -c %s "$archivo")"
  for intento in 1 2; do
    resp="$(puente "$(jq -nc --arg n "$nombre" --arg c "$CARPETA" --argjson t "$tamano" \
              '{accion:"subida", nombre:$n, carpeta:$c, tamano:$t}')")" || resp='{}'
    url="$(jq -r '.url // empty' <<<"$resp")"
    if [[ -z "$url" ]]; then
      echo "No se pudo preparar la subida de $nombre: $(jq -r '.error // .' <<<"$resp")" >&2
      continue
    fi
    if curl -sS --fail -X PUT -H 'Content-Type: application/octet-stream' \
         --upload-file "$archivo" "$url" -o /dev/null; then
      return 0
    fi
    echo "Falló la subida de $nombre (intento $intento)" >&2
  done
  return 1
}

echo "Comprobando el puente con Drive..."
resp="$(puente "$(jq -nc --arg n "$FECHA" '{accion:"carpeta", nombre:$n}')")"
CARPETA="$(jq -r '.id // empty' <<<"$resp")"
if [[ -z "$CARPETA" ]]; then
  echo "::error::El puente con Drive respondió: $(jq -r '.error // .' <<<"$resp" 2>/dev/null || echo "$resp")"
  exit 1
fi
CARPETA_URL="$(jq -r '.url' <<<"$resp")"

echo "Buscando tus repositorios..."
if [[ -n "${SOLO_REPOS:-}" ]]; then
  OWNER="$(gh api user --jq .login)"
  REPOS="$(tr ',' '\n' <<<"$SOLO_REPOS" | sed "s#^ *##; s# *\$##; /^\$/d; /\\//! s#^#$OWNER/#")"
else
  REPOS="$(gh api --paginate 'user/repos?affiliation=owner&per_page=100' --jq '.[].full_name')"
fi
TOTAL=$(wc -l <<<"$REPOS")
echo "Se van a respaldar $TOTAL repositorios en: $CARPETA_URL"

ok=0; fallos=()
resumen="$TRABAJO/LEEME.txt"
{
  echo "Respaldo de GitHub del $FECHA (UTC)"
  echo
  echo "Cada archivo .bundle tiene un repositorio completo con todo su historial."
  echo "Para recuperarlo: git clone NOMBRE.bundle"
  echo
} > "$resumen"

while read -r repo; do
  [[ -z "$repo" ]] && continue
  nombre="${repo#*/}"
  echo "::group::$repo"
  dir="$TRABAJO/$nombre.git"
  if GIT_LFS_SKIP_SMUDGE=1 git clone --quiet --mirror \
       "https://x-access-token:${GH_TOKEN}@github.com/${repo}.git" "$dir" \
     && git -C "$dir" bundle create "$TRABAJO/$nombre.bundle" --all \
     && subir "$TRABAJO/$nombre.bundle" "$nombre.bundle"; then
    tam=$(du -h "$TRABAJO/$nombre.bundle" | cut -f1)
    echo "- $repo ($tam)" >> "$resumen"
    ok=$((ok+1))
  else
    echo "::warning::No se pudo respaldar $repo"
    fallos+=("$repo")
    echo "- $repo: FALLÓ" >> "$resumen"
  fi
  rm -rf "$dir" "$TRABAJO/$nombre.bundle"
  echo "::endgroup::"
done <<<"$REPOS"

subir "$resumen" "LEEME.txt" || true

echo "Listo: $ok de $TOTAL repositorios respaldados en $CARPETA_URL"
{
  echo "### Respaldo terminado"
  echo "$ok de $TOTAL repositorios copiados a [Google Drive]($CARPETA_URL)."
  if ((${#fallos[@]})); then echo; echo "Fallaron: ${fallos[*]}"; fi
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
((${#fallos[@]} == 0))
