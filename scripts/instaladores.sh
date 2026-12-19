#!/usr/bin/env bash
# Reúne en Google Drive la última versión de todos los instaladores y plugins de tus repos.
#
#   Respaldo GitHub/Instaladores y plugins/<fecha_hora>/Plugins/<archivo>.zip
#       todos los plugins de WordPress (zip con "Plugin Name:"), en su última versión
#   Respaldo GitHub/Instaladores y plugins/<fecha_hora>/Instaladores/<repo>/<proyecto>/<archivo>
#       el resto de instaladores (paquetes de sitios, datos...) de la carpeta "instaladores"
#   Respaldo GitHub/Instaladores y plugins/<fecha_hora>/Releases/<repo>/<archivo>
#       los archivos de la última release de GitHub de cada repo, si tiene
#
# De cada repo se toma su carpeta "instaladores/" (sin "old/", que son versiones anteriores).
# Usa los mismos secretos que respaldar.sh: BACKUP_GITHUB_TOKEN, DRIVE_APP_URL, DRIVE_APP_CLAVE.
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
CARPETA_INSTALADORES="${CARPETA_INSTALADORES:-instaladores}"
RAIZ="Instaladores y plugins"
FECHA="$(date -u +%Y-%m-%d_%H%M)"
TRABAJO="$(mktemp -d)"
trap 'rm -rf "$TRABAJO"' EXIT

puente() {
  local cuerpo
  cuerpo="$(jq -c --arg clave "$DRIVE_APP_CLAVE" '. + {clave: $clave}' <<<"$1")"
  curl -sSL --fail --retry 3 -H 'Content-Type: application/json' --data-binary "$cuerpo" "$DRIVE_APP_URL"
}

