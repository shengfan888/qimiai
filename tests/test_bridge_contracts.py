"""Consumer compatibility: reject authority expansion and accidental wire-shape changes."""
import importlib.util
import unittest
from copy import deepcopy
from pathlib import Path

from jsonschema import Draft202012Validator, ValidationError

SCRIPT = Path(__file__).resolve().parents[1] / "tools/export_bridge_contracts.py"
spec = importlib.util.spec_from_file_location("bridge_contract_export", SCRIPT)
bridge = importlib.util.module_from_spec(spec)
spec.loader.exec_module(bridge)


class BridgeContractTests(unittest.TestCase):
    def setUp(self):
        self.contracts = bridge.load_contracts()

    def test_all_existing_operations_have_valid_examples_and_native_coverage(self):
        self.assertGreaterEqual(bridge.validate_examples(self.contracts), 64)
        bridge.validate_native_surface(self.contracts)

    def test_workbench_requests_cannot_inject_credentials_or_skip_actor(self):
        schema = self.contracts["workbench"]
        validator = Draft202012Validator(schema)
        request = next(deepcopy(x) for x in schema["examples"] if x["op"] == "materialsList")
        validator.validate(request)
        with self.assertRaises(ValidationError):
            validator.validate({**request, "Authorization": "not-allowed"})
        request.pop("expectedActorID")
        with self.assertRaises(ValidationError):
            validator.validate(request)

    def test_legacy_read_keeps_conversation_messages_and_attachments(self):
        schema = self.contracts["agentSession"]
        operation = schema["x-operations"]["read"]
        validator = Draft202012Validator({"$ref": operation["result"], "$defs": schema["$defs"]})
        result = deepcopy(operation["exampleResult"])
        validator.validate(result)
        result.pop("conversation")
        with self.assertRaises(ValidationError):
            validator.validate(result)
        self.assertEqual(schema["x-response-event"], "fde-agent-response")

    def test_unimplemented_operations_cannot_be_advertised_as_current(self):
        changed = deepcopy(self.contracts)
        changed["agentSession"]["x-operations"]["futureOperation"] = {}
        with self.assertRaisesRegex(ValueError, "operation drift"):
            bridge.validate_native_surface(changed)
