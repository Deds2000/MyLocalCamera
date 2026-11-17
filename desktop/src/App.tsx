import Shell from "@/app/Shell";
import { useTauriEvents } from "@/hooks/useTauriEvents";
import { ApprovalFlow } from "@/features/approval/ApprovalFlow";

function App() {
  useTauriEvents();
  return (
    <>
      <Shell />
      <ApprovalFlow />
    </>
  );
}

export default App;
