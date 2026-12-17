#!/usr/bin/env bash
# Respalda todos los repositorios de GitHub de la cuenta en Google Drive.
# Cada repo se guarda como un archivo .bundle con todo su historial
# (ramas, tags y commits). Para restaurarlo: git clone repo.bundle
#
# Variables de entorno:
#   GH_TOKEN       token de GitHub con permiso de lectura de tus repos
#   DRIVE_DESTINO  carpeta remota de rclone, p. ej. "gdrive:Respaldo GitHub"
#   SOLO_REPOS     (opcional) lista separada por comas para respaldar solo esos
set -euo pipefail

: "${GH_TOKEN:?Falta el secreto BACKUP_GITHUB_TOKEN}"
DRIVE_DESTINO="${DRIVE_DESTINO:-gdrive:Respaldo GitHub}"
FECHA="$(date -u +%Y-%m-%d_%H%M)"
DESTINO="$DRIVE_DESTINO/$FECHA"
TRABAJO="$(mktemp -d)"
trap 'rm -rf "$TRABAJO"' EXIT

echo "Buscando tus repositorios..."
if [[ -n "${SOLO_REPOS:-}" ]]; then
  OWNER="$(gh api user --jq .login)"
  REPOS="$(tr ',' '\n' <<<"$SOLO_REPOS" | sed "s#^ *##; s# *\$##; /^\$/d; /\\//! s#^#$OWNER/#")"
else
  REPOS="$(gh api --paginate 'user/repos?affiliation=owner&per_page=100' --jq '.[].full_name')"
fi
TOTAL=$(wc -l <<<"$REPOS")
echo "Se van a respaldar $TOTAL repositorios en: $DESTINO"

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
     && rclone copyto "$TRABAJO/$nombre.bundle" "$DESTINO/$nombre.bundle" --drive-chunk-size 64M; then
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

rclone copyto "$resumen" "$DESTINO/LEEME.txt"

echo "Listo: $ok de $TOTAL repositorios respaldados en $DESTINO"
{
  echo "### Respaldo terminado"
  echo "$ok de $TOTAL repositorios copiados a \`$DESTINO\`."
  if ((${#fallos[@]})); then echo; echo "Fallaron: ${fallos[*]}"; fi
} >> "${GITHUB_STEP_SUMMARY:-/dev/null}"
((${#fallos[@]} == 0))
