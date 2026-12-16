import Shell from "@/app/Shell";
import { useTauriEvents } from "@/hooks/useTauriEvents";
import { useDevicePrefs } from "@/features/camera/useDevicePrefs";
import { useCameraNotices } from "@/features/camera/useCameraNotices";
import { ApprovalFlow } from "@/features/approval/ApprovalFlow";
import { Toaster } from "@/components/ui/sonner";

function App() {
  useTauriEvents();
  useDevicePrefs();
  useCameraNotices();
  return (
    <>
      <Shell />
      <ApprovalFlow />
      <Toaster />
    </>
  );
}

export default App;
