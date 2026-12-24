#!/usr/bin/env bash
# Reúne en Google Drive la última versión de todos los instaladores y plugins de tus repos.
#
#   Respaldo GitHub/Instaladores y plugins/<fecha_hora>/Plugins/<archivo>.zip
#       todos los plugins de WordPress (zip con "Plugin Name:"): solo la versión más nueva de
#       cada uno, aunque esté en varios repos o en una release
#   Respaldo GitHub/Instaladores y plugins/<fecha_hora>/Instaladores/<repo>/<proyecto>/<archivo>
#       el resto de instaladores (paquetes de sitios, datos...) de la carpeta "instaladores".
#       Los zips van tal cual, listos para instalar. Lo que no es un zip (PDF, audios, videos)
#       va comprimido en un solo <carpeta>-archivos.zip por carpeta.
#   Respaldo GitHub/Instaladores y plugins/<fecha_hora>/Releases/<repo>/<archivo>
#       los archivos de la última release de GitHub de cada repo, si tiene
#
# De cada repo se toma su carpeta "instaladores/" (o "instalar/" o "instalador/") (sin "old/", que son versiones anteriores).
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
# Nombres de carpeta que se buscan en cada repo (se usa la primera que exista).
# magensystem usa "instalar/" y magenmail "instalador/".
CARPETAS_INSTALADORES="${CARPETAS_INSTALADORES:-instaladores instalar instalador}"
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

# info_plugin ZIP: si el zip es un plugin de WordPress (un .php con cabecera "Plugin Name:"),
# escribe "<archivo principal>|<nombre del plugin><TAB><versión>" y devuelve verdadero.
info_plugin() {
  local php cabecera nombre version
  while read -r php; do
    cabecera="$(unzip -p "$1" "$php" 2>/dev/null | head -c 8192 || true)"
    if grep -qiE '^[[:space:]/*#@]*Plugin Name:' <<<"$cabecera"; then
      nombre="$(grep -iEm1 '^[[:space:]/*#@]*Plugin Name:' <<<"$cabecera" | sed -E 's/.*Plugin Name:[[:space:]]*//I; s/[[:space:]]*$//' || true)"
      version="$(grep -iEm1 '^[[:space:]/*#@]*Version:' <<<"$cabecera" | sed -E 's/.*Version:[[:space:]]*//I; s/[[:space:]]*$//' || true)"
      printf '%s|%s\t%s\n' "$php" "$nombre" "${version:-0}"
      return 0
    fi
  done < <(zipinfo -1 "$1" 2>/dev/null | grep -E '^([^/]+/)?[^/]+\.php$' || true)
  return 1
}

