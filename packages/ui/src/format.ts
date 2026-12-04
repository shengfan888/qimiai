/** 状态词和格式化：只做显示，不请求数据。 */
export const labels: Record<string, string> = {
  active: "进行中",
  paused: "已暂停",
  completed: "已完成",
  archived: "已归档",
  planned: "计划中",
  in_progress: "进行中",
  pending: "待开始",
  blocked: "有阻碍",
  in_review: "待复核",
  cancelled: "已取消",
  draft: "草稿",
  clarification: "澄清中",
  pending_confirmation: "待确认",
  confirmed: "已确认",
  superseded: "已有新版本",
  frozen: "已冻结",
  published: "已发布",
  accepted: "已验收",
  rejected: "已退回",
  open: "待处理",
  fulfilled: "已补齐",
  ready: "就绪",
  queued: "排队中",
  leased: "处理中",
  succeeded: "已完成",
  dead: "需处理",
  failed: "失败",
  unknown: "待对账",
  review_required: "待人工审阅",
  starting: "启动中",
  working: "执行中",
  waiting_for_person: "等待人工处理",
  round_complete: "本轮结束",
  ended: "已结束",
  pending_start: "待启动",
  internal: "内部",
  customer: "客户",
  private: "私有",
  owner: "负责人",
  editor: "协作者",
  viewer: "只读成员",
  customer_submitter: "客户提交人",
  customer_confirmer: "客户确认人",
  relevant: "相关",
  cross_project: "跨项目",
  uncertain: "待判断",
  excluded: "已排除",
  disabled: "未启用",
  not_configured: "未配置",
  opted_out: "未订阅",
};

export function date(value: unknown) {
  if (typeof value !== "string") return "—";
  const d = new Date(value);
  return Number.isNaN(d.getTime())
    ? value
    : new Intl.DateTimeFormat("zh-CN", {
        dateStyle: "medium",
        timeStyle: "short",
      }).format(d);
}

export function size(value: unknown) {
  if (typeof value !== "number") return "—";
  if (value < 1024) return `${value} B`;
  if (value < 1024 ** 2) return `${(value / 1024).toFixed(1)} KB`;
  return `${(value / 1024 ** 2).toFixed(1)} MB`;
}
