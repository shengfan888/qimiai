import { createContext, useContext, type ReactNode } from 'react';
import type { Capability, Platform } from './types';

const PlatformContext = createContext<Platform | null>(null);

export function PlatformProvider({ platform, children }: { platform: Platform; children: ReactNode }) {
  return <PlatformContext.Provider value={platform}>{children}</PlatformContext.Provider>;
}

export function usePlatform() {
  const platform = useContext(PlatformContext);
  if (!platform) throw new Error('缺少平台上下文：新界面要通过 mount() 挂载');
  return platform;
}

export const useCapability = (capability: Capability) => usePlatform().capabilities.has(capability);
