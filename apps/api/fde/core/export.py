from fastapi import Depends

from fde.core.api import Context, Router, get_context, permission
from fde.core.errors import Problem
from fde.core.export_responses import CustomerExportOutput

router = Router(tags=["export"])


def pages(read):
    result, cursor = [], None
    while True:
        page = read(cursor)
        result.extend(page["items"])
        cursor = page.get("next_cursor")
        if not cursor:
            return result
        if len(result) >= 10000:
            raise Problem(413, "export_scope_too_large", "请按项目分批导出")


@router.get("/v1/portal/projects/{project_id}/export", response_model=CustomerExportOutput,
            response_model_exclude_unset=True, openapi_extra=permission("portal.read", "export"))
def export_project(project_id: str, ctx: Context = Depends(get_context)):
    from fde.conversations.service import portal_conversations, portal_messages
    from fde.delivery import service

    ctx.require("portal.read", project_id)
    project = service.portal_project(ctx.db, ctx.actor, project_id)
    result = {"format": "fde-customer-export-v1", "project": project}
    for name, reader in (("requirements", service.portal_requirements),
                         ("releases", service.portal_releases),
                         ("submissions", service.portal_submissions),
                         ("material_requests", service.portal_material_requests)):
        result[name] = pages(lambda cursor: reader(ctx, project_id, cursor, 100))
    conversations = pages(lambda cursor: portal_conversations(ctx, project_id, cursor, 100))
    result["conversations"] = [{**item, "messages": pages(
        lambda cursor: portal_messages(ctx, item["id"], cursor, 100))} for item in conversations]
    ctx.audit("customer.exported", project_id, project_id)
    return result
