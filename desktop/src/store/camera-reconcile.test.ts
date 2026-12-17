import { describe, expect, it } from "vitest";
import { addPending, expire, reduceState, type CameraStateEvent, type ReconcileState } from "./camera-reconcile";

function state(rev: number, patch: Partial<CameraStateEvent> = {}): CameraStateEvent {
  return {
    rev,
    camera: { mode: "single", active: "back" },
    video: { width: 1920, height: 1080, fps: 30, bitrateKbps: 8000, bitrateAuto: true },
    presentation: { mirror: { back: false, front: false }, rotation: { back: 0, front: 0 } },
    audio: { enabled: false, gain: 1 },
    ...patch,
  };
}
const empty: ReconcileState = { cameraState: null, lastRev: -1, pending: {} };
const at = (rev: number, pending = {}): ReconcileState => ({ cameraState: state(rev), lastRev: rev, pending });

describe("reconciliação do STATE (UT-6.06)", () => {
  it("aceita o primeiro STATE", () => {
    expect(reduceState(empty, state(1)).next.lastRev).toBe(1);
  });
  it("ignora rev antigo", () => {
    const current = at(5);
    expect(reduceState(current, state(4)).next).toBe(current);
  });
  it("ignora duplicado sem rejeição", () => {
    const current = at(5);
    expect(reduceState(current, state(5)).next).toBe(current);
  });
  it("aceita o mesmo rev quando traz rejeição e apaga o pendente", () => {
    const current = at(5, { "video.fps": { value: 7, sentAt: 0 } });
    const out = reduceState(current, state(5, { rejected: [{ key: "video.fps", reason: "out_of_range" }] }));
    expect(out.rejected).toHaveLength(1);
    expect(out.next.pending).toEqual({});
  });
  it("apaga o pendente confirmado e mantém o que ainda não chegou", () => {
    const current = at(5, {
      "camera.active": { value: "front", sentAt: 0 },
      "video.bitrateKbps": { value: 4000, sentAt: 0 },
    });
    const out = reduceState(current, state(6, { camera: { mode: "single", active: "front" } }));
    expect(Object.keys(out.next.pending)).toEqual(["video.bitrateKbps"]);
  });
  it("expira depois de 2 s", () => {
    const pending = addPending({}, [{ key: "video.fps", value: 30 }], 1_000);
    expect(expire(pending, 3_000)).toBe(pending);
    expect(expire(pending, 3_001)).toEqual({});
  });
});

describe("ação mais nova (UT-6.07)", () => {
  it("substitui a pendente da mesma chave", () => {
    const first = addPending({}, [{ key: "video.bitrateKbps", value: 4000 }], 0);
    const second = addPending(first, [{ key: "video.bitrateKbps", value: 6000 }], 100);
    expect(second["video.bitrateKbps"]).toEqual({ value: 6000, sentAt: 100 });
  });
});

describe("fora de ordem e duplicado (FT-6.03)", () => {
  it("5, 4, 5, 6 termina em 6 sem passar pelo 4", () => {
    let current = empty;
    const seen: number[] = [];
    for (const rev of [5, 4, 5, 6]) {
      current = reduceState(current, state(rev)).next;
      seen.push(current.lastRev);
    }
    expect(seen).toEqual([5, 5, 5, 6]);
  });
});

describe("controles 1.2 (UT-10.06)", () => {
  const withControls = (zoom: number): Partial<CameraStateEvent> => ({
    controls: { zoom, lens: "main", ev: 0, aeLock: false, focus: { mode: "auto" } },
  });

  it("UT-10.06a: STATE com o valor limpa o pendente de controls.zoom e controls.focus.mode", () => {
    const current = at(5, {
      "controls.zoom": { value: 2, sentAt: 0 },
      "controls.focus.mode": { value: "locked", sentAt: 0 },
    });
    const out = reduceState(current, state(6, { controls: { zoom: 2, lens: "main", ev: 0, aeLock: false, focus: { mode: "locked" } } }));
    expect(out.next.pending).toEqual({});
    expect(out.next.cameraState?.controls?.zoom).toBe(2);
  });

  it("UT-10.06a: rejected out_of_range remove o otimista e o STATE segue o do celular", () => {
    const current = at(5, { "controls.zoom": { value: 9, sentAt: 0 } });
    const out = reduceState(current, state(5, { ...withControls(1), rejected: [{ key: "controls.zoom", reason: "out_of_range" }] }));
    expect(out.rejected).toEqual([{ key: "controls.zoom", reason: "out_of_range" }]);
    expect(out.next.pending).toEqual({});
    expect(out.next.cameraState?.controls?.zoom).toBe(1);
  });

  it("mantém o pendente enquanto o STATE ainda traz o valor antigo", () => {
    const current = at(5, { "controls.zoom": { value: 2, sentAt: 0 } });
    expect(Object.keys(reduceState(current, state(6, withControls(1))).next.pending)).toEqual(["controls.zoom"]);
  });

  it("UT-10.06b: STATE 1.1 sem controls deixa controls indefinido, sem erro", () => {
    const out = reduceState(empty, state(1));
    expect(out.next.cameraState?.controls).toBeUndefined();
    expect(out.rejected).toEqual([]);
  });
});
