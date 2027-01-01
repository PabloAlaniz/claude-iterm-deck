#!/bin/bash
# Tests del hook: cada fixture es un JSON de evento; se comprueba el estado resultante.
set -euo pipefail
cd "$(dirname "$0")/.."
HOOK=./hooks/claude-deck-status
DIR="$(mktemp -d)"
export CLAUDE_DECK_STATE_DIR="$DIR" ITERM_SESSION_ID="w0t0p0:ABCDEF01-0000-4000-8000-000000000001"
FILE="$DIR/ABCDEF01-0000-4000-8000-000000000001.json"
fail=0

run() { printf '%s' "$1" | "$HOOK"; }
expect() { # expect <jq-expr> <esperado> <descripción>
  local got; got="$(jq -r "$1" "$FILE" 2>/dev/null || echo "(sin archivo)")"
  if [[ "$got" == "$2" ]]; then echo "  ok   $3"; else echo "  FAIL $3: esperado '$2', obtenido '$got'"; fail=1; fi
}

echo "hook: claude-deck-status"
run '{"hook_event_name":"SessionStart","session_id":"s1","cwd":"/x/proj","transcript_path":"/t.jsonl","permission_mode":"plan","model":"claude-opus-5"}'
expect .status idle "SessionStart → idle"
expect .permission_mode plan "guarda permission_mode"
expect .model claude-opus-5 "guarda model"
expect .transcript_path /t.jsonl "guarda transcript_path"

run '{"hook_event_name":"UserPromptSubmit","cwd":"/x/proj"}'
expect .status working "UserPromptSubmit → working"
expect .model claude-opus-5 "conserva model del evento anterior"

run '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"npm   test\n--watch"},"cwd":"/x/proj"}'
expect .kind tool "PreToolUse → kind tool"
expect .detail '$ npm test --watch' "resumen de Bash colapsa espacios"

run '{"hook_event_name":"PreToolUse","tool_name":"Edit","tool_input":{"file_path":"/a/b/foo.ts"},"cwd":"/x/proj"}'
expect .detail foo.ts "resumen de Edit = basename"

run '{"hook_event_name":"PermissionRequest","tool_name":"Bash","tool_input":{"command":"npm test"},"permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"npm test:*"}],"behavior":"allow","destination":"session"}],"cwd":"/x/proj"}'
expect .status waiting "PermissionRequest → waiting"
expect .kind permission "kind permission"
expect .suggestion 'Bash(npm test:*)' "suggestion desde permission_suggestions"

run '{"hook_event_name":"Notification","notification_type":"permission_prompt","message":"Claude needs your permission to use Bash","cwd":"/x/proj"}'
expect .detail '$ npm test' "el aviso permission_prompt no pisa el detalle del PermissionRequest"
expect .suggestion 'Bash(npm test:*)' "ni la regla sugerida"

run '{"hook_event_name":"SubagentStart","agent_id":"a1","agent_type":"Explore","model":"claude-haiku-4-5","cwd":"/x/proj"}'
run '{"hook_event_name":"SubagentStart","agent_id":"a2","agent_type":"Plan","cwd":"/x/proj"}'
run '{"hook_event_name":"SubagentStart","agent_id":"a2","agent_type":"Plan","cwd":"/x/proj"}'
expect .agents 2 "SubagentStart cuenta subagentes distintos (por agent_id)"
expect .status waiting "no cambian el status"
expect .event PermissionRequest "ni el evento que lo causó"
expect .model claude-opus-5 "el model de un subagente no pisa el de la sesión"
run '{"hook_event_name":"TaskCreated","task_id":"1","task_subject":"x","cwd":"/x/proj"}'
expect .agents 2 "TaskCreated (lista de tareas) no cuenta como agente"
run '{"hook_event_name":"SubagentStop","agent_id":"a1","cwd":"/x/proj"}'
run '{"hook_event_name":"SubagentStop","agent_id":"","agent_type":"","cwd":"/x/proj"}'
expect .agents 1 "SubagentStop resta sólo los que había (los agentes internos no)"

run '{"hook_event_name":"Notification","notification_type":"auth_success","cwd":"/x/proj"}'
expect .status waiting "Notification irrelevante no toca el estado"
run '{"hook_event_name":"Notification","notification_type":"idle_prompt","cwd":"/x/proj"}'
expect .status idle "idle_prompt → idle"

