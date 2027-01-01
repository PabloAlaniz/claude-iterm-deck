/**
 * Lógica pura (sin I/O) para derivar los slots del deck a partir de las fuentes:
 *  - sesiones de iTerm2 (`it2 session list`), en orden ventana → tab → pane
 *  - procesos `claude` por tty (`ps`)
 *  - `~/.claude/sessions/<pid>.json` que escribe Claude Code (status busy/waiting/idle, name)
 *  - archivos del hook claude-deck-status (waiting, kind, detail, modo, agentes…)
 */

export type Status = "working" | "waiting" | "idle" | "error";
export type Kind = "permission" | "plan" | "question" | "tool" | "";

export type Slot = {
  sessionId: string;
  pid: number;
  project: string;
  status: Status;
  kind: Kind;
  detail: string;
  cwd: string;
  tabId: string;
  windowId: string;
  tabIndex: number;
  permissionMode: string;
  model: string;
  agents: number;
  /** Tareas en segundo plano vivas cuando terminó el último turno (pueden despertar la sesión). */
  background: number;
  effort: string;
  suggestion: string;
  error: string;
  lastEvent: string;
  ts: number;
  transcriptPath: string;
  claudeSessionId: string;
};

export type ItermSession = {
  id: string;
  name: string;
  title: string;
  tab_id: string;
  window_id: string;
  tty: string;
};

export type ClaudeProcess = { pid: number; tty: string };

export type CcSessionFile = {
  pid: number;
  sessionId?: string;
  cwd?: string;
  status?: string;
  /** Con status "waiting": "permission prompt", "input needed", "sandbox request", "dialog open"… */
  waitingFor?: string;
  name?: string;
  kind?: string;
  updatedAt?: number;
  statusUpdatedAt?: number;
};

export type HookFile = {
  iterm_session_id: string;
  status: Status;
  kind?: Kind;
  detail?: string;
  event?: string;
  cwd?: string;
  project?: string;
  claude_session_id?: string;
  transcript_path?: string;
  permission_mode?: string;
  model?: string;
  effort?: string;
  title?: string;
  suggestion?: string;
  error?: string;
  agents?: number;
  background?: number;
  compacting?: boolean;
  ts: number;
};

export type Override = { status: Status; until: number; since: number };

export type DeriveInput = {
  sessions: ItermSession[];
  processes: ClaudeProcess[];
  ccFiles: CcSessionFile[];
  hookFiles: HookFile[];
  overrides: Map<string, Override>;
  now: number;
  maxSlots: number;
  tabIndex?: Map<string, number>;
};

export const MAX_SLOTS_DEFAULT = 7;

