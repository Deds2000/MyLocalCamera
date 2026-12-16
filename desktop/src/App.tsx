import Shell from "@/app/Shell";
import { useTauriEvents } from "@/hooks/useTauriEvents";
import { useCameraNotices } from "@/features/camera/useCameraNotices";
import { ApprovalFlow } from "@/features/approval/ApprovalFlow";
import { Toaster } from "@/components/ui/sonner";

function App() {
  useTauriEvents();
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
