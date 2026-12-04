/**
 * 功能注册表：新功能在 features/<名字>/ 里写一个 FeatureModule，再在 features/index.ts 加一行。
 * 壳只读注册表：路由、侧栏入口、⌘K 命令、检查器标签、对象类型都从这里来（ARCHITECTURE.md 第 4 节）。
 * 功能之间不互相引用；跨功能只用对象引用和路由（registry.open({ type, id })）。
 */
import type { ComponentType } from 'react';
import type { LucideIcon } from 'lucide-react';
import type { Capability } from './platform/types';

export type RouteParams = Readonly<Record<string, string>>;
export interface RouteViewProps { params: RouteParams; query: URLSearchParams }

export interface RouteDef {
  /** '/agents/:id'：只有静态段和 :参数，按段数精确匹配；静态段多的优先 */
  path: string;
  view: ComponentType<RouteViewProps>;
  /** 窗口标题；不写就用侧栏入口的名字 */
  title?: string;
}

/** 侧栏固定入口：主区只放四个主入口，底部放设置、管理 */
export interface NavEntry {
  label: string;
  icon: LucideIcon;
  path: string;
  order: number;
  placement?: 'main' | 'foot';
  shortcut?: string;
}

/** 侧栏中段的目录（例如会话目录） */
export interface SidebarSection { id: string; order: number; view: ComponentType }

export interface CommandContext { navigate: (path: string) => void }
export interface Command {
  id: string;
  label: string;
  keywords?: string[];
  shortcut?: string;
  requires?: Capability[];
  run: (context: CommandContext) => void;
}

export interface ObjectRef { type: string; id: string }
export interface ObjectType {
  type: string;
  label: string;
  icon: LucideIcon;
  route: (id: string) => string;
  inspectorTabs?: string[];
}
export interface InspectorTab {
  id: string;
  label: string;
  icon: LucideIcon;
  objectTypes: string[];
  view: ComponentType<{ object: ObjectRef }>;
}

export interface FeatureModule {
  id: string;
  routes: RouteDef[];
  nav?: NavEntry;
  sidebar?: SidebarSection;
  commands?: Command[];
  inspectorTabs?: InspectorTab[];
  objectTypes?: ObjectType[];
  /** 缺任何一项能力，整个模块在这个平台上隐藏。只需要"只读"的模块不写这里，在页面里问 useCapability。 */
  requires?: Capability[];
}

export interface RouteMatch { feature: string; route: RouteDef; params: RouteParams }

export interface Registry {
  modules: readonly FeatureModule[];
  nav: readonly NavEntry[];
  foot: readonly NavEntry[];
  sidebar: readonly SidebarSection[];
  commands: readonly Command[];
  inspectorTabs: readonly InspectorTab[];
  objectTypes: ReadonlyMap<string, ObjectType>;
  match: (pathname: string) => RouteMatch | undefined;
  /** 对象引用 → 路由；不认识的类型返回 undefined */
  open: (ref: ObjectRef) => string | undefined;
}

export const defineFeature = (module: FeatureModule) => module;

type Compiled = { feature: string; route: RouteDef; segments: string[]; statics: number };

const split = (path: string) => path.split('/').filter(Boolean);
const decode = (value: string) => { try { return decodeURIComponent(value); } catch { return value; } };

export function createRegistry(all: readonly FeatureModule[], capabilities: ReadonlySet<Capability>): Registry {
  const modules = all.filter((m) => (m.requires ?? []).every((c) => capabilities.has(c)));
  const seen = new Set<string>();
  const compiled: Compiled[] = [];
  for (const module of modules) {
    if (seen.has(module.id)) throw new Error(`功能模块重复：${module.id}`);
    seen.add(module.id);
    for (const route of module.routes) {
      const segments = split(route.path);
      const key = segments.map((s) => (s.startsWith(':') ? ':' : s)).join('/');
      const clash = compiled.find((c) => c.segments.map((s) => (s.startsWith(':') ? ':' : s)).join('/') === key);
      if (clash) throw new Error(`路由重复：${route.path}（${clash.feature} 和 ${module.id}）`);
      compiled.push({ feature: module.id, route, segments, statics: segments.filter((s) => !s.startsWith(':')).length });
    }
  }
  compiled.sort((a, b) => b.statics - a.statics);

  const objectTypes = new Map<string, ObjectType>();
  for (const type of modules.flatMap((m) => m.objectTypes ?? [])) {
    if (objectTypes.has(type.type)) throw new Error(`对象类型重复：${type.type}`);
    objectTypes.set(type.type, type);
  }
  const entries = modules.flatMap((m) => (m.nav ? [m.nav] : [])).sort((a, b) => a.order - b.order);

  return {
    modules,
    nav: entries.filter((e) => (e.placement ?? 'main') === 'main'),
    foot: entries.filter((e) => e.placement === 'foot'),
    sidebar: modules.flatMap((m) => (m.sidebar ? [m.sidebar] : [])).sort((a, b) => a.order - b.order),
    commands: modules.flatMap((m) => m.commands ?? []).filter((c) => (c.requires ?? []).every((r) => capabilities.has(r))),
    inspectorTabs: modules.flatMap((m) => m.inspectorTabs ?? []),
    objectTypes,
    match(pathname) {
      const parts = split(pathname);
      for (const c of compiled) {
        if (c.segments.length !== parts.length) continue;
        const params: Record<string, string> = {};
        const hit = c.segments.every((segment, i) => {
          if (segment.startsWith(':')) { params[segment.slice(1)] = decode(parts[i]); return true; }
          return segment === parts[i];
        });
        if (hit) return { feature: c.feature, route: c.route, params };
      }
      return undefined;
    },
    open: (ref) => objectTypes.get(ref.type)?.route(ref.id),
  };
}
