// F2-T03 — UT-2.08 (selectScreen), UT-2.09 (reasonToI18nKey), UT-2.12 (backAction).

import { describe, expect, it } from "vitest";
import {
  backAction,
  errorBodyKey,
  errorReasonFromEventCode,
  initialState,
  knownPcTarget,
  reducer,
  reasonToI18nKey,
  selectScreen,
  type AppState,
  type Connection,
  type ErrorCase,
  type ReconnectStageCode,
  type Target,
} from "./connection";

const TARGET: Target = {
  name: "DESKTOP-X",
  host: "192.168.0.10",
  port: 48650,
  rawUri: null,
  token: null,
};

const allGranted = { camera: "granted", mic: "granted", notifications: "granted" } as const;

function state(connection: Connection, patch: Partial<AppState> = {}): AppState {
  return {
    ...initialState,
    permissions: { ...allGranted },
    permissionsDone: true,
    connection,
    ...patch,
  };
}

describe("selectScreen — tabela §3.1 (UT-2.08)", () => {
  it("permissões obrigatórias pendentes → Permissões (qualquer estado de conexão)", () => {
    // Câmera desconhecida (primeira execução).
    expect(selectScreen(initialState)).toBe("permissions");
    // Câmera negada permanentemente.
    expect(
      selectScreen({
        ...initialState,
        permissions: { camera: "denied", mic: "granted", notifications: "granted" },
        permissionsDone: true,
      }),
    ).toBe("permissions");
    // Câmera concedida, mas o fluxo de permissões não foi concluído.
    expect(
      selectScreen({ ...initialState, permissions: { ...allGranted }, permissionsDone: false }),
    ).toBe("permissions");
  });

  it("Idle → Home/Scan/Manual/KnownPcs conforme a rota local", () => {
    expect(selectScreen(state({ kind: "idle" }))).toBe("home");
    expect(selectScreen(state({ kind: "idle" }, { route: "scan" }))).toBe("scan");
    expect(selectScreen(state({ kind: "idle" }, { route: "manual" }))).toBe("manual");
    expect(selectScreen(state({ kind: "idle" }, { route: "knownPcs" }))).toBe("knownPcs");
  });

  it("Connecting/Pending/Streaming/Reconnecting/Erro → tela correspondente", () => {
    expect(selectScreen(state({ kind: "connecting", target: TARGET, at: 0 }))).toBe("connecting");
    expect(selectScreen(state({ kind: "pending", target: TARGET, timeoutS: 30 }))).toBe("awaiting");
    expect(selectScreen(state({ kind: "streaming", target: TARGET }))).toBe("streaming");
    // Reconectando é sobreposição na Transmitindo (§3.8) — mesma tela.
    expect(selectScreen(state({ kind: "reconnecting", target: TARGET }))).toBe("streaming");
    expect(selectScreen(state({ kind: "error", reason: "revoked", target: TARGET }))).toBe("error");
  });
});

describe("reasonToI18nKey — mapeamento por código (UT-2.09)", () => {
  const expected: Record<string, ErrorCase> = {
    bad_token: "badToken",
    not_approved: "notApproved",
    revoked: "revoked",
    busy: "busy",
    version_mismatch: "version",
    timeout: "generic",
    protocol_error: "generic",
    bad_audio_ticket: "generic",
  };

  it.each(Object.entries(expected))("%s → %s", (reason, want) => {
    expect(reasonToI18nKey(reason)).toBe(want);
  });

  it.each([
    ["denied_not_approved", "not_approved", "notApproved"],
    ["denied_revoked", "revoked", "revoked"],
    ["bye_version_mismatch", "version_mismatch", "version"],
    ["app_not_visible", "app_not_visible", "generic"],
  ])("normalizes native event code %s → %s → %s", (code, reason, want) => {
    const normalized = errorReasonFromEventCode(code);
    expect(normalized).toBe(reason);
    expect(reasonToI18nKey(normalized)).toBe(want);
  });

  it("razão desconhecida (qualquer texto da rede) → generic, sem o texto vazar", () => {
    const raw = "texto-arbitrario-da-rede";
    const key = reasonToI18nKey(raw);
    expect(key).toBe("generic");
    expect(key).not.toContain(raw);
  });

  it("a chave de corpo também é por código (versões por lado)", () => {
    expect(errorBodyKey("bad_token")).toBe("common.errors.bad_token");
    expect(errorBodyKey("version_mismatch", "pc")).toBe("common.errors.version_mismatch.pc");
    expect(errorBodyKey("version_mismatch", "phone")).toBe("common.errors.version_mismatch.phone");
    expect(errorBodyKey("nada-conhecido")).toBe("common.errors.generic");
  });
});

