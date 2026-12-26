"""Run the terminal moderator against temporary saved answers with a scripted backend."""
import argparse
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from unittest.mock import patch

with patch.object(sys, "path", [str(Path(__file__).resolve().parents[3]), *sys.path]):
    import council


class ModeratorTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        names = ["claude", "codex", "deepseek"]
        config = {
            "order": names, "rounds": 3, "anonymous": True, "created": "2026-01-01T00:00:00",
            "members": {n: {"alias": f"Model {i}", "label": n.title()} for i, n in enumerate(names)},
            "moderator": {"label": "Moderator"}, "question_preview": "Which day?",
        }
        (self.root / "config.json").write_text(json.dumps(config))
        (self.root / "question.md").write_text("Which day?\n")
        self.run_dir = council.Run(self.root)

    def record(self, member, rnd, text, failed=False):
        path = self.run_dir.answer_path(member, rnd)
        path.parent.mkdir(exist_ok=True)
        path.write_text(text)
        info = {"status": "error" if failed else "ok", "elapsed": 1, "words": len(text.split()),
                "error": f"{member} private diagnostic" if failed else None}
        self.run_dir.done_path(member, rnd).write_text(json.dumps(info))

    def moderate(self):
        answer = "## Verdict\nFriday\n\n## Consensus\nScore: 72/100\n"
        with patch.object(council, "run_backend", return_value=(answer, None, 1.5)) as backend, \
             patch.object(council, "notify"), redirect_stdout(io.StringIO()):
            status = council.cmd_moderate(argparse.Namespace(run=str(self.root)))
        return status, backend

    def test_earlier_success_contributes_once_and_failure_does_not_reveal_identity(self):
        self.record("claude", 1, "Allow a day for packing.")
        self.record("claude", 2, "failed fragment", failed=True)
        self.record("codex", 1, "superseded")
        self.record("codex", 3, "Friday.")
        self.record("deepseek", 3, "Thursday.")
        system, prompt = council.moderator_prompt(self.run_dir)
        self.assertIn("all final-round respondents", system)
        self.assertIn("## Model 0\n\nAnswer from round 1 of 3.", prompt)
        self.assertIn("Round 2 failed. No result recorded for round 3.", prompt)
        self.assertEqual(prompt.count("Allow a day for packing."), 1)
        self.assertIn("Score agreement among final-round answers only.", prompt)
        for hidden in ["claude", "private diagnostic", "failed fragment", "superseded"]:
            self.assertNotIn(hidden, prompt)

    def test_final_round_can_be_missing_a_quorum(self):
        self.record("claude", 1, "Allow time for the ferry.")
        self.record("claude", 3, "partial", failed=True)
        self.record("codex", 3, "Friday.")
        self.record("deepseek", 3, "  ")
        status, backend = self.moderate()
        self.assertEqual(status, 0)
        backend.assert_called_once()
        prompt = backend.call_args.args[2]
        self.assertIn("Allow time for the ferry.", prompt)
        self.assertIn("Round 3 has no usable text.", prompt)
        self.assertIn("provisionally", prompt)
        self.assertIn("Model 0 = Claude", (self.root / "verdict.md").read_text())
        self.assertTrue((self.root / "transcript.md").is_file())

    def test_two_rounds_from_one_member_and_an_unfinished_file_do_not_make_two_answers(self):
        self.record("claude", 1, "Monday")
        self.record("claude", 3, "Tuesday")
        self.record("codex", 3, "", failed=True)
        self.record("deepseek", 3, "   ")
        self.run_dir.answer_path("codex", 1).write_text("no done record")
        status, backend = self.moderate()
        self.assertEqual(status, 1)
        backend.assert_not_called()
        self.assertFalse((self.root / "verdict.md").exists())

    def test_single_round_does_not_leak_anonymous_diagnostics(self):
        self.run_dir.cfg["rounds"] = 1
        self.record("claude", 1, "", failed=True)
        _, prompt = council.moderator_prompt(self.run_dir)
        self.assertNotIn("claude", prompt)
        self.assertNotIn("diagnostic", prompt)
        self.assertIn("(no answer: member did not finish)", prompt)

    def test_redo_never_waits_for_missing_rounds(self):
        self.record("claude", 1, "Monday")
        self.record("codex", 2, "Tuesday")
        self.run_dir.cfg["verdict_source"] = "old_run"
        (self.root / "config.json").write_text(json.dumps(self.run_dir.cfg))
        with patch.object(council, "wait_for_done") as wait:
            status, backend = self.moderate()
        self.assertEqual(status, 0)
        wait.assert_not_called()
        backend.assert_called_once()
        for answer in ("Monday", "Tuesday"):
            self.assertIn(answer, backend.call_args.args[2])

    def test_invalid_completion_never_supersedes_a_saved_answer(self):
        self.record("claude", 1, "Sunday")
        self.record("claude", 3, "unfinished")
        for content in ('["ok"]', '{"status":', '{}'):
            self.run_dir.done_path("claude", 3).write_text(content)
            self.assertEqual(council.latest_answers(self.run_dir), {"claude": (1, "Sunday")})

    def test_cancelled_stream_cannot_commit_a_partial_reply(self):
        for reason in ("Reply stopped.", ""):
            events = [("text", "partial"), ("cancelled", reason), ("text", "late")]
            with redirect_stdout(io.StringIO()):
                text, error, _ = council._run_stream(lambda: iter(events), "thinking")
            self.assertEqual((text, error), ("partial", "Reply stopped."))

    def test_complete_round_keeps_standard_prompt(self):
        for name in self.run_dir.order:
            self.record(name, 1, "superseded")
            self.record(name, 3, "Friday")
        system, prompt = council.moderator_prompt(self.run_dir)
        self.assertIn("critiqued each other's answers over 3 rounds", system)
        self.assertIn("(final round 3 of 3)", prompt)
        self.assertNotIn("superseded", prompt)
        self.assertNotIn("provisionally", prompt)


if __name__ == "__main__":
    unittest.main()
