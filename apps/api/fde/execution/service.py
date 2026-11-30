from datetime import timedelta

from sqlalchemy import select

from fde.access.service import authorize
from fde.core.db import new_id, utcnow
from fde.core.errors import Problem
from fde.execution.models import ExecutionRun, ProviderIdentityLink, WorkspaceBinding
from fde.identity.service import validate_device
from fde.model_gateway.service import check_execution_policy
from fde.processing.service import check_generation

TRANSITIONS = {
    "pending_start": {"starting", "ready", "error", "unknown", "ended"},
    "starting": {"ready", "working", "error", "unknown", "ended"},
    "ready": {"working", "waiting_for_person", "round_complete", "ended", "error", "unknown"},
    "working": {"waiting_for_person", "round_complete", "ended", "error", "unknown"},
    "waiting_for_person": {"working", "round_complete", "ended", "error", "unknown"},
    "round_complete": {"working", "waiting_for_person", "ended", "error", "unknown"},
    "unknown": {"ready", "working", "waiting_for_person", "round_complete", "ended", "error"},
    "error": {"unknown", "ended"}, "ended": set(),
}


def get_binding(db, actor, binding_id, *, action="project.read"):
    binding = db.get(WorkspaceBinding, binding_id)
    if not binding or not binding.active:
        raise Problem(404, "binding_missing", "工作区绑定不存在或已停用")
    authorize(db, actor, action, binding.project_id)
    return binding


def check_provider_identity(db, actor, binding, device_id):
    validate_device(db, actor, device_id)
    if binding.provider == "local_pty":
        return
    link = db.scalar(select(ProviderIdentityLink).where(
        ProviderIdentityLink.owner_id == actor.id, ProviderIdentityLink.device_id == device_id,
        ProviderIdentityLink.provider == binding.provider, ProviderIdentityLink.active.is_(True)))
    if not link or link.verified_at < utcnow() - timedelta(hours=24):
        raise Problem(409, "provider_identity_required", "请在本人设备重新核验 Vibe42 身份和能力")
    if link.team != binding.team or link.profile != binding.profile:
        raise Problem(403, "provider_identity_changed", "Vibe42 团队或配置已变化，须重新核验")
    if "agent.view.thread.v1" not in link.capabilities:
        raise Problem(409, "provider_capability_missing", "当前版本缺少已验证的启动能力")


def start(ctx, task_id, binding_id, device_id, agent, terminal_id=None):
    from fde.requirements.service import get_task

    generation = check_generation(ctx.db, external=True)
    task = get_task(ctx.db, ctx.actor, task_id)
    binding = get_binding(ctx.db, ctx.actor, binding_id, action="execution.start")
    if task["project_id"] != binding.project_id:
        raise Problem(422, "binding_project_mismatch", "任务与工作区不属于同一项目")
    if task["state"] in {"done", "completed", "cancelled"}:
        raise Problem(409, "task_closed", "已关闭任务不能启动新执行")
    check_provider_identity(ctx.db, ctx.actor, binding, device_id)
    if agent != "shell":
        check_execution_policy(ctx.db, ctx.actor, binding.project_id, agent)
    elif binding.provider != "local_pty":
        raise Problem(422, "agent_invalid", "Vibe42 启动需要指定获准编码 Agent")
    run_id = new_id()
    task_key = task.get("task_key", task.get("key", task_id))
    row = ExecutionRun(id=run_id, project_id=binding.project_id, task_id=task_id,
        owner_id=ctx.actor.id, device_id=device_id, binding_id=binding.id,
        provider=binding.provider, agent=agent, state="ready" if terminal_id else "pending_start",
        generation=generation,
        terminal_id=terminal_id, branch=f"fde/{task_key}/{run_id[-8:]}",
        expires_at=utcnow() + timedelta(minutes=5))
    ctx.db.add(row)
    ctx.db.flush()
    ctx.audit("execution.adopted" if terminal_id else "execution.requested", binding.project_id, run_id)
    ctx.emit("execution.created", binding.project_id, run_id, row.revision)
    return row


def validate_intent(ctx, row):
    ctx.require("execution.start", row.project_id)
    if ctx.actor.id != row.owner_id or (ctx.actor.device_id and ctx.actor.device_id != row.device_id):
        raise Problem(403, "run_owner_mismatch", "执行只可由登记的操作者和设备接入")
    validate_device(ctx.db, ctx.actor, row.device_id)
    if row.state in {"pending_start", "starting"} and row.expires_at <= utcnow():
        raise Problem(410, "run_expired", "启动请求已过期，请创建新的执行记录")
    generation = check_generation(ctx.db, external=True)
    if row.generation != generation:
        raise Problem(409, "execution_generation_expired", "此执行属于旧部署，请重新确认并创建新的执行记录")
    binding = get_binding(ctx.db, ctx.actor, row.binding_id, action="execution.start")
    check_provider_identity(ctx.db, ctx.actor, binding, row.device_id)
    if row.agent != "shell":
        check_execution_policy(ctx.db, ctx.actor, row.project_id, row.agent)


def get_execution(db, actor, run_id):
    row = db.get(ExecutionRun, run_id)
    if not row:
        raise Problem(404, "execution_missing", "执行记录不存在")
    authorize(db, actor, "project.read", row.project_id)
    return {key: getattr(row, key) for key in ("id", "project_id", "task_id", "state", "revision")}
