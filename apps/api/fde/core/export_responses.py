from typing import Literal

from fde.conversations.responses import PortalConversationOutput, PortalMessageOutput
from fde.core.responses import Output
from fde.delivery.responses import (
    PortalMaterialRequestOutput,
    PortalProjectDetailOutput,
    PortalReleaseOutput,
    PortalRequirementOutput,
    PortalSubmissionOutput,
)


class ExportConversationOutput(PortalConversationOutput):
    messages: list[PortalMessageOutput]


class CustomerExportOutput(Output):
    format: Literal['fde-customer-export-v1']
    project: PortalProjectDetailOutput
    requirements: list[PortalRequirementOutput]
    releases: list[PortalReleaseOutput]
    submissions: list[PortalSubmissionOutput]
    material_requests: list[PortalMaterialRequestOutput]
    conversations: list[ExportConversationOutput]
