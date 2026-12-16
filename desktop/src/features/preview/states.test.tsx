import { act, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { I18nextProvider } from "react-i18next";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { createI18n } from "@localcamera/shared/i18n";
import { toast } from "sonner";
import {
  createMockTauriAdapter,
  createTauriClient,
  DECODE_RECOVERED_EVENT,
  type ConnectionEvent,
  type MockTauriAdapter,
  type TauriClient,
} from "@/lib/tauri";
import { createAppStore } from "@/store";
import { PreviewArea } from "./PreviewArea";
import { invoke } from "@tauri-apps/api/core";

const toastMocks = vi.hoisted(() => ({ success: vi.fn() }));
vi.mock("sonner", () => ({ toast: toastMocks }));
vi.mock("@tauri-apps/api/core", () => ({ invoke: vi.fn(async () => undefined) }));
vi.mock("@tauri-apps/api/window", () => ({
  getCurrentWindow: () => ({ show: vi.fn(async () => undefined), setFocus: vi.fn(async () => undefined) }),
}));
vi.mock("@/hooks/useShortcuts", () => ({ useShortcuts: vi.fn() }));
vi.mock("@/components/PreviewFrame", () => ({
  PreviewFrame: ({ children }: { children: React.ReactNode }) => (
    <div data-testid="preview-frame">{children}</div>
  ),
}));
vi.mock("./EmptyState", () => ({
  EmptyState: () => <div data-testid="preview-empty-state" />,
}));
vi.mock("./PreviewCanvas", () => ({
  PreviewCanvas: ({ onError }: { onError?: () => void }) => (
    <div data-testid="preview-canvas" onClick={onError} />
  ),
}));
vi.mock("./PreviewOverlays", () => ({
  PreviewOverlays: () => <div data-testid="preview-overlays" />,
}));
vi.mock("./Toolbar", () => ({
  Toolbar: () => <div data-testid="preview-toolbar" />,
}));

const event = (state: ConnectionEvent["state"], errorCode: string | null = null): ConnectionEvent => ({
  state,
  sessionId: null,
  deviceId: null,
  name: null,
  model: null,
  transport: null,
  ip: null,
  errorCode,
  requestedPort: null,
  effectivePort: null,
});

describe("PreviewArea states", () => {
  let store: ReturnType<typeof createAppStore>;
  let i18n: Awaited<ReturnType<typeof createI18n>>;
  let adapter: MockTauriAdapter;
  let client: TauriClient;

  beforeEach(async () => {
    vi.clearAllMocks();
    adapter = createMockTauriAdapter();
    client = createTauriClient(adapter);
    store = createAppStore(client);
    i18n = await createI18n("en");
  });

  const mount = () => render(
    <I18nextProvider i18n={i18n}>
      <PreviewArea width={1280} store={store} client={client} />
    </I18nextProvider>,
  );

  it("renders empty, connecting, and pending states distinctly", () => {
    const view = mount();
    expect(screen.getByTestId("preview-empty-state")).toBeInTheDocument();

    act(() => store.getState().applyConnectionEvent(event("connecting")));
    expect(screen.getByTestId("preview-connecting")).toHaveTextContent("Connecting…");
    expect(screen.queryByTestId("preview-toolbar")).not.toBeInTheDocument();

    act(() => {
      store.getState().applyPendingApproval({
        requestId: 1,
        deviceId: "device",
        name: "Test phone",
        model: "Model",
        ip: "127.0.0.1",
        timeoutS: 30,
      });
      store.getState().applyConnectionEvent(event("pending"));
    });
    expect(screen.getByTestId("preview-pending")).toHaveTextContent("Waiting for your approval");
    expect(screen.getByRole("button", { name: "Show prompt" })).toBeInTheDocument();
    view.unmount();
  });

  it("keeps the canvas under reconnecting overlay and shows stats chips while live", () => {
    mount();
    act(() => {
      store.getState().applyCameraState({
        rev: 1,
        camera: { mode: "single", active: "back" },
        video: { width: 1920, height: 1080, fps: 30, bitrateKbps: 8_000 },
        presentation: { mirror: { back: false, front: false }, rotation: { back: 0, front: 0 } },
        audio: { enabled: false, gain: 1 },
      });
      store.getState().applyStatsEvent({
        sessionId: "session",
        fps: 30,
        bitrateKbps: 8_000,
        rttMs: 90,
        lost: 2,
      });
      store.getState().applyConnectionEvent(event("streaming"));
    });
    expect(screen.getByTestId("preview-canvas")).toBeInTheDocument();
    const canvas = screen.getByTestId("preview-canvas");
    expect(screen.getByTestId("preview-overlays")).toBeInTheDocument();
    expect(screen.getByTestId("preview-toolbar")).toBeInTheDocument();

    act(() => store.getState().applyConnectionEvent(event("reconnecting")));
    expect(screen.getByTestId("preview-canvas")).toBe(canvas);
    expect(screen.getByTestId("preview-reconnecting")).toHaveTextContent("Reconnecting… (waiting for phone)");
    act(() => store.getState().applyConnectionEvent(event("connecting")));
    expect(screen.getByTestId("preview-canvas")).toBe(canvas);
    expect(screen.getByTestId("preview-reconnecting")).toHaveTextContent("Reconnecting… (connecting to phone)");
    expect(screen.getByTestId("preview-overlays")).toBeInTheDocument();
    expect(screen.queryByTestId("preview-toolbar")).not.toBeInTheDocument();
  });

  it("overrides the frame presentation only while a change for the active camera is pending", () => {
    mount();
    const state = (rev: number, active: string, mirrorBack: boolean) => ({
      rev,
      camera: { mode: "single", active },
      video: { width: 1920, height: 1080, fps: 30, bitrateKbps: 8_000 },
      presentation: { mirror: { back: mirrorBack, front: true }, rotation: { back: 90, front: 0 } },
      audio: { enabled: false, gain: 1 },
    });
    const lastCall = () => vi.mocked(invoke).mock.lastCall;

    act(() => void store.getState().applyCameraState(state(1, "back", false)));
    expect(lastCall()).toEqual(["clear_preview_presentation"]);

    act(() => store.getState().markCameraPending(
      [{ key: "presentation.mirror.back", value: true }], Date.now(),
    ));
    expect(lastCall()).toEqual(["set_preview_presentation", { mirror: true, rotation: 90 }]);

    // O STATE confirma: os quadros seguintes já vêm com o valor do decoder.
    act(() => void store.getState().applyCameraState(state(2, "back", true)));
    expect(lastCall()).toEqual(["clear_preview_presentation"]);

    // Troca de câmera: os quadros da traseira continuam chegando até a captura
    // reconfigurar, então o espelho da frontal não pode ser imposto a eles.
    vi.mocked(invoke).mockClear();
    act(() => store.getState().markCameraPending(
      [{ key: "camera.active", value: "front" }], Date.now(),
    ));
    act(() => void store.getState().applyCameraState(state(3, "front", true)));
    expect(vi.mocked(invoke).mock.calls.map((call) => call[0]))
      .not.toContain("set_preview_presentation");
  });

  it("maps error codes to localized recovery and pairing actions", () => {
    mount();
    act(() => store.getState().applyConnectionEvent(event("error", "protocol_error")));
    expect(screen.getByTestId("preview-error")).toHaveTextContent(
      "Communication failed. Trying to reconnect.",
    );

    fireEvent.click(screen.getByRole("button", { name: "Pair again" }));
    expect(store.getState().ui.activeTab).toBe("connection");
  });

  it("turns preview transport failures into the error state", () => {
    mount();
    act(() => store.getState().applyConnectionEvent(event("streaming")));
    fireEvent.click(screen.getByTestId("preview-canvas"));
    expect(screen.getByTestId("preview-error")).toHaveTextContent(
      "The preview could not be displayed. Disconnect and reconnect your phone.",
    );
  });

  it("ends the reconnect wait at its deadline unless a session resumes", () => {
    vi.useFakeTimers();
    try {
      const view = mount();
      act(() => store.getState().applyConnectionEvent(event("streaming")));
      act(() => store.getState().applyConnectionEvent(event("reconnecting", "connection_lost")));
      act(() => vi.advanceTimersByTime(29_999));
      expect(screen.getByTestId("preview-reconnecting")).toBeInTheDocument();
      act(() => vi.advanceTimersByTime(1));
      expect(screen.getByTestId("preview-error")).toHaveTextContent("The phone did not reconnect.");
      act(() => store.getState().applyConnectionEvent(event("streaming")));
      expect(screen.getByTestId("preview-canvas")).toBeInTheDocument();
      view.unmount();
    } finally {
      vi.useRealTimers();
    }
  });

  it("coalesces recovery events into one toast and removes the listener on unmount", async () => {
    const listen = vi.spyOn(client, "listen");
    const view = mount();
    await waitFor(() =>
      expect(listen).toHaveBeenCalledWith(DECODE_RECOVERED_EVENT, expect.any(Function)),
    );
    adapter.emit(DECODE_RECOVERED_EVENT, null);
    adapter.emit(DECODE_RECOVERED_EVENT, null);
    expect(toast.success).toHaveBeenCalledOnce();
    expect(toast.success).toHaveBeenCalledWith("Video resumed after an error.", {
      id: "preview-decode-recovered",
    });
    view.unmount();
    adapter.emit(DECODE_RECOVERED_EVENT, null);
    expect(toast.success).toHaveBeenCalledOnce();
  });
});
