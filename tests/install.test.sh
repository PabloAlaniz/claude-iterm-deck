#!/bin/bash
# Tests de hooks/install.sh: idempotencia, eventos según la versión de Claude Code y --uninstall.
set -euo pipefail
cd "$(dirname "$0")/.."
DIR="$(mktemp -d)"
export CLAUDE_SETTINGS="$DIR/settings.json" CLAUDE_CONFIG_DIR="$DIR"
fail=0
expect() { # expect <jq-expr> <esperado> <descripción>
  local got; got="$(jq -r "$1" "$CLAUDE_SETTINGS" 2>/dev/null || echo "(sin archivo)")"
  if [[ "$got" == "$2" ]]; then echo "  ok   $3"; else echo "  FAIL $3: esperado '$2', obtenido '$got'"; fail=1; fi
}
backups() { find "$DIR" -name 'settings.json.bak.*' | wc -l | tr -d ' '; }

echo "hook: install.sh"
echo '{"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"/otro/hook"}]}]}}' > "$CLAUDE_SETTINGS"

CLAUDE_DECK_CC_VERSION=2.1.300 hooks/install.sh >/dev/null
expect '.hooks.Stop | length' 2 "se agrega junto a los hooks existentes"
expect '.hooks.Stop[0].hooks[0].command' /otro/hook "sin tocarlos"
expect '.model' opus "ni el resto del archivo"
expect '.hooks.PostModelSwitch | length' 1 "registra eventos que la versión instalada conoce"
expect '.hooks | has("Interrupt")' false "y no los que todavía no conoce"
expect '.hooks | has("TaskCreated")' false "no registra eventos que el hook no usa"

n="$(backups)"
CLAUDE_DECK_CC_VERSION=2.1.300 hooks/install.sh >/dev/null
expect '.hooks.Stop | length' 2 "es idempotente"
[[ "$(backups)" == "$n" ]] && echo "  ok   sin cambios no hace backup" || { echo "  FAIL sin cambios no debe hacer backup"; fail=1; }

CLAUDE_DECK_CC_VERSION=2.1.335 hooks/install.sh >/dev/null
expect '.hooks.Interrupt | length' 1 "al actualizar Claude Code registra los eventos nuevos"

CLAUDE_DECK_CC_VERSION="" hooks/install.sh >/dev/null
expect '.hooks.Interrupt | length' 1 "con versión desconocida no duplica ni quita"

hooks/install.sh --uninstall >/dev/null
expect '.hooks | keys | join(",")' Stop "--uninstall quita sólo nuestro hook"
expect '.hooks.Stop[0].hooks[0].command' /otro/hook "y conserva los ajenos"

rm -rf "$DIR"
exit $fail
