import { useCallback, useEffect, useRef, useState } from "react";

/** Valor local enquanto o usuário arrasta; `commit` roda uma vez, `delayMs` após o último movimento. */
export function useDebouncedCommit(external: number, commit: (value: number) => void, delayMs = 300) {
  const [draft, setDraft] = useState<number | null>(null);
  const timer = useRef<number | undefined>(undefined);
  const commitRef = useRef(commit);
  // Mantém o commit mais recente sem recriar `change` a cada render (evita atribuir ref no render).
  useEffect(() => {
    commitRef.current = commit;
  }, [commit]);

  useEffect(() => () => window.clearTimeout(timer.current), []);

  const change = useCallback((value: number) => {
    setDraft(value);
    window.clearTimeout(timer.current);
    timer.current = window.setTimeout(() => {
      setDraft(null);
      commitRef.current(value);
    }, delayMs);
  }, [delayMs]);

  return { value: draft ?? external, change };
}