run '{"hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"¿Qué DB?"}]},"cwd":"/x/proj"}'
expect .kind question "AskUserQuestion → question"
expect .detail '¿Qué DB?' "detalle = pregunta"
run '{"hook_event_name":"PreToolUse","tool_name":"ExitPlanMode","tool_input":{},"cwd":"/x/proj"}'
expect .kind plan "ExitPlanMode → plan"

run '{"hook_event_name":"PostToolUseFailure","tool_name":"Bash","tool_input":{"command":"ls"},"error":"exit 1","cwd":"/x/proj"}'
expect .status working "PostToolUseFailure → working"
expect .error 'exit 1' "guarda error"
run '{"hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"/a/x.ts"},"effort":{"level":"high"},"model":"claude-opus-5","cwd":"/x/proj"}'
expect .effort high "guarda effort.level"
run '{"hook_event_name":"PostModelSwitch","from_model":"claude-opus-5","to_model":"claude-sonnet-5","source":"command","cwd":"/x/proj"}'
expect .model claude-sonnet-5 "PostModelSwitch actualiza el modelo"
expect .detail x.ts "sin tocar el estado"

run '{"hook_event_name":"PreCompact","trigger":"auto","cwd":"/x/proj"}'
expect .compacting true "PreCompact marca compacting"
expect .status working "y conserva el status"
run '{"hook_event_name":"SessionStart","source":"compact","cwd":"/x/proj"}'
expect .status working "SessionStart source=compact no pasa a idle a mitad de un turno"
run '{"hook_event_name":"PostCompact","trigger":"auto","cwd":"/x/proj"}'
expect .compacting false "PostCompact lo desmarca"

run '{"hook_event_name":"PermissionRequest","tool_name":"Edit","tool_input":{"file_path":"/a/b/foo.ts"},"permission_suggestions":[{"type":"setMode","mode":"acceptEdits","destination":"session"}],"cwd":"/x/proj"}'
expect .suggestion 'modo acceptEdits' "suggestion de tipo setMode"

run '{"hook_event_name":"StopFailure","error":"rate_limit","error_details":"429 Too Many Requests","last_assistant_message":"API Error: Rate limit reached","cwd":"/x/proj"}'
expect .status error "StopFailure → error"
expect .error rate_limit "error = tipo de error"
expect .detail 'API Error: Rate limit reached' "detalle = texto del error"

run '{"hook_event_name":"UserPromptSubmit","session_title":"mi sesión","cwd":"/x/proj"}'
expect .title 'mi sesión' "guarda session_title"
run '{"hook_event_name":"Interrupt","source":"user","reason":"stop","cwd":"/x/proj"}'
expect .status idle "Interrupt → idle (Stop no corre al interrumpir)"
expect .event Interrupt "guarda el evento Interrupt"

run '{"hook_event_name":"SubagentStart","agent_id":"b1","cwd":"/x/proj"}'
run '{"hook_event_name":"Stop","background_tasks":[{"id":"t1","type":"subagent","status":"running"},{"id":"t2","type":"shell","status":"running"}],"cwd":"/x/proj"}'
expect .status idle "Stop → idle"
expect .background 2 "Stop cuenta las tareas en segundo plano"
expect .agents 1 "y conserva los subagentes que siguen corriendo"
run '{"hook_event_name":"PostToolUse","tool_name":"Bash","tool_input":{"command":"ls"},"agent_id":"b1","cwd":"/x/proj"}'
expect .status idle "tools de un subagente en segundo plano no marcan working"
run '{"hook_event_name":"Notification","notification_type":"idle_prompt","cwd":"/x/proj"}'
expect .event Stop "idle_prompt no pisa el Stop (sigue siendo listo)"

run '{"hook_event_name":"UserPromptSubmit","cwd":"/x/proj"}'
run '{"hook_event_name":"Stop","cwd":"/x/proj"}'
expect .status idle "Stop → idle"
expect .agents 0 "Stop resetea agentes"
expect .event Stop "guarda el evento"

run '{"hook_event_name":"SessionEnd"}'
[[ -f "$FILE" ]] && { echo "  FAIL SessionEnd debía borrar el archivo"; fail=1; } || echo "  ok   SessionEnd borra el archivo"

ITERM_SESSION_ID="" run '{"hook_event_name":"Stop"}'
[[ -f "$FILE" ]] && { echo "  FAIL sin ITERM_SESSION_ID no debe escribir"; fail=1; } || echo "  ok   sin ITERM_SESSION_ID no escribe"

rm -rf "$DIR"
exit $fail
