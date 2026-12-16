import Shell from "@/app/Shell";
import { useTauriEvents } from "@/hooks/useTauriEvents";
import { useDevicePrefs } from "@/features/camera/useDevicePrefs";
import { useAudioPrefs } from "@/features/audio/useAudioPrefs";
import { useCameraNotices } from "@/features/camera/useCameraNotices";
import { ApprovalFlow } from "@/features/approval/ApprovalFlow";
import { Toaster } from "@/components/ui/sonner";

function App() {
  useTauriEvents();
  useDevicePrefs();
  useAudioPrefs();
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
