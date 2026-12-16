import type { CameraCapsInfo } from "@/lib/tauri";

export interface ResolutionOption { id: string; w: number; h: number; label: string }

export function resolutionOptions(caps: CameraCapsInfo[], facing: string): ResolutionOption[] {
  const modes = caps.find((camera) => camera.facing === facing)?.modes ?? [];
  const byId = new Map<string, ResolutionOption>();
  for (const { w, h } of modes) {
    if (w * 9 !== h * 16 || h > 1080) continue; // a sessão só usa 16:9 até 1080p
    byId.set(`${w}x${h}`, { id: `${w}x${h}`, w, h, label: `${h}p` });
  }
  return [...byId.values()].sort((a, b) => b.h - a.h);
}

export function fpsOptions(caps: CameraCapsInfo[], facing: string, w: number, h: number): number[] {
  const modes = caps.find((camera) => camera.facing === facing)?.modes ?? [];
  const values = new Set<number>();
  for (const mode of modes) if (mode.w === w && mode.h === h) mode.fps.forEach((fps) => values.add(fps));
  return [...values].sort((a, b) => a - b);
}