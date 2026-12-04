import { useEffect, useRef, useState } from 'react';
import { Projects } from '../../web/src/Projects';
import { JobsPage, SearchPage } from '../../web/src/Operations';
import { Notifications } from '../../../packages/workbench/src/notifications';
import { useRoute } from '../../../packages/workbench/src/runtime';
import { agentNative, workbenchNative, type DesktopBootstrap } from '../../../packages/workbench/src/native';
import { Empty, ErrorNotice } from '../../../packages/workbench/src/ui';
import { StudioShell, type StudioSidebarSession } from '../../web/src/studio/StudioShell';
import { TodayFocus } from '../../web/src/studio/TodayFocus';
import { RadarView } from '../../web/src/studio/RadarView';
import { ZeroModalAgentStudio } from '../../web/src/studio/ZeroModalAgentStudio';
import { ProjectOnePager } from '../../web/src/studio/ProjectOnePager';
import type { ScratchpadDraft } from '../../web/src/studio/theme';
import { ShellSwitchCard } from '../../../packages/app/src/transition/ShellSwitch';
import {
  importMaterials,
  LocalMaterials,
  MaterialDetail,
  materialsChanged,
  useMaterials,
  type Material,
} from './materials';

type NativeStatus = {
  cloudConnected: boolean;
  capture: {
    available: boolean;
    state: string;
    activeSessionID?: string;
    pendingAssignmentID?: string;
    notice?: string;
  };
  pendingMaterials: number;
};

