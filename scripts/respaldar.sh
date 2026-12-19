#!/usr/bin/env bash
# Respalda tus repositorios de GitHub en Google Drive como archivos .zip.
#
#   Respaldo GitHub/<fecha>/<repo>.zip                 un zip por repositorio
#   Respaldo GitHub/<fecha>/<repo>/...                 repos listados en DIVIDIR:
#                                                      un zip por carpeta (y por proyecto)
#   Respaldo GitHub/<fecha>/historial-git/<repo>.bundle (opcional) todo el historial y ramas
#
# Variables de entorno:
#   GH_TOKEN            token de GitHub con permiso de lectura de tus repos
#   DRIVE_APP_URL       dirección de la aplicación web de Apps Script (drive/Codigo.gs)
#   DRIVE_APP_CLAVE     clave que generó la función crearClave
#   DIVIDIR             repos que se guardan por carpetas, p. ej.
#                       "wakoo:proyectos,instaladores;otro-repo:apps"
#                       (antes de ":" el repo; después, las carpetas cuyos
#                       subcarpetas son proyectos y van en un zip cada una)
#   SOLO_REPOS          (opcional) lista separada por comas para respaldar solo esos
#   INCLUIR_HISTORIAL   "true" para guardar también un .bundle con todo el historial
#   MANTENER            cuántos respaldos automáticos guardar (0 = todos)
set -euo pipefail

