#!/bin/bash
# Registra (idempotente) el hook claude-deck-status en ~/.claude/settings.json,
# como entrada adicional en cada evento, sin tocar los hooks existentes
# (p. ej. los de la integración de iTerm2). Hace backup antes de escribir y no
# toca el archivo si no hay nada que cambiar.
set -euo pipefail

CONFIG_DIR="${CLAUDE_CONFIG_DIR:-$HOME/.claude}"
SETTINGS="${CLAUDE_SETTINGS:-$CONFIG_DIR/settings.json}"
HOOK="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/claude-deck-status"
EVENTS=(SessionStart UserPromptSubmit PreToolUse PostToolUse PostToolBatch PostToolUseFailure PermissionRequest PermissionDenied Elicitation ElicitationResult Notification SubagentStart SubagentStop PreCompact PostCompact Stop StopFailure SessionEnd)
# Eventos que sólo existen desde cierta versión de Claude Code. Una versión anterior muestra un
# aviso ("Unknown hook event … was ignored") en cada arranque, así que se registran sólo si la
# versión instalada los conoce. Formato: Evento:versión-mínima.
GATED=(PostModelSwitch:2.1.251 Interrupt:2.1.335)

command -v jq >/dev/null || { echo "Falta jq (brew install jq)"; exit 1; }
[[ -f "$SETTINGS" ]] || { mkdir -p "$(dirname "$SETTINGS")"; echo '{}' > "$SETTINGS"; }

backup() { cp "$SETTINGS" "$SETTINGS.bak.$(date +%Y%m%d%H%M%S)"; }

if [[ "${1:-}" == "--uninstall" ]]; then
  backup
  jq --arg hook "$HOOK" '
    .hooks |= with_entries(
      .value |= map(select((.hooks // []) | any(.command == $hook) | not))
    ) | .hooks |= with_entries(select(.value | length > 0))
  ' "$SETTINGS" > "$SETTINGS.tmp" && mv "$SETTINGS.tmp" "$SETTINGS"
  echo "Hook eliminado de $SETTINGS"
  exit 0
fi

# Versión de Claude Code: la CLI si está a mano; si no, la que declaran las sesiones abiertas
# (~/.claude/sessions/<pid>.json). Vacío si no se puede saber.
cc_version() {
  if [[ -n "${CLAUDE_DECK_CC_VERSION+x}" ]]; then echo "$CLAUDE_DECK_CC_VERSION"; return; fi
  local bin v
  for bin in "$(command -v claude 2>/dev/null || true)" "$HOME/.local/bin/claude" /opt/homebrew/bin/claude /usr/local/bin/claude; do
    [[ -n "$bin" && -x "$bin" ]] || continue
    v="$("$bin" --version 2>/dev/null | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)"
    [[ -n "$v" ]] && { echo "$v"; return; }
  done
  cat "$CONFIG_DIR"/sessions/*.json 2>/dev/null \
    | jq -rs '[.[].version? | strings | select(test("^[0-9]+\\.[0-9]+\\.[0-9]+"))] | max_by(split(".") | map(tonumber? // 0)) // empty' 2>/dev/null || true
}

version="$(cc_version)"
skipped=()
for g in "${GATED[@]}"; do
  ev="${g%%:*}"; min="${g##*:}"
  if [[ -n "$version" ]] && jq -ne --arg v "$version" --arg min "$min" \
      '[$v, $min] | map(split(".") | map(tonumber? // 0)) | .[0] >= .[1]' >/dev/null 2>&1; then
    EVENTS+=("$ev")
  else
    skipped+=("$ev (≥ $min)")
  fi
done

new="$(jq --arg hook "$HOOK" --argjson events "$(printf '%s\n' "${EVENTS[@]}" | jq -R . | jq -s .)" '
  .hooks //= {} |
  reduce $events[] as $ev (.;
    if ((.hooks[$ev] // []) | any((.hooks // []) | any(.command == $hook)))
    then .
    else .hooks[$ev] = ((.hooks[$ev] // []) + [{hooks: [{type: "command", command: $hook, timeout: 5}]}])
    end
  )
' "$SETTINGS")"

if [[ "$(jq -S . "$SETTINGS")" == "$(jq -S . <<<"$new")" ]]; then
  echo "Hook ya registrado en $SETTINGS (sin cambios)."
else
  backup
  printf '%s\n' "$new" > "$SETTINGS.tmp" && mv "$SETTINGS.tmp" "$SETTINGS"
  echo "Hook registrado en $SETTINGS para: ${EVENTS[*]}"
  echo "Reiniciá las sesiones de Claude Code para que tomen el hook."
fi
if (( ${#skipped[@]} )); then
  echo "Sin registrar (Claude Code ${version:-de versión desconocida}): ${skipped[*]}. Actualizá Claude Code y volvé a correr este script."
fi