export function DesktopWorkbench({
  bootstrap,
  bootstrapError,
}: {
  bootstrap: DesktopBootstrap;
  bootstrapError?: unknown;
}) {
  const url = useRoute();
  const parts = url.pathname.split('/').filter(Boolean);
  const [status, setStatus] = useState<NativeStatus>();
  const [error, setError] = useState<unknown>();
  const [pending, setPending] = useState(false);
  const [material, setMaterial] = useState<Material>();
  const [capturePrompt, setCapturePrompt] = useState(false);
  const [sessions, setSessions] = useState<StudioSidebarSession[]>([]);
  const [elapsedMs, setElapsedMs] = useState(0);
  const [captureMode, setCaptureMode] = useState<'audio' | 'screen'>('audio');

  const materials = useMaterials();
  const scratchpadRef = useRef<((draft?: ScratchpadDraft) => void) | null>(null);
  const lastRecording = useRef<string | undefined>(undefined);
  const handledCaptures = useRef(new Set<string>());

  useEffect(() => {
    let alive = true;
    let running = false;
    const pollStatus = async () => {
      if (running || document.visibilityState !== 'visible') return;
      running = true;
      try {
        const value = await workbenchNative<NativeStatus>('status');
        if (alive) setStatus(value);
      } catch (err) {
        if (alive) setError(err);
      } finally {
        running = false;
      }
    };
    const pollSessions = async () => {
      try {
        const res = await agentNative<{ items?: StudioSidebarSession[]; conversations?: StudioSidebarSession[] }>('list');
        const list = (res.items || res.conversations || []).filter((item) => !(item as { archived?: boolean }).archived);
        if (alive) setSessions(list);
      } catch {
        /* ignore */
      }
    };
    void pollStatus();
    void pollSessions();
    const timer = window.setInterval(() => {
      void pollStatus();
      void pollSessions();
    }, 3000);
    window.addEventListener('fde-workbench-changed', pollStatus);
    window.addEventListener('fde-agent-changed', pollSessions);
    return () => {
      alive = false;
      clearInterval(timer);
      window.removeEventListener('fde-workbench-changed', pollStatus);
      window.removeEventListener('fde-agent-changed', pollSessions);
    };
  }, []);

  // Listen to native macOS menu / toolbar quick-capture events (`import` or `note`)
  useEffect(() => {
    const onQuickCapture = (event: Event) => {
      const action = (event as CustomEvent<string>).detail;
      if (action === 'import') {
        importing();
      } else if (action === 'note') {
        scratchpadRef.current?.();
      }
    };
    window.addEventListener('fde-quick-capture', onQuickCapture);
    return () => window.removeEventListener('fde-quick-capture', onQuickCapture);
  }, []);

  const activeCapture = Boolean(
    status?.capture.activeSessionID && ['prepared', 'recording', 'paused'].includes(status.capture.state),
  );
  const paused = status?.capture.state === 'paused';

  useEffect(() => {
    if (!activeCapture || paused) return;
    const timer = window.setInterval(() => setElapsedMs((ms) => ms + 1000), 1000);
    return () => clearInterval(timer);
  }, [activeCapture, paused]);

  useEffect(() => {
    if (!activeCapture) setElapsedMs(0);
  }, [activeCapture]);

  useEffect(() => {
    if (!status) return;
    const current = status.capture;
    if (current.activeSessionID && ['prepared', 'recording', 'paused'].includes(current.state)) {
      lastRecording.current = current.activeSessionID;
    }
    const stopped = ['stopped', 'interrupted', 'sealed', 'completed'].includes(current.state);
    const candidate = current.pendingAssignmentID || (stopped ? lastRecording.current : undefined);
    if (stopped) lastRecording.current = undefined;
    if (candidate && !handledCaptures.current.has(candidate)) {
      handledCaptures.current.add(candidate);
      void workbenchNative<{ material: Material }>('materialRead', { materialID: candidate })
        .then((res) => {
          setCapturePrompt(true);
          setMaterial(res.material);
          materialsChanged();
        })
        .catch(() => undefined);
    }
  }, [status]);

  async function act(work: () => Promise<unknown>) {
    if (pending) return;
    setPending(true);
    setError(undefined);
    try {
      await work();
    } catch (err) {
      setError(err);
    } finally {
      setPending(false);
    }
  }

  function importing(files?: File[]) {
    void act(async () => {
      const result = await importMaterials(files);
      if (result.items.length) materialsChanged();
    });
  }

  const triggerNativeLogin = () => void act(() => workbenchNative('nativeLogin'));
  const triggerOpenSettings = () => void act(() => workbenchNative('openSettings'));
  const triggerOpenTerminal = () => void act(() => workbenchNative('openTerminal'));
  const triggerOpenSync = () => void act(() => workbenchNative('openSync'));
  const triggerOpenCloud = () => void act(() => workbenchNative('openCloud'));
  const triggerOpenExternalUrl = (targetUrl: string) =>
    void act(() => agentNative('openBrowser', { text: targetUrl }));

  const cloud = bootstrap.cloudConnected;

  let page: React.ReactNode;
  if (!parts.length) {
    page = (
      <TodayFocus
        cloudConnected={cloud}
        localMaterials={materials.items.map((m) => ({
          id: m.id,
          title: m.title,
          kind: m.kind,
          updatedAt: m.updatedAt,
          syncState: m.syncState,
        }))}
        onOpenLocalMaterial={(id) => {
          const found = materials.items.find((item) => item.id === id);
          if (found) setMaterial(found);
        }}
        onNativeLogin={triggerNativeLogin}
        onOpenSettings={triggerOpenSettings}
      />
    );
  } else if (parts[0] === 'radar') {
    page = cloud ? <RadarView /> : <CloudUnavailable onLogin={triggerNativeLogin} onSettings={triggerOpenSettings} />;
  } else if (parts[0] === 'agents') {
    page = <ZeroModalAgentStudio cloudConnected={cloud} />;
  } else if (parts[0] === 'materials' || parts[0] === 'inbox') {
    page = <LocalMaterials open={setMaterial} importFiles={importing} />;
  } else if (parts[0] === 'projects') {
    page = cloud ? (
      parts[1] && /^[0-9a-f-]{36}$/i.test(parts[1]) ? (
        <ProjectOnePager projectID={parts[1]} tab={parts[2] || 'overview'} itemID={parts[3]} />
      ) : (
        <Projects />
      )
    ) : (
      <CloudUnavailable onLogin={triggerNativeLogin} onSettings={triggerOpenSettings} />
    );
  } else if (parts[0] === 'notifications') {
    page = cloud ? <Notifications /> : <CloudUnavailable onLogin={triggerNativeLogin} onSettings={triggerOpenSettings} />;
  } else if (parts[0] === 'search') {
    page = cloud ? <SearchPage /> : <LocalMaterials open={setMaterial} importFiles={importing} />;
  } else if (parts[0] === 'jobs') {
    page = cloud ? <JobsPage /> : <CloudUnavailable onLogin={triggerNativeLogin} onSettings={triggerOpenSettings} />;
  } else if (parts[0] === 'settings') {
    page = (
      <DesktopSettingsHub
        cloudConnected={cloud}
        actorName={bootstrap.actor.display_name}
        backendOrigin={bootstrap.backendOrigin}
        onLogin={triggerNativeLogin}
        onNativeSettings={triggerOpenSettings}
        onOpenSync={triggerOpenSync}
        onOpenTerminal={triggerOpenTerminal}
        onOpenCloud={triggerOpenCloud}
      />
    );
  } else {
    page = <Empty title="未找到这个页面" detail="请从左侧导航或按 ⌘K 打开工作区页面。" />;
  }

  return (
    <>
      <StudioShell
        cloudConnected={cloud}
        flushMain={parts[0] === 'agents'}
        pendingMaterials={status?.pendingMaterials ?? 0}
        sessions={sessions}
        scratchpadRef={scratchpadRef}
        onOpenManagement={triggerOpenCloud}
        onOpenNativeSettings={triggerOpenSettings}
        onNativeLogin={triggerNativeLogin}
        onOpenTerminal={triggerOpenTerminal}
        onOpenSync={triggerOpenSync}
        onOpenExternalUrl={triggerOpenExternalUrl}
        onSaveScratchpad={async (title, body, projectID, existing) => {
          await workbenchNative<Material>('materialSave', {
            ...(existing?.materialId ? { materialID: existing.materialId } : {}),
            ...(existing?.revision ? { revision: existing.revision } : {}),
            title,
            text: body,
            ...(cloud && projectID ? { projectID } : {}),
          });
          materialsChanged();
        }}
        capture={{
          recording: activeCapture,
          paused,
          elapsed: elapsedMs,
          mode: captureMode,
          available: status?.capture.available,
          onStartAudio: () => {
            setCaptureMode('audio');
            void act(() => workbenchNative('captureStart', { mode: 'audio' }));
          },
          onStartScreen: () => {
            setCaptureMode('screen');
            void act(() => workbenchNative('captureStart', { mode: 'screen' }));
          },
          onPauseToggle: () =>
            void act(() => (paused ? workbenchNative('captureStart', { mode: captureMode }) : workbenchNative('capturePause'))),
          onStop: () => void act(() => workbenchNative('captureStop')),
          onMark: () => void act(() => workbenchNative('captureMark')),
          onImport: () => importing(),
          onDropFiles: (files) => importing(files),
        }}
      >
        <ErrorNotice error={error || bootstrapError} />
        {page}
      </StudioShell>

      {material && (
        <MaterialDetail
          key={material.id}
          item={material}
          afterCapture={capturePrompt}
          onClose={() => {
            setMaterial(undefined);
            setCapturePrompt(false);
          }}
          edit={(draft) => {
            setMaterial(undefined);
            setCapturePrompt(false);
            scratchpadRef.current?.({
              title: draft.title,
              body: draft.text,
              projectId: draft.projectID,
              materialId: draft.materialID,
              revision: draft.revision,
            });
          }}
        />
      )}
    </>
  );
}