/** basename de un tty: "/dev/ttys004" → "ttys004" */
export function ttyName(tty: string): string {
  return tty.replace(/\\\//g, "/").split("/").pop() ?? tty;
}

/** "◐ mi-proyecto (claude)" → "mi-proyecto"; "✳ Plan (2.1.272)" → "Plan" */
export function cleanTitle(name: string): string {
  return name
    .replace(/^[^\p{L}\p{N}]+/u, "")
    .replace(/\s*\(claude\)\s*$/i, "")
    .replace(/\s*\(\d+\.\d+\.\d+\)\s*$/, "")
    .trim();
}

function ccStatus(s: string | undefined): Status {
  return s === "idle" ? "idle" : s === "waiting" ? "waiting" : "working";
}

/** Tipo de prompt según el `waitingFor` de Claude Code. */
function ccKind(waitingFor: string | undefined): Kind {
  if (waitingFor === "permission prompt" || waitingFor === "sandbox request") return "permission";
  if (waitingFor === "input needed") return "question";
  return "";
}

/** Un PreCompact sin su PostCompact deja de creerse pasado este tiempo. */
const COMPACT_MAX_S = 10 * 60;
/** Margen para considerar que Claude Code cambió de estado *después* del último evento del hook. */
const CC_NEWER_S = 2;

/** Texto corto para los tipos de error de `StopFailure`; "" si no se conoce (se muestra el detalle). */
export function errorLabel(code: string): string {
  switch (code) {
    case "rate_limit": return "límite de uso";
    case "authentication_failed": return "login vencido";
    case "oauth_org_not_allowed": return "org no permitida";
    case "account_on_hold": return "cuenta en pausa";
    case "billing_error": return "facturación";
    case "invalid_request": return "pedido inválido";
    case "model_not_found": return "modelo no existe";
    case "server_error": return "error del servidor";
    case "max_output_tokens": return "máx. de tokens";
    case "cloud_credential_error": return "credenciales cloud";
    default: return "";
  }
}

/**
 * Deriva los slots. Un slot por tab de iTerm (primer pane con Claude); orden de iTerm.
 * Estado: hook si existe y no está contradicho por un cambio de estado más reciente de Claude
 * Code (idle: se perdió un Stop; busy: el prompt se respondió en la terminal; waiting: un diálogo
 * sin evento de hook); si no, el status de Claude Code; override optimista (tras responder desde
 * el deck) encima.
 */
export function deriveSlots(input: DeriveInput): Slot[] {
  const { sessions, processes, ccFiles, hookFiles, overrides, now, maxSlots } = input;
  const pidByTty = new Map(processes.map((p) => [ttyName(p.tty), p.pid]));
  const ccByPid = new Map(ccFiles.map((f) => [f.pid, f]));
  const hookByUuid = new Map(hookFiles.map((f) => [f.iterm_session_id.toUpperCase(), f]));

  const slots: Slot[] = [];
  const tabsSeen = new Set<string>();
  sessions.forEach((session, i) => {
    const pid = pidByTty.get(ttyName(session.tty));
    if (pid === undefined) return;
    const tabKey = `${session.window_id}/${session.tab_id}`;
    if (tabsSeen.has(tabKey)) return;
    tabsSeen.add(tabKey);

    const cc = ccByPid.get(pid);
    const hook = hookByUuid.get(session.id.toUpperCase());

    let status: Status;
    let lastEvent = hook?.event ?? "";
    let ts = hook?.ts ?? Math.floor((cc?.statusUpdatedAt ?? cc?.updatedAt ?? now) / 1000);
    /** El estado sale del archivo de Claude Code (no del hook): kind/detail del hook ya no aplican. */
    let fromCc = !hook;
    const compacting = !!hook?.compacting && now / 1000 - hook.ts < COMPACT_MAX_S;
    if (hook) {
      status = compacting ? "working" : hook.status;
      const ccIdleAt = cc?.status === "idle" ? (cc.statusUpdatedAt ?? cc.updatedAt ?? 0) / 1000 : 0;
      const ccChangedAt = (cc?.statusUpdatedAt ?? 0) / 1000;
      if (ccIdleAt > hook.ts + CC_NEWER_S && (status === "working" || status === "waiting")) {
        // Claude Code dice idle y es más nuevo que el hook (se perdió un Stop): confiar en CC.
        status = "idle";
        lastEvent = "cc";
        ts = Math.floor(ccIdleAt);
        fromCc = true;
      } else if (ccChangedAt > hook.ts + CC_NEWER_S && status === "waiting" && cc?.status === "busy") {
        // El prompt se respondió en la terminal: no esperar al próximo evento del hook.
        status = "working";
        lastEvent = "cc";
        fromCc = true;
      } else if (ccChangedAt > hook.ts + CC_NEWER_S && status === "working" && cc?.status === "waiting") {
        // Diálogo que no dispara ningún evento del hook.
        status = "waiting";
        lastEvent = "cc";
        ts = Math.floor(ccChangedAt);
        fromCc = true;
      }
    } else {
      status = ccStatus(cc?.status);
    }

    const ov = overrides.get(session.id);
    if (ov && ov.until > now / 1000 && (!hook || hook.ts <= ov.since)) status = ov.status;

    let kind: Kind = "";
    let detail = "";
    if (status === "waiting") {
      kind = fromCc ? ccKind(cc?.waitingFor) : (hook?.kind ?? "");
      detail = fromCc ? "" : (hook?.detail ?? "");
    } else if (status === "working") {
      // Tras responder un prompt, su detalle (el comando, el archivo) es lo que está corriendo.
      kind = hook?.kind === "tool" ? "tool" : "";
      detail = compacting ? "compactando" : (hook?.detail ?? "");
    } else if (status === "error") {
      detail = hook?.detail ?? "";
    }

    slots.push({
      sessionId: session.id,
      pid,
      project: cc?.name || hook?.title || cleanTitle(session.name) || hook?.project || "claude",
      status,
      kind,
      detail,
      cwd: hook?.cwd || cc?.cwd || "",
      tabId: session.tab_id,
      windowId: session.window_id,
      tabIndex: input.tabIndex?.get(tabKey) ?? i,
      permissionMode: hook?.permission_mode ?? "",
      model: hook?.model ?? "",
      agents: hook?.agents ?? 0,
      background: status === "idle" && !fromCc ? (hook?.background ?? 0) : 0,
      effort: hook?.effort ?? "",
      suggestion: status === "waiting" && !fromCc ? (hook?.suggestion ?? "") : "",
      error: hook?.error ?? "",
      lastEvent,
      ts,
      transcriptPath: hook?.transcript_path ?? "",
      claudeSessionId: hook?.claude_session_id || cc?.sessionId || "",
    });
  });

  return prioritize(slots, maxSlots, now);
}

/**
 * Si hay más slots que teclas: mantener el orden de tabs pero ocultar primero las idle más
 * viejas (nunca waiting/error/working).
 */
export function prioritize(slots: Slot[], maxSlots: number, now: number): Slot[] {
  if (slots.length <= maxSlots) return slots;
  const rank = (s: Slot) => (s.status === "waiting" ? 3 : s.status === "error" ? 2 : s.status === "working" ? 1 : 0);
  const keep = new Set(
    [...slots]
      .sort((a, b) => rank(b) - rank(a) || b.ts - a.ts)
      .slice(0, maxSlots)
      .map((s) => s.sessionId),
  );
  void now;
  return slots.filter((s) => keep.has(s.sessionId));
}

/** Archivos del hook cuya sesión de iTerm ya no existe o no tiene Claude corriendo. */
export function orphanHookFiles(input: Pick<DeriveInput, "sessions" | "processes" | "hookFiles" | "now">): HookFile[] {
  const pidByTty = new Map(input.processes.map((p) => [ttyName(p.tty), p.pid]));
  const alive = new Set(
    input.sessions.filter((s) => pidByTty.has(ttyName(s.tty))).map((s) => s.id.toUpperCase()),
  );
  return input.hookFiles.filter(
    (f) => !alive.has(f.iterm_session_id.toUpperCase()) && input.now / 1000 - f.ts > 30,
  );
}

/** Slot "seleccionado" para las vistas densas: el elegido a mano, si no la waiting más antigua, si no el primero. */
export function pickSelected(slots: Slot[], manual: string | undefined): Slot | undefined {
  if (manual) {
    const s = slots.find((x) => x.sessionId === manual);
    if (s) return s;
  }
  const waiting = slots.filter((s) => s.status === "waiting").sort((a, b) => a.ts - b.ts);
  return waiting[0] ?? slots[0];
}

/** "claude-opus-5" → "Opus 5", "claude-sonnet-4-6" → "Sonnet 4.6" */
export function shortModel(model: string): string {
  const m = model.match(/claude-([a-z]+)-(\d+)(?:-(\d+))?/i);
  if (!m) return model.slice(0, 10);
  const name = m[1][0].toUpperCase() + m[1].slice(1);
  return `${name} ${m[2]}${m[3] ? "." + m[3] : ""}`;
}

/** Letra corta para el modo de permisos. */
export function modeBadge(mode: string): string {
  switch (mode) {
    case "plan": return "P";
    case "acceptEdits": return "A";
    case "auto": return "⚡";
    case "bypassPermissions": return "B";
    case "dontAsk": return "D";
    default: return "";
  }
}

/** "hace 12m" / "hace 2h" para idle viejos. */
export function ago(ts: number, now: number): string {
  const s = Math.max(0, Math.floor(now / 1000 - ts));
  if (s < 60) return "";
  if (s < 3600) return `hace ${Math.floor(s / 60)}m`;
  if (s < 86400) return `hace ${Math.floor(s / 3600)}h`;
  return `hace ${Math.floor(s / 86400)}d`;
}
