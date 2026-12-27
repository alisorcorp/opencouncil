"""Exercise the command used by both the interactive members and the ACP adapters."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


class PeerTagTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.chat = Path(scratch.name)
        members = {"claude": {"backend": "claude"}, "codex": {"backend": "codex"}, "deepseek": {"backend": "dsh"}}
        (self.chat / "config.json").write_text(json.dumps({"order": list(members), "members": members}))

    def turn(self, name="claude", **fields):
        with (self.chat / "deliveries.jsonl").open("a") as f:
            print(json.dumps({"member": name, **fields}), file=f)

    def test_swift_routing_fixtures(self):
        # Use ChatBus directly here so CRLF lines reach the parser unchanged.
        from unittest.mock import patch
        root = Path(__file__).resolve().parents[3]
        with patch.object(sys, "path", [str(root), *sys.path]):
            from chat import ChatBus
        examples = root / "app/CouncilCore/Tests/CouncilCoreTests/Fixtures/mentions.json"
        bus = ChatBus(self.chat)
        roster = bus.members
        for case in json.loads(examples.read_text()):
            bus.cfg["order"] = case.get("members", roster)
            expanded = case["text"].replace("{fill}", "x" * case.get("fillCount", 0))
            for newline in ("\n", "\r\n"):
                text = expanded.replace("\n", newline)
                with self.subTest(text=case["text"], newline=newline):
                    self.assertEqual(bus.mentions(text), case["to"])

    def test_inline_literals_do_not_hide_the_only_recipient(self):
        text = 'Use `🌕 " @all` here. @CoDeX, check `"` there?'
        self.assertEqual(self.post(text, sender="user", pinned=False), (text, ["codex"]))

    def test_a_literal_backtick_does_not_swallow_a_peer_address_in_another_block(self):
        self.turn(autoTagPeers=True)
        text = "How do I type a backtick (`)?\n\nCodex, can you check `foo @all`?"
        self.assertEqual(self.post(text), (text.replace("Codex,", "@codex,"), ["codex"]))
        text = "- Use `foo\n- @codex and `bar`"
        self.assertEqual(self.post(text), (text, ["codex"]))

    def test_only_prose_after_a_fenced_list_item_is_auto_addressed(self):
        self.turn(autoTagPeers=True)
        text = "- ~~~text\n      ~~~\n  DeepSeek, this is code with @all.\n  ~~~\nCodex, check it."
        self.assertEqual(self.post(text), (text.replace("Codex,", "@codex,"), ["codex"]))
        wrapped = "Use `your example\nCodex, a literal name` here. @dsh, thoughts?"
        self.assertEqual(self.post(wrapped), (wrapped, ["deepseek"]))

    def test_list_fence_closes_only_within_three_columns_of_the_item(self):
        for spaces, to in [(5, ["codex", "claude", "deepseek"]), (6, ["codex"])]:
            text = "@codex, check this sample\n- ~~~text\n" + " " * spaces + "~~~\n  @all\n  ~~~"
            with self.subTest(spaces=spaces):
                self.assertEqual(self.post(text, sender="user", pinned=False), (text, to))

    def test_a_quoted_all_hands_never_expands_a_targeted_member_post(self):
        self.turn(autoTagPeers=True)
        text = 'For @dsh only.\n> @all please review\nThey said "ask @codex".'
        self.assertEqual(self.post(text), (text, ["deepseek"]))

    def post(self, text, sender="claude", pinned=True):
        command = Path(__file__).resolve().parents[3] / "council.py"
        env = dict(os.environ, COUNCIL_CHAT=str(self.chat), COUNCIL_AS=sender if pinned else "")
        subprocess.run([sys.executable, command, "post", "--as", sender, "-"], input=text, env=env,
                       check=True, capture_output=True, text=True)
        record = json.loads((self.chat / "chat.jsonl").read_text().splitlines()[-1])
        return record["text"], record["to"]

    def test_later_paragraph_routes_to_the_addressee_only(self):
        self.turn(autoTagPeers=True)
        self.turn("codex", autoTagPeers=False)
        message = "Codex mentioned the inputs.\n\nDeepseek, row counts do catch extras as well as drops."
        self.assertEqual(self.post(message), (message.replace("Deepseek,", "@deepseek,"), ["deepseek"]))

    def test_multiple_addresses_and_explicit_tags_are_deduplicated(self):
        self.turn(autoTagPeers=True)
        message = "DSH — check the inputs.\n\n**Codex**, can you reproduce it?\n\n@deepseek, thanks."
        self.assertEqual(self.post(message), ("@deepseek — check the inputs.\n\n@codex, can you reproduce it?"
                                              "\n\n@deepseek, thanks.", ["deepseek", "codex"]))
        self.assertEqual(self.post("DeepSeek Harness, please check."), ("@deepseek, please check.", ["deepseek"]))

    def test_neon_address_only_routes_to_the_app_member(self):
        self.turn(autoTagPeers=True)
        path = self.chat / "config.json"
        config = json.loads(path.read_text())
        config["order"].append("gemini")
        line = "Gemini Neon, please check this."
        for backend in ("pi", "agy"):
            config["members"]["gemini"] = {"backend": backend}
            path.write_text(json.dumps(config))
            expected = ("@gemini, please check this.", ["gemini"]) if backend == "agy" else (line, [])
            self.assertEqual(self.post(line), expected)
        self.assertEqual(self.post("Gemini, confirm."), ("@gemini, confirm.", ["gemini"]))
        quoted = "> Gemini Neon, confirm.\n\nGemini Neon is available."
        self.assertEqual(self.post(quoted), (quoted, []))
        self.assertEqual(self.post(line, sender="gemini"), (line, []))

    def test_prose_code_quotations_and_self_references_stay_plain(self):
        self.turn(autoTagPeers=True)
        text = ("Claude, this is my own note.\nCodex saw a discrepancy.\nCodex, DeepSeek and I reviewed it.\n"
                "Someone, please check.\nAll, here is an update.\n> DeepSeek, quoted words.\n"
                "    Codex, indented code.\n~~~text\nDeepSeek, sample.\n~~~\n"
                "\x60\x60\x60\nCodex, sample.\n\x60\x60\x60\nSee docs@example.org.")
        self.assertEqual(self.post(text), (text, []))

    def test_only_the_pinned_member_of_an_open_ordinary_chat_turn_opts_in(self):
        text = "Codex, check the numbers."
        self.assertEqual(self.post(text), (text, []))
        self.turn(autoTagPeers=True)
        self.assertEqual(self.post(text, pinned=False), (text, []))
        self.assertEqual(self.post(text, sender="user", pinned=False), (text, []))
        self.turn(autoTagPeers=True, outcome="posted")
        self.assertEqual(self.post(text), (text, []))
        self.turn()
        self.assertEqual(self.post(text), (text, []))
        self.assertEqual(self.post("@codex, check the numbers."), ("@codex, check the numbers.", ["codex"]))


if __name__ == "__main__":
    unittest.main()