function CloudUnavailable({ onLogin, onSettings }: { onLogin: () => void; onSettings: () => void }) {
  return (
    <div style={{ maxWidth: 460, margin: '64px auto' }}>
      <div className="lively-card tint-amber" style={{ padding: 22, display: 'flex', flexDirection: 'column', gap: 12, alignItems: 'flex-start' }}>
        <strong style={{ fontSize: 16 }}>连接云端以查看此模块</strong>
        <div style={{ display: 'flex', gap: 8 }}>
          <button type="button" className="studio-pill is-solid" style={{ height: 32, padding: '0 14px' }} onClick={onLogin}>
            连接云端账号
          </button>
          <button type="button" className="studio-pill is-soft" style={{ height: 32, padding: '0 12px' }} onClick={onSettings}>
            设置
          </button>
        </div>
      </div>
    </div>
  );
}

function DesktopSettingsHub({
  cloudConnected,
  actorName,
  backendOrigin,
  onLogin,
  onNativeSettings,
  onOpenSync,
  onOpenTerminal,
  onOpenCloud,
}: {
  cloudConnected: boolean;
  actorName: string;
  backendOrigin: string;
  onLogin: () => void;
  onNativeSettings: () => void;
  onOpenSync: () => void;
  onOpenTerminal: () => void;
  onOpenCloud: () => void;
}) {
  return (
    <div style={{ maxWidth: 780, margin: '0 auto', display: 'flex', flexDirection: 'column', gap: 16 }}>
      <div>
        <h1 style={{ margin: 0, fontSize: 22, letterSpacing: '-0.02em' }}>Mac 桌面端设置与连接</h1>
        <p style={{ margin: '4px 0 0', fontSize: 13, color: 'var(--studio-text-2)' }}>
          当前身份：{actorName || '本机工作区'} · 云端状态：{cloudConnected ? `已连接 (${backendOrigin})` : '本机离线'}
        </p>
      </div>
      <div style={{ display: 'grid', gridTemplateColumns: 'repeat(auto-fit, minmax(260px, 1fr))', gap: 12 }}>
        <div className="lively-card tint-blue" style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
          <strong style={{ fontSize: 15 }}>云端账号与钥匙串凭据</strong>
          <p style={{ margin: 0, fontSize: 12.5, color: 'var(--studio-text-2)', lineHeight: 1.55 }}>
            {cloudConnected ? '已通过原生凭据连接云端，可在设备设置中管理或撤销此设备。' : '通过 macOS 系统登录窗安全连接账号，解锁项目、简报与情报雷达。'}
          </p>
          <div style={{ display: 'flex', gap: 8, marginTop: 'auto' }}>
            {!cloudConnected && (
              <button type="button" className="studio-pill is-solid" onClick={onLogin}>
                连接云端账号
              </button>
            )}
            <button type="button" className="studio-pill is-soft" onClick={onNativeSettings}>
              打开原生设备设置
            </button>
          </div>
        </div>
        <div className="lively-card tint-emerald" style={{ display: 'flex', flexDirection: 'column', gap: 10 }}>
          <strong style={{ fontSize: 15 }}>本机终端与文件同步</strong>
          <p style={{ margin: 0, fontSize: 12.5, color: 'var(--studio-text-2)', lineHeight: 1.55 }}>
            快速打开独立本地 Shell 终端、配置项目文件夹同步，或进入 Web 管理中心。
          </p>
          <div style={{ display: 'flex', gap: 8, flexWrap: 'wrap', marginTop: 'auto' }}>
            <button type="button" className="studio-pill is-soft" onClick={onOpenTerminal}>
              打开本地终端
            </button>
            <button type="button" className="studio-pill is-soft" onClick={onOpenSync}>
              文件同步
            </button>
            <button type="button" className="studio-pill is-soft" onClick={onOpenCloud}>
              管理中心
            </button>
          </div>
        </div>
        <ShellSwitchCard />
      </div>
    </div>
  );
}
