import { act, fireEvent, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { renderWithProviders } from "@localcamera/shared/test";
import { beforeEach, describe, expect, it, vi } from "vitest";
import type { ConnectionEvent, PendingApprovalEvent } from "@/lib/tauri";
import { createMockTauriAdapter, createTauriClient } from "@/lib/tauri";
import { useTauriEvents } from "@/hooks/useTauriEvents";
import { createAppStore } from "@/store";
import { ApprovalFlow, type ApprovalNotificationController, type ApprovalWindowController } from "./ApprovalFlow";

function pending(requestId: number, name: string, timeoutS = 30): PendingApprovalEvent {
  return { requestId, deviceId: `phone-${requestId}`, name, model: "Mock Phone", ip: "127.0.0.1", timeoutS };
}

function connection(state: ConnectionEvent["state"], deviceId: string | null): ConnectionEvent {
  return {
    state,
    sessionId: null,
    deviceId,
    name: null,
    model: null,
    transport: null,
    ip: null,
    errorCode: state === "idle" ? "timeout" : null,
    requestedPort: null,
    effectivePort: null,
  };
}

async function setup(overrides: {
  windowController?: ApprovalWindowController;
  notifications?: ApprovalNotificationController;
} = {}) {
  const adapter = createMockTauriAdapter();
  const client = createTauriClient(adapter);
  const store = createAppStore(client);
  function EventBridge() {
    useTauriEvents(client, store);
    return null;
  }
  const ui = await renderWithProviders(
    <>
      <EventBridge />
      <ApprovalFlow
        store={store}
        windowController={overrides.windowController ?? normalWindow()}
        notifications={overrides.notifications ?? notificationApi()}
      />
    </>,
  );
  return { adapter, client, store, ui };
}

async function flushEventRegistration() {
  await act(async () => {
    await Promise.resolve();
    await Promise.resolve();
    await Promise.resolve();
    await Promise.resolve();
  });
}

function normalWindow(): ApprovalWindowController {
  return {
    isMinimized: vi.fn().mockResolvedValue(false),
    unminimize: vi.fn().mockResolvedValue(undefined),
    show: vi.fn().mockResolvedValue(undefined),
    setFocus: vi.fn().mockResolvedValue(undefined),
  };
}

function notificationApi(): ApprovalNotificationController {
  return {
    isPermissionGranted: vi.fn().mockResolvedValue(true),
    requestPermission: vi.fn().mockResolvedValue("granted"),
    sendNotification: vi.fn(),
  };
}

beforeEach(() => {
  localStorage.clear();
  vi.useRealTimers();
});

describe("ApprovalFlow (F3-T05)", () => {
  it("FT-3.07 ignora um segundo pedido sem empilhar diálogos", async () => {
    const { adapter, store } = await setup();
    await flushEventRegistration();

    await act(async () => {
      adapter.emit("trust://pending", pending(1, "Primeiro celular"));
      adapter.emit("trust://pending", pending(2, "Segundo celular"));
    });

    expect(await screen.findByTestId("approval-dialog")).toBeInTheDocument();
    expect(screen.getByTestId("approval-title")).toHaveTextContent("Primeiro celular");
    expect(screen.getAllByTestId("approval-dialog")).toHaveLength(1);
    expect(store.getState().trust.pending?.requestId).toBe(1);
  });

  it("UT-3.21 começa focado em Recusar; Enter imediato rejeita sem aprovar", async () => {
    const user = userEvent.setup();
    const { adapter, client, store } = await setup();
    const invoke = vi.spyOn(client, "reject");
    const approve = vi.spyOn(client, "approve");
    await flushEventRegistration();
    await act(async () => adapter.emit("trust://pending", pending(3, "Pixel 8")));

    const rejectButton = await screen.findByTestId("approval-reject");
    await waitFor(() => expect(document.activeElement).toBe(rejectButton));
    await user.keyboard("{Enter}");

    expect(invoke).toHaveBeenCalledWith(3);
    expect(approve).not.toHaveBeenCalled();
    expect(screen.getByTestId("approval-dialog")).toBeInTheDocument();
    expect(store.getState().trust.pendingAction).toEqual({ requestId: 3, kind: "reject" });
  });

  it("Esc e clique fora recusam sem fechar o diálogo", async () => {
    const user = userEvent.setup();
    const { adapter, client } = await setup();
    const reject = vi.spyOn(client, "reject");
    await flushEventRegistration();
    await act(async () => adapter.emit("trust://pending", pending(4, "Pixel 8")));
    await screen.findByTestId("approval-dialog");

    await user.keyboard("{Escape}");
    expect(reject).toHaveBeenCalledWith(4);
    expect(screen.getByTestId("approval-dialog")).toBeInTheDocument();

    await act(async () => adapter.emit("session://connection", connection("idle", null)));
    await act(async () => adapter.emit("trust://pending", pending(41, "Outro Pixel")));
    await screen.findByTestId("approval-dialog");
    fireEvent.pointerDown(screen.getByTestId("alert-dialog-overlay"));
    expect(screen.getByTestId("approval-dialog")).toBeInTheDocument();
    expect(reject).toHaveBeenCalledWith(41);
    expect(reject).toHaveBeenCalledTimes(2);
  });

  it("Tab move o foco sem aprovar implicitamente", async () => {
    const user = userEvent.setup();
    const { adapter, client } = await setup();
    const approve = vi.spyOn(client, "approve");
    await flushEventRegistration();
    await act(async () => adapter.emit("trust://pending", pending(5, "Pixel 8")));

    const approveOnce = await screen.findByTestId("approval-once");
    await waitFor(() => expect(document.activeElement).toBe(screen.getByTestId("approval-reject")));
    await user.tab();
    expect(document.activeElement).toBe(approveOnce);
    expect(approve).not.toHaveBeenCalled();
  });

  it("timer reflete timeoutS e rejeita ao zerar; o evento do servidor fecha", async () => {
    vi.useFakeTimers();
    const { adapter, client, store } = await setup();
    const reject = vi.spyOn(client, "reject");
    await flushEventRegistration();
    await act(async () => adapter.emit("trust://pending", pending(6, "Pixel 8", 2)));
    expect(screen.getByTestId("approval-timer")).toHaveTextContent("2 s");

    await act(async () => vi.advanceTimersByTimeAsync(2_000));
    expect(reject).toHaveBeenCalledWith(6);
    expect(store.getState().trust.pendingAction).toEqual({ requestId: 6, kind: "reject" });
    expect(screen.getByTestId("approval-dialog")).toBeInTheDocument();

    await act(async () => adapter.emit("session://connection", connection("idle", null)));
    expect(store.getState().trust.pending).toBeNull();
    expect(screen.queryByTestId("approval-dialog")).not.toBeInTheDocument();
  });

  it("mantém o modal até confirmação do servidor após approve(always)", async () => {
    const user = userEvent.setup();
    const { adapter, client } = await setup();
    const approve = vi.spyOn(client, "approve");
    await flushEventRegistration();
    await act(async () => adapter.emit("trust://pending", pending(7, "Pixel 8")));

    await user.click(await screen.findByTestId("approval-always"));
    expect(approve).toHaveBeenCalledWith(7, "always");
    expect(screen.getByTestId("approval-dialog")).toBeInTheDocument();

    await act(async () => adapter.emit("session://connection", connection("streaming", "phone-7")));
    await waitFor(() => expect(screen.queryByTestId("approval-dialog")).not.toBeInTheDocument());
  });

  it("restaura e foca a janela minimizada antes da notificação localizada", async () => {
    const windowController: ApprovalWindowController = {
      isMinimized: vi.fn().mockResolvedValue(true),
      unminimize: vi.fn().mockResolvedValue(undefined),
      show: vi.fn().mockResolvedValue(undefined),
      setFocus: vi.fn().mockResolvedValue(undefined),
    };
    const notifications = notificationApi();
    const { adapter } = await setup({ windowController, notifications });
    await flushEventRegistration();
    await act(async () => adapter.emit("trust://pending", pending(8, "Pixel 8")));
    await screen.findByTestId("approval-dialog");

    await waitFor(() => expect(windowController.setFocus).toHaveBeenCalledOnce());
    expect(windowController.unminimize).toHaveBeenCalledOnce();
    expect(windowController.show).toHaveBeenCalledOnce();
    expect(notifications.sendNotification).toHaveBeenCalledWith({
      title: "LocalCamera",
      body: "Um aparelho quer se conectar",
    });
  });
});
