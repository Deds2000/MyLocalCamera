// F6-T03: função que a UI usa para pedir SET ao celular. Só marca como
// pendente depois que o backend aceitou (critério "Não faça" do cartão).
import type { StoreApi } from "zustand/vanilla";
import { tauri, type TauriClient } from "@/lib/tauri";
import { appStore, type AppStore } from "@/store";
import type { SetItem } from "@/store/camera";

/** Envia o SET; só marca como pendente depois que o backend aceitou. Devolve se enviou. */
export async function setCameraValues(
  items: SetItem[],
  store: StoreApi<AppStore> = appStore,
  client: TauriClient = tauri,
): Promise<boolean> {
  try {
    await client.invoke<void>("send_camera_set", { items });
  } catch {
    store.getState().notifyCamera("settingNotSent");
    return false;
  }
  store.getState().markCameraPending(items, Date.now());
  return true;
}