trap 'echo "::error::Se detuvo en la línea $LINENO del script: $BASH_COMMAND"' ERR
faltan=()
[[ -n "${GH_TOKEN:-}" ]] || faltan+=(BACKUP_GITHUB_TOKEN)
[[ -n "${DRIVE_APP_URL:-}" ]] || faltan+=(DRIVE_APP_URL)
[[ -n "${DRIVE_APP_CLAVE:-}" ]] || faltan+=(DRIVE_APP_CLAVE)
if ((${#faltan[@]})); then
  echo "::error::Faltan estos secretos en GitHub (Settings > Secrets and variables > Actions): ${faltan[*]}"
  exit 1
fi
DRIVE_APP_URL="$(tr -d '[:space:]' <<<"$DRIVE_APP_URL")"
DRIVE_APP_CLAVE="$(tr -d '[:space:]' <<<"$DRIVE_APP_CLAVE")"
DIVIDIR="${DIVIDIR:-}"
INCLUIR_HISTORIAL="${INCLUIR_HISTORIAL:-false}"
MANTENER="${MANTENER:-0}"
FECHA="$(date -u +%Y-%m-%d_%H%M)"
TRABAJO="$(mktemp -d)"
trap 'rm -rf "$TRABAJO"' EXIT

# Llama al puente de Apps Script. Sin -X para que la redirección de Google se siga con GET.
puente() {
  local cuerpo
  cuerpo="$(jq -c --arg clave "$DRIVE_APP_CLAVE" '. + {clave: $clave}' <<<"$1")"
  curl -sSL --fail --retry 3 -H 'Content-Type: application/json' --data-binary "$cuerpo" "$DRIVE_APP_URL"
}

# Deja en DESTINO el id de la carpeta de Drive para una ruta dentro de <fecha>. Guarda los ids ya pedidos.
declare -A CARPETAS=()
carpeta() {
  local clave="$FECHA/$*" resp id
  if [[ -z "${CARPETAS[$clave]:-}" ]]; then
    resp="$(puente "$(jq -nc --arg f "$FECHA" '{accion:"carpeta", ruta:([$f] + $ARGS.positional)}' --args "$@")")"
    id="$(jq -r '.id // empty' <<<"$resp")"
    [[ -n "$id" ]] || { echo "No se pudo crear la carpeta $clave: $(jq -r '.error // .' <<<"$resp")" >&2; return 1; }
    CARPETAS[$clave]="$id"
    [[ $# -eq 0 ]] && CARPETA_URL="$(jq -r '.url' <<<"$resp")"
  fi
  DESTINO="${CARPETAS[$clave]}"
}

# subir ARCHIVO NOMBRE [CARPETA...]: sube un archivo a <fecha>/CARPETA.../NOMBRE.
subir() {
  local archivo="$1" nombre="$2"; shift 2
  carpeta "$@" || return 1
  local destino="$DESTINO"
  local tamano; tamano="$(stat -c %s "$archivo")"
  local intento resp url
  for intento in 1 2; do
    resp="$(puente "$(jq -nc --arg n "$nombre" --arg c "$destino" --argjson t "$tamano" \
              '{accion:"subida", nombre:$n, carpeta:$c, tamano:$t}')")" || resp='{}'
    url="$(jq -r '.url // empty' <<<"$resp")"
    if [[ -z "$url" ]]; then
      echo "No se pudo preparar la subida de $nombre: $(jq -r '.error // .' <<<"$resp")" >&2
      continue
    fi
    if curl -sS --fail -X PUT -H 'Content-Type: application/octet-stream' \
         --upload-file "$archivo" "$url" -o /dev/null; then
      echo "  subido: $(IFS=/; echo "${*:+$*/}")$nombre ($(du -h "$archivo" | cut -f1))"
      return 0
    fi
    echo "Falló la subida de $nombre (intento $intento)" >&2
  done
  return 1
}

# zipear REPO_GIT RUTA_EN_REPO PREFIJO SALIDA: zip de una carpeta del repo (sin la ruta de delante).
zipear() {
  git -C "$1" archive --format=zip -9 --prefix="$3/" -o "$4" "HEAD:$2"
}

# Carpetas a dividir para un repo (vacío si no está en DIVIDIR).
carpetas_a_dividir() {
  local entrada
  IFS=';' read -ra entradas <<<"$DIVIDIR"
  for entrada in "${entradas[@]}"; do
    if [[ "${entrada%%:*}" == "$1" ]]; then
      tr ',' '\n' <<<"${entrada#*:}" | sed 's/^ *//; s/ *$//; /^$/d'
    fi
  done
  return 0
}

respaldar_dividido() {
  local git="$1" nombre="$2" dividir="$3" tipo modo obj ruta sub sueltos
  # Archivos sueltos de la raíz
  mapfile -t sueltos < <(git -C "$git" ls-tree HEAD | awk -F'\t' '$1 !~ / tree / {print $2}')
  if ((${#sueltos[@]})); then
    git -C "$git" archive --format=zip -9 --prefix="$nombre/" -o "$TRABAJO/z.zip" HEAD -- "${sueltos[@]}"
    subir "$TRABAJO/z.zip" "archivos-raiz.zip" "$nombre" || return 1
  fi
  while IFS=$'\t' read -r info ruta; do
    read -r modo tipo obj <<<"$info"
    [[ "$tipo" == tree ]] || continue
    if grep -qxF "$ruta" <<<"$dividir"; then
      # Cada subcarpeta es un proyecto: un zip por proyecto dentro de la carpeta <ruta>
      mapfile -t sueltos < <(git -C "$git" ls-tree "HEAD:$ruta" | awk -F'\t' '$1 !~ / tree / {print $2}')
      if ((${#sueltos[@]})); then
        git -C "$git" archive --format=zip -9 --prefix="$ruta/" -o "$TRABAJO/z.zip" "HEAD:$ruta" -- "${sueltos[@]}"
        subir "$TRABAJO/z.zip" "_archivos-sueltos.zip" "$nombre" "$ruta" || return 1
      fi
      while IFS=$'\t' read -r info sub; do
        read -r modo tipo obj <<<"$info"
        [[ "$tipo" == tree ]] || continue
        zipear "$git" "$ruta/$sub" "$sub" "$TRABAJO/z.zip"
        subir "$TRABAJO/z.zip" "$sub.zip" "$nombre" "$ruta" || return 1
      done < <(git -C "$git" ls-tree "HEAD:$ruta")
    else
      zipear "$git" "$ruta" "$ruta" "$TRABAJO/z.zip"
      subir "$TRABAJO/z.zip" "$ruta.zip" "$nombre" || return 1
    fi
  done < <(git -C "$git" ls-tree HEAD)
  rm -f "$TRABAJO/z.zip"
}

echo "Comprobando el puente con Drive..."
if ! carpeta 2>"$TRABAJO/err"; then
  echo "::error::El puente con Drive respondió: $(head -c 300 "$TRABAJO/err" | tr '\n' ' ')"
  exit 1
fi

echo "Buscando tus repositorios..."
if [[ -n "${SOLO_REPOS:-}" ]]; then
  OWNER="$(gh api user --jq .login)"
  REPOS="$(tr ',' '\n' <<<"$SOLO_REPOS" | sed "s#^ *##; s# *\$##; /^\$/d; /\\//! s#^#$OWNER/#")"
else
  REPOS="$(gh api --paginate 'user/repos?affiliation=owner&per_page=100' --jq '.[].full_name')" \
    || { echo "::error::No pude leer tu lista de repos. Revisa que BACKUP_GITHUB_TOKEN tenga acceso a todos los repositorios."; exit 1; }
fi
TOTAL=$(wc -l <<<"$REPOS")
echo "Se van a respaldar $TOTAL repositorios en: $CARPETA_URL"

ok=0; fallos=()
resumen="$TRABAJO/LEEME.txt"
{
  echo "Respaldo de GitHub del $FECHA (UTC)"
  echo
  echo "Cada .zip tiene los archivos de la rama principal del repositorio."
  echo "Los repos grandes están en una carpeta, con un .zip por cada proyecto o carpeta."
  [[ "$INCLUIR_HISTORIAL" == true ]] && echo "En historial-git/ está cada repo completo con todas sus ramas (git clone NOMBRE.bundle)."
  echo
} > "$resumen"

while read -r repo; do
  [[ -z "$repo" ]] && continue
  nombre="${repo#*/}"
  echo "::group::$repo"
  url="https://x-access-token:${GH_TOKEN}@github.com/${repo}.git"
  git="$TRABAJO/$nombre.git"
  dividir="$(carpetas_a_dividir "$nombre")"
  exito=true
  if [[ "$INCLUIR_HISTORIAL" == true ]]; then
    GIT_LFS_SKIP_SMUDGE=1 git clone --quiet --mirror "$url" "$git" || exito=false
  else
    GIT_LFS_SKIP_SMUDGE=1 git clone --quiet --bare --depth 1 "$url" "$git" || exito=false
  fi
  if $exito && ! git -C "$git" rev-parse -q --verify HEAD >/dev/null; then
    echo "  (repo vacío)"; echo "- $repo: vacío" >> "$resumen"; rm -rf "$git"; ok=$((ok+1)); echo "::endgroup::"; continue
  fi
  if $exito; then
    if [[ -n "$dividir" ]]; then
      respaldar_dividido "$git" "$nombre" "$dividir" || exito=false
    else
      git -C "$git" archive --format=zip -9 --prefix="$nombre/" -o "$TRABAJO/$nombre.zip" HEAD \
        && subir "$TRABAJO/$nombre.zip" "$nombre.zip" || exito=false
    fi
  fi
  if $exito && [[ "$INCLUIR_HISTORIAL" == true ]]; then
    git -C "$git" bundle create "$TRABAJO/$nombre.bundle" --all \
      && subir "$TRABAJO/$nombre.bundle" "$nombre.bundle" historial-git || exito=false
  fi
  if $exito; then
    echo "- $repo" >> "$resumen"; ok=$((ok+1))
  else
    echo "::warning::No se pudo respaldar $repo"; fallos+=("$repo"); echo "- $repo: FALLÓ" >> "$resumen"
  fi
  rm -rf "$git" "$TRABAJO/$nombre.zip" "$TRABAJO/$nombre.bundle"
  echo "::endgroup::"
done <<<"$REPOS"

subir "$resumen" "LEEME.txt" || true

if [[ "$MANTENER" =~ ^[1-9][0-9]*$ ]] && ((${#fallos[@]} == 0)); then
  resp="$(puente "$(jq -nc --argjson m "$MANTENER" '{accion:"limpiar", mantener:$m}')")" || resp='{}'
  echo "Respaldos antiguos enviados a la papelera de Drive: $(jq -r '(.papelera // []) | join(", ") | if . == "" then "ninguno" else . end' <<<"$resp")"
fi

echo "Listo: $ok de $TOTAL repositorios respaldados en $CARPETA_URL"
{
  echo "### Respaldo terminado"
  echo "$ok de $TOTAL repositorios copiados a [Google Drive]($CARPETA_URL)."
  if ((${#fallos[@]})); then echo; echo "Fallaron: ${fallos[*]}"; fi
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
((${#fallos[@]} == 0))