# carpeta RUTA...: deja en DESTINO el id de "Respaldo GitHub/Instaladores y plugins/<fecha_hora>/RUTA...".
declare -A CARPETAS=()
carpeta() {
  local clave="/$*" resp id
  if [[ -z "${CARPETAS[$clave]:-}" ]]; then
    resp="$(puente "$(jq -nc --arg r "$RAIZ" --arg f "$FECHA" '{accion:"carpeta", ruta:([$r, $f] + $ARGS.positional)}' --args "$@")")"
    id="$(jq -r '.id // empty' <<<"$resp")"
    [[ -n "$id" ]] || { echo "No se pudo crear la carpeta $clave: $(jq -r '.error // .' <<<"$resp")" >&2; return 1; }
    CARPETAS[$clave]="$id"
    [[ $# -eq 0 ]] && CARPETA_URL="$(jq -r '.url' <<<"$resp")"
  fi
  DESTINO="${CARPETAS[$clave]}"
}

# subir ARCHIVO NOMBRE [CARPETA...]
subir() {
  local archivo="$1" nombre="$2"; shift 2
  carpeta "$@" || return 1
  local destino="$DESTINO" tamano intento resp url
  tamano="$(stat -c %s "$archivo")"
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

# es_plugin ZIP: verdadero si el zip es un plugin de WordPress (un .php con cabecera "Plugin Name:").
es_plugin() {
  local php cabecera
  while read -r php; do
    cabecera="$(unzip -p "$1" "$php" 2>/dev/null | head -c 8192 || true)"
    grep -qiE '^[[:space:]/*#@]*Plugin Name:' <<<"$cabecera" && return 0
  done < <(zipinfo -1 "$1" 2>/dev/null | grep -E '^([^/]+/)?[^/]+\.php$' || true)
  return 1
}

echo "Comprobando el puente con Drive..."
if ! carpeta 2>"$TRABAJO/err"; then
  echo "::error::El puente con Drive respondió: $(head -c 300 "$TRABAJO/err" | tr '\n' ' ')"
  exit 1
fi

if [[ -n "${SOLO_REPOS:-}" ]]; then
  OWNER="$(gh api user --jq .login)"
  REPOS="$(tr ',' '\n' <<<"$SOLO_REPOS" | sed "s#^ *##; s# *\$##; /^\$/d; /\\//! s#^#$OWNER/#")"
else
  REPOS="$(gh api --paginate 'user/repos?affiliation=owner&per_page=100' --jq '.[].full_name')"
fi
echo "Destino: $CARPETA_URL"

lista="$TRABAJO/LEEME.txt"
{
  echo "Instaladores y plugins de GitHub, última versión ($FECHA)"
  echo
  echo "Plugins/       plugins de WordPress: Plugins > Añadir nuevo > Subir plugin. No cambies el nombre del zip."
  echo "Instaladores/  paquetes de sitios y otros instaladores, por repo y proyecto."
  echo "               Los paquetes de sitios se importan en Wakoo > Exportar / importar (primero el plugin Wakoo)."
  echo "Releases/      archivos de la última release de cada repo, si la tiene."
  echo
  echo "Las versiones anteriores siguen en GitHub (carpeta instaladores/old de cada repo)."
  echo
} > "$lista"
fallos=0; n_plugins=0; n_inst=0; n_rel=0

while read -r repo; do
  [[ -z "$repo" ]] && continue
  nombre="${repo#*/}"
  echo "::group::$repo"

  # 1) Carpeta "instaladores/" del repo (sin old/)
  if gh api "repos/$repo/contents/$CARPETA_INSTALADORES" --silent 2>/dev/null; then
    git="$TRABAJO/$nombre"
    url="https://x-access-token:${GH_TOKEN}@github.com/${repo}.git"
    if git clone --quiet --depth 1 --filter=blob:none --sparse "$url" "$git" \
       && git -C "$git" sparse-checkout set --no-cone "/$CARPETA_INSTALADORES/" "!/$CARPETA_INSTALADORES/old/"; then
      while IFS= read -r -d '' f; do
        rel="${f#"$git/$CARPETA_INSTALADORES/"}"
        base="$(basename "$rel")"
        sub="$(dirname "$rel")"
        case "$base" in README*|readme*|.*) continue ;; esac
        if [[ "$base" == *.zip ]] && es_plugin "$f"; then
          subir "$f" "$base" Plugins && { echo "- Plugins/$base  (de $repo: $CARPETA_INSTALADORES/$rel)" >> "$lista"; n_plugins=$((n_plugins+1)); } || fallos=$((fallos+1))
        else
          ruta=(Instaladores "$nombre"); [[ "$sub" != "." ]] && IFS=/ read -ra partes <<<"$sub" && ruta+=("${partes[@]}")
          subir "$f" "$base" "${ruta[@]}" && { echo "- $(IFS=/; echo "${ruta[*]}")/$base" >> "$lista"; n_inst=$((n_inst+1)); } || fallos=$((fallos+1))
        fi
      done < <(find "$git/$CARPETA_INSTALADORES" -path "$git/$CARPETA_INSTALADORES/old" -prune -o -type f -print0 | sort -z)
      [[ -f "$git/$CARPETA_INSTALADORES/README.md" ]] && subir "$git/$CARPETA_INSTALADORES/README.md" "LEEME-$nombre.md" Instaladores || true
    else
      echo "::warning::No pude descargar $repo"; fallos=$((fallos+1))
    fi
    rm -rf "$git"
  fi

  # 2) Última release de GitHub, si tiene archivos
  rel_json="$(gh api "repos/$repo/releases/latest" 2>/dev/null || true)"
  if [[ -n "$rel_json" ]] && jq -e '.assets | length > 0' <<<"$rel_json" >/dev/null 2>&1; then
    tag="$(jq -r .tag_name <<<"$rel_json")"
    while IFS=$'\t' read -r aid aname; do
      gh api -H 'Accept: application/octet-stream' "repos/$repo/releases/assets/$aid" > "$TRABAJO/asset" || { fallos=$((fallos+1)); continue; }
      if [[ "$aname" == *.zip ]] && es_plugin "$TRABAJO/asset"; then
        subir "$TRABAJO/asset" "$aname" Plugins && { echo "- Plugins/$aname  (release $tag de $repo)" >> "$lista"; n_plugins=$((n_plugins+1)); } || fallos=$((fallos+1))
      else
        subir "$TRABAJO/asset" "$aname" Releases "$nombre" && { echo "- Releases/$nombre/$aname  ($tag)" >> "$lista"; n_rel=$((n_rel+1)); } || fallos=$((fallos+1))
      fi
      rm -f "$TRABAJO/asset"
    done < <(jq -r '.assets[] | [.id, .name] | @tsv' <<<"$rel_json")
  fi
  echo "::endgroup::"
done <<<"$REPOS"

subir "$lista" "LEEME.txt" || true

echo "Listo: $n_plugins plugins, $n_inst instaladores y $n_rel archivos de releases en $CARPETA_URL"
{
  echo "### Instaladores y plugins"
  echo "$n_plugins plugins, $n_inst instaladores y $n_rel archivos de releases copiados a [Google Drive]($CARPETA_URL)."
  if ((fallos)); then echo; echo "Fallaron $fallos archivos."; fi
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
((fallos == 0))
