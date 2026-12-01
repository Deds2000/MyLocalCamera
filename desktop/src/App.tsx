import Shell from "@/app/Shell";
import { useTauriEvents } from "@/hooks/useTauriEvents";
import { ApprovalFlow } from "@/features/approval/ApprovalFlow";
import { Toaster } from "@/components/ui/sonner";

function App() {
  useTauriEvents();
  return (
    <>
      <Shell />
      <ApprovalFlow />
      <Toaster />
    </>
  );
}

export default App;
