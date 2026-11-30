import { useState } from 'react';
import { FolderOpen, X } from 'lucide-react';
import { text, type Row, type Success } from '../../../../packages/workbench/src/api';
import { route, useResource } from '../../../../packages/workbench/src/runtime';
import { Dialog, SelectFrom } from '../../../../packages/workbench/src/ui';

export type ProjectDetail = Success<'/v1/projects/{project_id}'>;

export function ProjectPicker({ value, onChange, optional = false }: {
  value?: Row; onChange: (project: Row | undefined) => void; optional?: boolean;
}) {
  const [open, setOpen] = useState(false);
  return <div className="stack">
    <div className="row">
      <span className="label">项目{optional ? '（可选）' : ''}</span>
      <button type="button" className="btn" onClick={() => setOpen(true)}>
        <FolderOpen className="i" />{value ? text(value, 'name', '已选择项目') : '选择项目'}
      </button>
      {value && optional && <button type="button" className="btn btn-ghost btn-icon" aria-label="清除项目筛选" onClick={() => onChange(undefined)}><X className="i" /></button>}
    </div>
    {open && <Dialog title="选择可访问的项目" onClose={() => setOpen(false)}>
      <SelectFrom path="/v1/projects" label="选择项目" onSelect={items => { onChange(items[0]); setOpen(false); }} />
    </Dialog>}
  </div>;
}

export function ProjectLink({ id }: { id: string }) {
  const q = useResource<ProjectDetail>(`/v1/projects/${encodeURIComponent(id)}`);
  if (q.isPending) return <span className="text-3">正在读取项目…</span>;
  if (q.error || !q.data) return <span className="text-3">项目暂不可访问</span>;
  return <a href={route(`/projects/${id}`)}>{q.data.name}</a>;
}

export function StateText({ value }: { value: unknown }) {
  const names: Record<string, string> = {
    unassigned: '待整理', reviewed: '已整理', complete: '完整', partial: '部分内容',
    unknown: '待核实', manual_upload: '手动上传', manual_chat: '手动摘录',
    capture: '采集记录', external_import: '外部导入', building: '构建中',
    awaiting_embeddings: '等待向量', retired: '已停用', active: '使用中', ready: '可切换',
  };
  const key = typeof value === 'string' ? value : '';
  return <span className="badge">{names[key] || key || '—'}</span>;
}
