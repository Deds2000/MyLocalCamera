import { useEffect, useState } from "react";
import type { TauriClient, VcamStateInfo } from "@/lib/tauri";

export const VCAM_POLL_MS = 2000;

export type VcamSnapshot =
  | { status: "loading" }
  | { status: "ready"; info: VcamStateInfo }
  | { status: "failed" };

/** Consulta periodicamente `vcam_state` (dados reais do backend; nada é inferido aqui). */
export function useVcamState(client: TauriClient, intervalMs = VCAM_POLL_MS): VcamSnapshot {
  const [snap, setSnap] = useState<VcamSnapshot>({ status: "loading" });
  useEffect(() => {
    let alive = true;
    const poll = () => {
      client.getVcamState().then(
        (info) => alive && setSnap({ status: "ready", info }),
        () => alive && setSnap({ status: "failed" }),
      );
    };
    poll();
    const id = setInterval(poll, intervalMs);
    return () => {
      alive = false;
      clearInterval(id);
    };
  }, [client, intervalMs]);
  return snap;
}
