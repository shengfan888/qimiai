"""Replaceable SMTP transport. Only certificate-verified TLS transports are supported."""

import smtplib
import ssl
from dataclasses import dataclass
from email.headerregistry import Address
from email.message import EmailMessage
from email.policy import SMTP

from fde.core.config import settings
from fde.core.errors import Problem


@dataclass(frozen=True)
class DeliveryOutcome:
    state: str
    error_code: str | None = None


def mailbox(value):
    if not value or len(value) > 320 or any(char in value for char in "\r\n\x00"):
        raise ValueError("Invalid mailbox")
    value.encode("ascii")
    address = Address(addr_spec=value)
    if not address.username or not address.domain:
        raise ValueError("Invalid mailbox")
    return address.addr_spec


def configured():
    return bool(settings.smtp_host and settings.smtp_from_address)


def build_message(recipient, sender, message_id, unread_count, open_todo_count):
    message = EmailMessage(policy=SMTP)
    message["From"] = mailbox(sender)
    message["To"] = mailbox(recipient)
    message["Subject"] = "工作台每日通知摘要"
    message["Message-ID"] = message_id
    message.set_content(
        f"你在工作台有 {unread_count} 条未读通知、{open_todo_count} 项未处理待办。\n"
        "请登录工作台查看当前获准的信息并处理。\n"
        "此邮件不包含消息正文、客户资料或项目明细。\n",
        cte="quoted-printable",
    )
    return message


class SMTPAdapter:
    """A completed DATA reply is delivery acceptance; a lost reply is never retried."""

    def deliver(self, recipient, message):
        if settings.smtp_security not in {"ssl", "starttls"}:
            raise Problem(503, "smtp_tls_required", "邮件摘要必须使用经验证的 TLS")
        if not configured() or bool(settings.smtp_username) != bool(settings.smtp_password):
            raise Problem(503, "smtp_not_configured", "邮件摘要尚未配置完整")
        sender, recipient = mailbox(settings.smtp_from_address), mailbox(recipient)
        context = ssl.create_default_context()
        client, data_started = None, False
        try:
            if settings.smtp_security == "ssl":
                client = smtplib.SMTP_SSL(settings.smtp_host, settings.smtp_port,
                    timeout=settings.smtp_timeout_seconds, context=context)
                client.ehlo()
            else:
                client = smtplib.SMTP(settings.smtp_host, settings.smtp_port,
                                      timeout=settings.smtp_timeout_seconds)
                client.ehlo()
                client.starttls(context=context)
                client.ehlo()
            if settings.smtp_username:
                client.login(settings.smtp_username, settings.smtp_password)
            code, _ = client.mail(sender)
            if code != 250:
                return DeliveryOutcome("failed", "smtp_sender_rejected")
            code, _ = client.rcpt(recipient)
            if code not in {250, 251}:
                return DeliveryOutcome("failed", "smtp_recipient_rejected")
            data_started = True
            code, _ = client.data(message.as_bytes())
            if code != 250:
                return DeliveryOutcome("failed", "smtp_data_rejected")
            return DeliveryOutcome("sent")
        except smtplib.SMTPDataError:
            return DeliveryOutcome("failed", "smtp_data_rejected")
        except (OSError, smtplib.SMTPException, ValueError):
            return DeliveryOutcome("unknown", "smtp_data_unknown") if data_started else DeliveryOutcome("failed", "smtp_connection_failed")
        finally:
            if client is not None:
                try:
                    client.close()
                except (OSError, smtplib.SMTPException):
                    pass
