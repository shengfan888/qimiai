import type { DesktopBootstrap } from '../../../workbench/src/native';
import { preferences } from './preferences';
import { isCapability, type Capability, type Platform } from './types';

/** B0 之前的 Mac 包不返回能力表：按今天已经有的能力算（录音、录屏、本机 CLI 会话）。 */
const BEFORE_BRIDGE_1_1: Capability[] = ['capture.audio', 'capture.screen', 'sessions.local'];

export function macPlatform(bootstrap: DesktopBootstrap): Platform {
  const reported = bootstrap.capabilities?.filter(isCapability);
  return {
    kind: 'mac',
    capabilities: new Set(reported ?? BEFORE_BRIDGE_1_1),
    bridgeVersion: bootstrap.bridgeVersion ?? '1.0',
    preferences,
  };
}
