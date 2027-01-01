import assert from "node:assert/strict";
import { describe, it } from "node:test";

import type { Slot } from "../src/logic.ts";
import { renderAnswer, renderInfo, renderTab } from "../src/render.ts";

const NOW = 1_800_000_000_000;

/** SVG (texto) de una tecla renderizada como data URI. */
const decode = (uri: string) => Buffer.from(uri.split(",")[1], "base64").toString("utf8");

const slot = (over: Partial<Slot> = {}): Slot => ({
  sessionId: "A", pid: 1, project: "mi-proyecto", status: "idle", kind: "", detail: "", cwd: "/x/mi-proyecto",
  tabId: "1", windowId: "w1", tabIndex: 0, permissionMode: "", model: "", agents: 0, background: 0, effort: "",
  suggestion: "", error: "", lastEvent: "", ts: Math.floor(NOW / 1000) - 30, transcriptPath: "", claudeSessionId: "",
  ...over,
});

describe("renderTab", () => {
  it("Stop reciente = listo; con tareas en segundo plano lo indica", () => {
    assert.match(decode(renderTab(slot({ lastEvent: "Stop" }), 0, { now: NOW })), />listo</);
    assert.match(decode(renderTab(slot({ lastEvent: "Stop", background: 2 }), 0, { now: NOW })), />listo · bg ×2</);
  });

  it("un turno interrumpido no se muestra como listo", () => {
    const svg = decode(renderTab(slot({ lastEvent: "Interrupt" }), 0, { now: NOW }));
    assert.match(svg, />interrumpido</);
    assert.doesNotMatch(svg, />listo</);
  });

  it("error: etiqueta del tipo conocido, o el detalle si no se conoce", () => {
    assert.match(decode(renderTab(slot({ status: "error", error: "rate_limit", detail: "API Error: Rate limit reached" }), 0)), />límite de uso</);
    assert.match(decode(renderTab(slot({ status: "error", error: "unknown", detail: "algo raro" }), 0)), />algo raro</);
  });

  it("escapa el texto que viene de la sesión", () => {
    const svg = decode(renderTab(slot({ status: "waiting", kind: "question", detail: "<b> & 'x'" }), 0));
    assert.doesNotMatch(svg, /<b>/);
    assert.match(svg, /&lt;b&gt;/);
  });
});

describe("renderInfo / renderAnswer", () => {
  it("info muestra modelo y esfuerzo", () => {
    const svg = decode(renderInfo(slot({ model: "claude-opus-5", effort: "high" })));
    assert.match(svg, />Opus 5</);
    assert.match(svg, />esfuerzo</);
    assert.match(svg, />high</);
  });

  it("la tecla 2 muestra la regla sugerida en un permiso", () => {
    const svg = decode(renderAnswer(slot({ status: "waiting", kind: "permission", suggestion: "Bash(npm test:*)" }), "2"));
    assert.match(svg, />siempre</);
    assert.match(svg, /Bash\(npm/);
  });
});