# Los plugins se juntan primero en PLUGINS y al final se sube solo la versión más nueva de cada uno
# (si dos zips distintos tienen la misma versión, como Wakoo y Wakoo con Prymebase dentro, van los dos).
PLUGINS="$TRABAJO/plugins"; mkdir -p "$PLUGINS"; n_cand=0
# candidato ZIP NOMBRE ORIGEN INFO
candidato() {
  n_cand=$((n_cand+1))
  local d="$PLUGINS/$n_cand"; mkdir -p "$d"
  cp "$1" "$d/zip"
  printf '%s\t%s\t%s\n' "$4" "$2" "$3" > "$d/info"   # clave, versión, nombre, origen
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
  echo "               Los *-archivos.zip no se instalan: llevan PDF, audios o videos y se descomprimen."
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

  # 1) Carpeta "instaladores/" (o "instalar/", "instalador/") del repo (sin old/)
  CARPETA_INSTALADORES=""
  for c in $CARPETAS_INSTALADORES; do
    if gh api "repos/$repo/contents/$c" --silent 2>/dev/null; then CARPETA_INSTALADORES="$c"; break; fi
  done
  if [[ -n "$CARPETA_INSTALADORES" ]]; then
    git="$TRABAJO/$nombre"
    url="https://x-access-token:${GH_TOKEN}@github.com/${repo}.git"
    if git clone --quiet --depth 1 --filter=blob:none --sparse "$url" "$git" \
       && git -C "$git" sparse-checkout set --no-cone "/$CARPETA_INSTALADORES/" "!/$CARPETA_INSTALADORES/old/"; then
      while IFS= read -r -d '' f; do
        rel="${f#"$git/$CARPETA_INSTALADORES/"}"
        base="$(basename "$rel")"
        sub="$(dirname "$rel")"
        case "$base" in README*|readme*|.*) continue ;; esac
        # Los archivos sueltos se juntan en un zip por carpeta (abajo). Las guías se quedan legibles.
        if [[ "$base" != *.zip && "$base" != LEEME* ]]; then
          mkdir -p "$TRABAJO/sueltos/$sub"
          mv "$f" "$TRABAJO/sueltos/$sub/$base"
          continue
        fi
        # Los zips en partes (para hostings con límite de subida) se quedan con su proyecto.
        if [[ "$base" == *.zip && "$base" != *parte* ]] && info="$(info_plugin "$f")"; then
          candidato "$f" "$base" "$repo: $CARPETA_INSTALADORES/$rel" "$info"
        else
          ruta=(Instaladores "$nombre"); [[ "$sub" != "." ]] && IFS=/ read -ra partes <<<"$sub" && ruta+=("${partes[@]}")
          subir "$f" "$base" "${ruta[@]}" && { echo "- $(IFS=/; echo "${ruta[*]}")/$base" >> "$lista"; n_inst=$((n_inst+1)); } || fallos=$((fallos+1))
        fi
      done < <(find "$git/$CARPETA_INSTALADORES" -path "$git/$CARPETA_INSTALADORES/old" -prune -o -type f -print0 | sort -z)
      # Un <carpeta>-archivos.zip por cada carpeta con archivos sueltos, junto a sus instaladores.
      if [[ -d "$TRABAJO/sueltos" ]]; then
        while IFS= read -r -d '' dir; do
          [[ -n "$(find "$dir" -maxdepth 1 -type f -print -quit)" ]] || continue
          sub="${dir#"$TRABAJO/sueltos"}"; sub="${sub#/}"
          base="$(basename "${sub:-$nombre}")-archivos.zip"
          ruta=(Instaladores "$nombre"); [[ -n "$sub" ]] && IFS=/ read -ra partes <<<"$sub" && ruta+=("${partes[@]}")
          rm -f "$TRABAJO/sueltos.zip"
          if (cd "$dir" && find . -maxdepth 1 -type f -printf '%f\n' | sort | zip -q "$TRABAJO/sueltos.zip" -@) \
             && subir "$TRABAJO/sueltos.zip" "$base" "${ruta[@]}"; then
            echo "- $(IFS=/; echo "${ruta[*]}")/$base  (comprimido: descomprímelo para usarlo)" >> "$lista"; n_inst=$((n_inst+1))
          else
            fallos=$((fallos+1))
          fi
        done < <(find "$TRABAJO/sueltos" -type d -print0 | sort -z)
        rm -rf "$TRABAJO/sueltos" "$TRABAJO/sueltos.zip"
      fi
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
      if [[ "$aname" == *.zip ]] && info="$(info_plugin "$TRABAJO/asset")"; then
        candidato "$TRABAJO/asset" "$aname" "release $tag de $repo" "$info"
      else
        subir "$TRABAJO/asset" "$aname" Releases "$nombre" && { echo "- Releases/$nombre/$aname  ($tag)" >> "$lista"; n_rel=$((n_rel+1)); } || fallos=$((fallos+1))
      fi
      rm -f "$TRABAJO/asset"
    done < <(jq -r '.assets[] | [.id, .name] | @tsv' <<<"$rel_json")
  fi
  echo "::endgroup::"
done <<<"$REPOS"

# Plugins: solo la versión más nueva de cada uno, sin copias idénticas.
echo "::group::Plugins"
{ echo; echo "Plugins (versión más nueva de cada uno):"; } >> "$lista"
declare -A SUBIDO_NOMBRE=()
subidos=()
while IFS=$'\t' read -r clave; do
  [[ -z "$clave" ]] && continue
  mas_nueva="$(for d in "$PLUGINS"/*/; do IFS=$'\t' read -r k v _ <"$d/info"; [[ "$k" == "$clave" ]] && echo "$v" || true; done | sort -V | tail -1)"
  for d in "$PLUGINS"/*/; do
    IFS=$'\t' read -r k v base origen <"$d/info"
    [[ "$k" == "$clave" && "$v" == "$mas_nueva" ]] || continue
    repetido=false
    for s in "${subidos[@]+"${subidos[@]}"}"; do cmp -s "$s" "$d/zip" && { repetido=true; break; }; done
    $repetido && continue
    nombre="$base"
    [[ -n "${SUBIDO_NOMBRE[$nombre]:-}" ]] && nombre="${base%.zip}-${n_plugins}.zip"
    if subir "$d/zip" "$nombre" Plugins; then
      echo "- Plugins/$nombre  ${k#*|} $v  (de $origen)" >> "$lista"
      subidos+=("$d/zip"); SUBIDO_NOMBRE[$nombre]=1; n_plugins=$((n_plugins+1))
    else
      fallos=$((fallos+1))
    fi
  done
done < <(cat "$PLUGINS"/*/info 2>/dev/null | cut -f1 | sort -u)
echo "::endgroup::"

subir "$lista" "LEEME.txt" || true

echo "Listo: $n_plugins plugins, $n_inst instaladores y $n_rel archivos de releases en $CARPETA_URL"
{
  echo "### Instaladores y plugins"
  echo "$n_plugins plugins, $n_inst instaladores y $n_rel archivos de releases copiados a [Google Drive]($CARPETA_URL)."
  if ((fallos)); then echo; echo "Fallaron $fallos archivos."; fi
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
((fallos == 0))
