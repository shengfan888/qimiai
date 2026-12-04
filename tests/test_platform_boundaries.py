"""Contract inspection must work without weakening the document parser boundary."""
import unittest
from unittest.mock import patch

from fde.ingestion import sandbox


class ParserPlatformTests(unittest.TestCase):
    def test_missing_resource_limits_never_launches_an_unrestricted_parser(self):
        with (patch.object(sandbox, "resource", None),
              patch.object(sandbox.settings, "parser_mode", "subprocess"),
              patch.object(sandbox.subprocess, "run") as run):
            result = sandbox.run_parser(b"retained original", "note.txt")
        self.assertEqual(result["status"], "unavailable")
        self.assertEqual(result["error"], "parser_resource_limits_unavailable")
        self.assertEqual(result["warnings"], [{"code": "original_retained"}])
        run.assert_not_called()

    def test_missing_docker_reports_unavailable_without_falling_back(self):
        with (patch.object(sandbox, "resource", None),
              patch.object(sandbox.settings, "parser_mode", "docker"),
              patch.object(sandbox.shutil, "which", return_value=None),
              patch.object(sandbox.subprocess, "run") as run):
            result = sandbox.run_parser(b"retained original", "note.txt")
        self.assertEqual(result["error"], "isolated_parser_container_unavailable")
        run.assert_not_called()
