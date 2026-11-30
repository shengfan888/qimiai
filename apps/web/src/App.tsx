import {
  Bell,
  FolderOpen,
  Inbox,
  LayoutDashboard,
  Search,
  Settings,
  Shield,
  Workflow,
  MessagesSquare,
} from "lucide-react";
import {
  Frame,
  Empty,
  MutationButton,
} from "../../../packages/workbench/src/ui";
import { isManagementMirror, useRoute, useRuntime } from "../../../packages/workbench/src/runtime";
import { Notifications } from "../../../packages/workbench/src/notifications";
import { Dashboard, Projects, ProjectArea } from "./Projects";
import { AgentWorkspace } from './AgentWorkspace';
import { CloudAgentHistory } from './CloudAgentHistory';
import { ManagementGate } from './ManagementGate';
import { GlobalCaptureBar, QuickCaptureProvider, useQuickCapture } from './QuickCapture';
import {
  InboxPage,
  SearchPage,
  JobsPage,
  SettingsPage,
  AdminPage,
} from "./Operations";

export function InternalApp() {
  const url = useRoute(true);
  if (isManagementMirror() || url.pathname.startsWith('/management') || url.pathname === '/admin')
    return <ManagementGate><QuickCaptureProvider><InternalWorkspace management /></QuickCaptureProvider></ManagementGate>;
  return <QuickCaptureProvider><InternalWorkspace /></QuickCaptureProvider>;
}

function InternalWorkspace({ management = false }: { management?: boolean }) {
  const url = useRoute();
  const { actor, api } = useRuntime();
  const capture = useQuickCapture();
  const parts = url.pathname.split("/").filter(Boolean);
  const nav = management ? [
    { href: '/', label: '管理概览', icon: <LayoutDashboard className="i" /> },
    { href: '/projects', label: '项目', icon: <FolderOpen className="i" /> },
    { href: '/inbox', label: '资料', icon: <Inbox className="i" /> },
    { href: '/agents', label: 'Agent 历史', icon: <MessagesSquare className="i" /> },
    { href: '/settings', label: '账号与设备', icon: <Settings className="i" /> },
    { href: '/admin', label: '客户与运行', icon: <Shield className="i" /> },
  ] : [
    { href: "/", label: "我的工作", icon: <LayoutDashboard className="i" /> },
    { href: "/projects", label: "项目", icon: <FolderOpen className="i" /> },
    { href: "/inbox", label: "资料", icon: <Inbox className="i" /> },
    { href: "/agents", label: "Agent", icon: <MessagesSquare className="i" /> },
    { href: "/search", label: "搜索", icon: <Search className="i" />, secondary: true },
    {
      href: "/notifications",
      label: "通知与待办",
      icon: <Bell className="i" />,
      secondary: true,
    },
    { href: "/jobs", label: "处理作业", icon: <Workflow className="i" />, secondary: true },
    {
      href: "/settings",
      label: "账号与设备",
      icon: <Settings className="i" />,
      secondary: true,
    },
    ...(actor.is_admin
      ? [
          {
            href: "/management",
            label: "云端管理",
            icon: <Shield className="i" />,
            secondary: true,
          },
        ]
      : []),
  ];
  let page: React.ReactNode;
  if (parts.length === 0) page = management ? <AdminPage /> : <Dashboard />;
  else if (parts[0] === "projects" && !parts[1]) page = <Projects />;
  else if (parts[0] === "projects" && /^[0-9a-f-]{36}$/i.test(parts[1]))
    page = (
      <ProjectArea
        projectID={parts[1]}
        tab={parts[2] || "overview"}
        itemID={parts[3]}
      />
    );
  else if (parts[0] === "notifications")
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
  else if (parts[0] === "inbox") page = <InboxPage />;
  else if (parts[0] === "agents") page = management ? <CloudAgentHistory /> : <AgentWorkspace />;
  else if (parts[0] === "search") page = <SearchPage />;
  else if (parts[0] === "jobs") page = <JobsPage />;
  else if (parts[0] === "settings") page = <SettingsPage />;
  else if (parts[0] === "admin" && actor.is_admin) page = <AdminPage />;
  else
    page = (
      <Empty
        title="未找到这个页面"
        detail="请从左侧导航选择一个可访问的页面。"
      />
    );
  return (
    <Frame navigation={nav} title={management ? '云端管理' : '内部工作空间'} toolbar={management ? undefined : <GlobalCaptureBar />} beforeLogout={capture.beforeLogout}>
      {page}
    </Frame>
  );
}
