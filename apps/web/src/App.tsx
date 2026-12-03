import { Empty, MutationButton } from '../../../packages/workbench/src/ui';
import { isManagementMirror, useRoute, useRuntime } from '../../../packages/workbench/src/runtime';
import { Notifications } from '../../../packages/workbench/src/notifications';
import { Projects } from './Projects';
import { CloudAgentHistory } from './CloudAgentHistory';
import { ManagementGate } from './ManagementGate';
import { QuickCaptureProvider, useQuickCapture } from './QuickCapture';
import { InboxPage, SearchPage, JobsPage, SettingsPage, AdminPage } from './Operations';
import { StudioShell } from './studio/StudioShell';
import { TodayFocus } from './studio/TodayFocus';
import { RadarView } from './studio/RadarView';
import { ZeroModalAgentStudio } from './studio/ZeroModalAgentStudio';
import { ProjectOnePager } from './studio/ProjectOnePager';

export function InternalApp() {
  const url = useRoute(true);
  if (isManagementMirror() || url.pathname.startsWith('/management') || url.pathname === '/admin') {
    return (
      <ManagementGate>
        <QuickCaptureProvider>
          <InternalWorkspace management />
        </QuickCaptureProvider>
      </ManagementGate>
    );
  }
  return (
    <QuickCaptureProvider>
      <InternalWorkspace />
    </QuickCaptureProvider>
  );
}

function InternalWorkspace({ management = false }: { management?: boolean }) {
  const url = useRoute();
  const { actor, api } = useRuntime();
  const capture = useQuickCapture();
  const parts = url.pathname.split('/').filter(Boolean);

  let page: React.ReactNode;
  if (parts.length === 0) page = management ? <AdminPage /> : <TodayFocus />;
  else if (parts[0] === 'radar') page = <RadarView />;
  else if (parts[0] === 'projects' && !parts[1]) page = <Projects />;
  else if (parts[0] === 'projects' && /^[0-9a-f-]{36}$/i.test(parts[1])) {
    page = <ProjectOnePager projectID={parts[1]} tab={parts[2] || 'overview'} itemID={parts[3]} />;
  } else if (parts[0] === 'notifications') {
    page = (
      <Notifications
        onResolve={(row) =>
          row.requires_action && !row.resolved_at ? (
            <MutationButton
              label="标为已处理"
              path={api.path(`/notifications/${row.id}/resolve`)}
              options={{ revision: row.revision }}
            />
          ) : null
        }
      />
    );
  } else if (parts[0] === 'inbox' || parts[0] === 'materials') page = <InboxPage />;
  else if (parts[0] === 'agents') page = management ? <CloudAgentHistory /> : <ZeroModalAgentStudio />;
  else if (parts[0] === 'search') page = <SearchPage />;
  else if (parts[0] === 'jobs') page = <JobsPage />;
  else if (parts[0] === 'settings') page = <SettingsPage />;
  else if (parts[0] === 'admin' && actor.is_admin) page = <AdminPage />;
  else {
    page = <Empty title="未找到这个页面" detail="请从左侧导航或按 ⌘K 打开工作区页面。" />;
  }

  return (
    <StudioShell
      management={management}
      flushMain={parts[0] === 'agents' && !management}
      capture={{
        recording: capture.recording,
        paused: capture.paused,
        elapsed: capture.elapsed,
        mode: capture.mode,
        onStartAudio: () => capture.open('audio'),
        onStartScreen: () => capture.open('screen'),
        onPauseToggle: capture.pause,
        onStop: capture.stop,
        onImport: () => capture.open('import'),
      }}
    >
      {page}
    </StudioShell>
  );
}