describe("backAction — botão voltar por tela (UT-2.12)", () => {
  it("sheet aberto → fecha o sheet (em qualquer tela)", () => {
    expect(backAction(state({ kind: "idle" }, { sheet: "settings" }))).toEqual({
      kind: "closeSheet",
    });
    expect(backAction(state({ kind: "streaming", target: TARGET }, { sheet: "settings" }))).toEqual(
      { kind: "closeSheet" },
    );
  });

  it("Home → sai do app (idem tela de Permissões)", () => {
    expect(backAction(state({ kind: "idle" }))).toEqual({ kind: "exitApp" });
    expect(backAction(initialState)).toEqual({ kind: "exitApp" });
    expect(
      backAction({
        ...initialState,
        permissions: { ...allGranted },
        permissionsDone: false,
      }),
    ).toEqual({ kind: "exitApp" });
  });

  it("Scan/Manual/KnownPcs → volta à Home", () => {
    expect(backAction(state({ kind: "idle" }, { route: "scan" }))).toEqual({ kind: "goHome" });
    expect(backAction(state({ kind: "idle" }, { route: "manual" }))).toEqual({ kind: "goHome" });
    expect(backAction(state({ kind: "idle" }, { route: "knownPcs" }))).toEqual({ kind: "goHome" });
  });

  it("Conectando/Aguardando → cancela a tentativa e volta à Home", () => {
    expect(backAction(state({ kind: "connecting", target: TARGET, at: 0 }))).toEqual({
      kind: "cancelAndHome",
    });
    expect(backAction(state({ kind: "pending", target: TARGET, timeoutS: 30 }))).toEqual({
      kind: "cancelAndHome",
    });
  });

  it("Transmitindo: 'tela apagada' ligado → minimiza; desligado → confirma parar", () => {
    expect(backAction(state({ kind: "streaming", target: TARGET }))).toEqual({
      kind: "minimizeApp",
    }); // padrão settings.background = true
    expect(
      backAction(
        state(
          { kind: "streaming", target: TARGET },
          {
            settings: { background: false, keepScreenOn: false },
          },
        ),
      ),
    ).toEqual({ kind: "confirmStop" });
    expect(
      backAction(
        state(
          { kind: "reconnecting", target: TARGET },
          {
            settings: { background: false, keepScreenOn: false },
          },
        ),
      ),
    ).toEqual({ kind: "confirmStop" });
  });

  it("Erro definitivo → volta à Home", () => {
    expect(backAction(state({ kind: "error", reason: "busy", target: TARGET }))).toEqual({
      kind: "goHome",
    });
  });
});

describe("PCs conhecidos — identidade persistente", () => {
  const pc = {
    pcId: "11111111-1111-4111-8111-111111111111",
    name: "DESKTOP-X",
    host: "192.168.0.10",
    port: 48650,
    lastSeenMs: 123,
  };

  it("reconecta usando pcId, não token vazio nem endereço como identidade", () => {
    expect(knownPcTarget(pc)).toEqual({
      name: pc.name,
      host: pc.host,
      port: pc.port,
      rawUri: null,
      token: null,
      pcId: pc.pcId,
    });
  });

  it("hidrata/substitui e esquece por pcId (nomes duplicados não colidem)", () => {
    const second = { ...pc, pcId: "22222222-2222-4222-8222-222222222222" };
    const hydrated = reducer(initialState, { type: "KPC_REPLACE", pcs: [pc, second] });
    const added = reducer(hydrated, { type: "KPC_ADD", pc: { ...pc, lastSeenMs: 456 } });
    expect(added.knownPcs).toEqual([second, { ...pc, lastSeenMs: 456 }]);

    const forgotten = reducer(added, { type: "KPC_FORGET", pcId: pc.pcId });
    expect(forgotten.knownPcs).toEqual([second]);
  });
});

// F5-T09 — etapa da cadeia de reconexão na sobreposição (§3.8).
describe("RECONNECT_PROGRESS — etapa da cadeia de reconexão (F5-T09)", () => {
  const reconnecting = (stage?: ReconnectStageCode): Connection =>
    stage ? { kind: "reconnecting", target: TARGET, stage } : { kind: "reconnecting", target: TARGET };

  it("atualiza a etapa só em reconexão e ignora repetição", () => {
    const s0 = state(reconnecting());
    const s1 = reducer(s0, { type: "RECONNECT_PROGRESS", stage: "discovery" });
    expect(s1.connection).toEqual({ kind: "reconnecting", target: TARGET, stage: "discovery" });
    // Mesma etapa de novo → estado equivalente (sem ruído).
    expect(reducer(s1, { type: "RECONNECT_PROGRESS", stage: "discovery" }).connection).toEqual(
      s1.connection,
    );
    const s2 = reducer(s1, { type: "RECONNECT_PROGRESS", stage: "lastAddresses" });
    expect(s2.connection).toEqual({
      kind: "reconnecting",
      target: TARGET,
      stage: "lastAddresses",
    });
    const s3 = reducer(s2, { type: "RECONNECT_PROGRESS", stage: "failed" });
    expect(s3.connection).toEqual({ kind: "reconnecting", target: TARGET, stage: "failed" });
  });

  it("fora de reconexão não muda nada (connecting/streaming/idle/error)", () => {
    const cases: Connection[] = [
      { kind: "connecting", target: TARGET, at: 0 },
      { kind: "streaming", target: TARGET },
      { kind: "idle" },
      { kind: "error", reason: "busy", target: TARGET },
    ];
    for (const conn of cases) {
      const s = state(conn);
      expect(reducer(s, { type: "RECONNECT_PROGRESS", stage: "failed" }).connection).toBe(conn);
    }
  });

  it("código desconhecido (texto da rede) é ignorado — só os três códigos", () => {
    const s = state(reconnecting("discovery"));
    const bogus = reducer(s, {
      type: "RECONNECT_PROGRESS",
      stage: "falha-da-rede" as ReconnectStageCode,
    });
    expect(bogus.connection).toBe(s.connection);
  });

  it("RECONNECTING preserva a forma atual (sem etapa por padrão)", () => {
    const s = reducer(state({ kind: "streaming", target: TARGET }), { type: "RECONNECTING" });
    expect(s.connection).toStrictEqual({ kind: "reconnecting", target: TARGET });
  });
});
