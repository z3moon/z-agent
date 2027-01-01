#!/usr/bin/env bash
# Unit and CLI tests for bin/z-gauntlet (blinding, adapters, voting, state isolation).
#
# Usage  tests/test_gauntlet.sh
set -u
SRC="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd -P)"
BIN="${BIN:-$SRC/bin}"
S=$(mktemp -d /tmp/zgauntlettest.XXXX)
S=$(cd "$S" && pwd -P)
trap 'rm -rf "$S"' EXIT

export HOME="$S/home"
export Z_GAUNTLET_STATE_DIR="$S/state"
export Z_GAUNTLET_BIN="$BIN/z-gauntlet"
mkdir -p "$HOME" "$S/state"

python3 - <<'PY'
"""Unit tests for bin/z-gauntlet."""

from __future__ import annotations

import io
import json
import os
import shutil
import signal
import sys
import tempfile
import threading
import time
import unittest
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from unittest import mock

import importlib.machinery
import importlib.util

_gauntlet_path = Path(os.environ["Z_GAUNTLET_BIN"]).resolve()
_loader = importlib.machinery.SourceFileLoader("z_gauntlet", str(_gauntlet_path))
_spec = importlib.util.spec_from_loader("z_gauntlet", _loader)
assert _spec is not None
gauntlet = importlib.util.module_from_spec(_spec)
sys.modules["z_gauntlet"] = gauntlet
_loader.exec_module(gauntlet)


class FakeAdapter(gauntlet.BackendAdapter):
    def __init__(self, name: str, win_on_round: int, *, noop_after_round: int | None = None) -> None:
        self.name = name
        self.win_on_round = win_on_round
        self.noop_after_round = noop_after_round
        self.builder_calls = 0
        self.critic_calls = 0
        self.seen_gaps: list[str] = []
        self.seen_cwds: list[Path] = []
        self.seen_yolos: list[bool] = []

    def run_builder(self, prompt, *, cwd, model, yolo, timeout_s, control=None):
        del model, timeout_s, control
        self.builder_calls += 1
        self.seen_yolos.append(yolo)
        if "Single biggest remaining gap" in prompt:
            self.seen_gaps.append(prompt)
        out = cwd / "out" / "piece.md"
        out.parent.mkdir(parents=True, exist_ok=True)
        if self.noop_after_round is None or self.builder_calls <= self.noop_after_round:
            out.write_text(f"ours draft round {self.builder_calls}\n", encoding="utf-8")
        return gauntlet.RunResult(True, text="updated", duration_s=0.01)

    def run_critic(self, prompt, *, cwd, schema_path, images, model, timeout_s, control=None):
        del schema_path, images, model, timeout_s, control
        self.critic_calls += 1
        self.seen_cwds.append(cwd)
        assert "=== CANDIDATE A ===" in prompt
        assert "=== CANDIDATE B ===" in prompt
        # Determine which slot holds "ours draft" inside this fake to verify blind mapping.
        part_a = prompt.split("=== CANDIDATE A ===")[1].split("=== END CANDIDATE A ===")[0]
        ours_slot = "A" if "ours draft" in part_a else "B"
        bar_slot = "B" if ours_slot == "A" else "A"
        draft_text = part_a if ours_slot == "A" else prompt.split("=== CANDIDATE B ===")[1]
        round_num = int(draft_text.split("ours draft round ")[1].split()[0])
        pick = ours_slot if round_num >= self.win_on_round else bar_slot
        gap = f"{self.name} gap from round {round_num}"
        return gauntlet.RunResult(
            True,
            structured={"winner": pick, "biggest_gap": gap},
            duration_s=0.01,
        )


class GauntletUnitTests(unittest.TestCase):
    def test_blind_pair_swaps_strips_names_and_normalizes_text_ext(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            ours = root / "secret_ours_name.md"
            bar = root / "famous_bar_name.rst"
            ours.write_text("OURS", encoding="utf-8")
            bar.write_text("BAR", encoding="utf-8")
            os.utime(bar, (1_500_000_000, 1_500_000_000))

            blind = root / "blind"
            blind.mkdir()
            slot, ca, cb = gauntlet.prepare_blind_pair(
                ours, bar, blind, ours_slot="B", artifact_type="text"
            )
            self.assertEqual(slot, "B")
            self.assertEqual(ca.name, "candidate_a.txt")
            self.assertEqual(cb.name, "candidate_b.txt")
            self.assertEqual(ca.read_text(encoding="utf-8"), "BAR")
            self.assertEqual(cb.read_text(encoding="utf-8"), "OURS")
            self.assertNotEqual(int(ca.stat().st_mtime), 1_500_000_000)
            self.assertEqual(gauntlet.resolve_actual_winner("B", "B"), "ours")
            self.assertEqual(gauntlet.resolve_actual_winner("B", "A"), "bar")

    def test_blind_pair_preserves_image_extensions(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            ours = root / "render.PNG"
            bar = root / "ref.webp"
            ours.write_bytes(b"pngdata")
            bar.write_bytes(b"webpdata")
            blind = root / "blind"
            blind.mkdir()
            _, ca, cb = gauntlet.prepare_blind_pair(
                ours, bar, blind, ours_slot="A", artifact_type="image"
            )
            self.assertEqual(ca.name, "candidate_a.png")
            self.assertEqual(cb.name, "candidate_b.webp")

    def test_extract_json_object_handles_noise_and_fences(self) -> None:
        noisy = 'hook log ```json\n{"unrelated": 1}\n```\n{"winner": "A", "biggest_gap": "tight"}\ntrailing {note}'
        parsed = gauntlet._extract_json_object(noisy)
        self.assertEqual(parsed["winner"], "A")

        multi = 'prefix {"debug": true} middle {"winner": "B", "biggest_gap": "clear"} suffix'
        parsed2 = gauntlet._extract_json_object(multi)
        self.assertEqual(parsed2["winner"], "B")

    def test_parse_agy_stream_rejects_missing_result_or_error_event(self) -> None:
        with self.assertRaises(ValueError):
            gauntlet._parse_agy_stream_result('{"event":"init","conversation_id":"c1"}\n')
        with self.assertRaises(ValueError):
            gauntlet._parse_agy_stream_result('{"event":"error","message":"boom"}\n')

    def test_parse_critic_backends(self) -> None:
        self.assertEqual(
            gauntlet.parse_critic_backends("agy, claude, codex, claude"),
            ["agy", "claude", "codex"],
        )
        with self.assertRaises(ValueError):
            gauntlet.parse_critic_backends("unknown")
        with self.assertRaises(ValueError):
            gauntlet.parse_critic_backends(" , ")

    def test_resolve_backend_models(self) -> None:
        self.assertEqual(
            gauntlet.resolve_backend_models("sonnet", ["claude"], "--model"),
            {"claude": "sonnet"},
        )
        with self.assertRaises(ValueError):
            gauntlet.resolve_backend_models("sonnet", ["claude", "codex"], "--critic-model")
        self.assertEqual(
            gauntlet.resolve_backend_models(
                "claude=sonnet,codex=gpt-5.4", ["claude", "codex"], "--critic-model"
            ),
            {"claude": "sonnet", "codex": "gpt-5.4"},
        )
        with self.assertRaises(ValueError):
            gauntlet.resolve_backend_models("codex=gpt-5.4", ["claude"], "--builder-model")

    def test_validate_spec_rejects_bad_inputs(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            base_piece = {
                "id": "p1",
                "title": "Piece 1",
                "instructions": "Write it",
                "artifact_path": "out/a.txt",
                "bar_path": "bar.txt",
            }
            valid = {"goal": "Test", "pieces": [base_piece]}
            self.assertEqual(len(gauntlet.validate_spec(valid, root)), 1)

            bad_id = {"goal": "Test", "pieces": [{**base_piece, "id": "../escape"}]}
            with self.assertRaises(ValueError):
                gauntlet.validate_spec(bad_id, root)

            same_path = {"goal": "Test", "pieces": [{**base_piece, "bar_path": "out/a.txt"}]}
            with self.assertRaises(ValueError):
                gauntlet.validate_spec(same_path, root)

            bad_type = {"goal": "Test", "pieces": [{**base_piece, "artifact_type": "video"}]}
            with self.assertRaises(ValueError):
                gauntlet.validate_spec(bad_type, root)

            for same_id in ("p1", "P1"):
                dup_id = {"goal": "Test", "pieces": [base_piece, {**base_piece, "id": same_id}]}
                with self.assertRaises(ValueError):
                    gauntlet.validate_spec(dup_id, root)

            bad_cmd = {"goal": "Test", "pieces": [{**base_piece, "check_cmd": ["ls"]}]}
            with self.assertRaises(ValueError):
                gauntlet.validate_spec(bad_cmd, root)

            for criteria in (None, "Which?", ["Detail?", "Light?"]):
                gauntlet.validate_spec({"goal": "Test", "pieces": [{**base_piece, "judge_criteria": criteria}]}, root)
            for criteria in ([], ["Which?", " "], ["Which?", None], 3):
                with self.assertRaises(ValueError):
                    gauntlet.validate_spec({"goal": "Test", "pieces": [{**base_piece, "judge_criteria": criteria}]}, root)

    def test_schedule_balances_slots_per_backend(self) -> None:
        sched = gauntlet.build_critic_schedule(["agy", "claude", "codex"], 4)
        self.assertEqual(len(sched), 12)
        for b in ("agy", "claude", "codex"):
            slots = [s for name, s in sched if name == b]
            self.assertEqual(slots.count("A"), 2)
            self.assertEqual(slots.count("B"), 2)

        odd_sched = gauntlet.build_critic_schedule(["agy", "claude", "codex"], 1, odd_start="A")
        self.assertEqual(odd_sched, [("agy", "A"), ("claude", "B"), ("codex", "A")])

    def test_evaluate_panel_votes_overall_vs_per_model(self) -> None:
        votes = [
            {"backend": "claude", "actual": "ours", "gap": "bar weak", "error": ""},
            {"backend": "claude", "actual": "ours", "gap": "bar weak", "error": ""},
            {"backend": "claude", "actual": "ours", "gap": "bar weak", "error": ""},
            {"backend": "claude", "actual": "ours", "gap": "bar weak", "error": ""},
            {"backend": "codex", "actual": "ours", "gap": "bar weak", "error": ""},
            {"backend": "codex", "actual": "bar", "gap": "shipping rule flaw", "error": ""},
            {"backend": "codex", "actual": "bar", "gap": "shipping rule flaw", "error": ""},
            {"backend": "codex", "actual": "bar", "gap": "shipping rule flaw", "error": ""},
        ]
        winner_overall, o1, b1, e1, _ = gauntlet.evaluate_panel_votes(
            votes, ["claude", "codex"], 4, "overall"
        )
        self.assertEqual((winner_overall, o1, b1, e1), ("ours", 5, 3, 0))

        winner_per_model, o2, b2, e2, gap = gauntlet.evaluate_panel_votes(
            votes, ["claude", "codex"], 4, "per-model"
        )
        self.assertEqual((winner_per_model, o2, b2, e2), ("bar", 5, 3, 0))
        self.assertIn("shipping rule flaw", gap)

    def test_indeterminate_partial_errors_return_error_not_bar(self) -> None:
        votes = [
            {"backend": "claude", "actual": "ours", "gap": "", "error": ""},
            {"backend": "claude", "actual": "error", "gap": "", "error": "timeout"},
            {"backend": "claude", "actual": "error", "gap": "", "error": "timeout"},
        ]
        winner, o, b, e, msg = gauntlet.evaluate_panel_votes(votes, ["claude"], 3, "overall")
        self.assertEqual((winner, o, b, e), ("error", 1, 0, 2))
        self.assertIn("indeterminate", msg)

        decisive = [
            {"backend": "claude", "actual": "bar", "gap": "weak hook", "error": ""},
            {"backend": "claude", "actual": "bar", "gap": "slow pace", "error": ""},
            {"backend": "claude", "actual": "error", "gap": "", "error": "timeout"},
        ]
        w2, o2, b2, e2, gap2 = gauntlet.evaluate_panel_votes(decisive, ["claude"], 3, "overall")
        self.assertEqual((w2, o2, b2, e2), ("bar", 0, 2, 1))
        self.assertIn("weak hook", gap2)
        self.assertNotIn("timeout", gap2)

    def test_pass_level_decides_which_votes_count_and_how_many(self) -> None:
        def _votes(text: str, backend: str = "claude") -> list[dict]:
            kinds = {
                "W": ("ours", "large"), "0": ("bar", "none"), "s": ("bar", "small"),
                "L": ("bar", "large"), "?": ("bar", None), "E": ("error", None),
            }
            out = []
            for c in text:
                actual, size = kinds[c]
                vote = {"backend": backend, "actual": actual, "gap": f"gap {c}", "error": "boom" if c == "E" else ""}
                out.append({**vote, "gap_size": size} if size else vote)
            return out

        for text, *expected in (
            ("WWWWLL", "ours", "ours", "ours"),
            ("WWWLLL", "bar", "ours", "ours"),
            ("WW0LLL", "bar", "ours", "ours"),
            ("WW0000", "bar", "ours", "ours"),
            ("WWsLLL", "bar", "bar", "ours"),
            ("ssssss", "bar", "bar", "ours"),
            ("WW?LLL", "bar", "bar", "bar"),
            ("0sL", "bar", "bar", "ours"),
            ("WLL", "bar", "bar", "bar"),
            # A failed call blocks the verdict only while it could still change it.
            ("WWLLLE", "bar", "error", "error"),
            ("WLLLLE", "bar", "bar", "bar"),
            ("WWsLLE", "bar", "error", "ours"),
            ("WsLLLE", "bar", "bar", "error"),
        ):
            for level, want in zip(("beat", "match", "near"), expected):
                with self.subTest(votes=text, level=level):
                    got = gauntlet.evaluate_panel_votes(_votes(text), ["claude"], len(text), "overall", level)
                    self.assertEqual(got[0], want)
                    # The score stays what the critics picked.
                    self.assertEqual(got[1:3], (text.count("W"), sum(c in "0sL?" for c in text)))

        mixed = _votes("sLL") + _votes("WWW", "codex")
        for rule, want in (("overall", "ours"), ("per-model", "bar")):
            self.assertEqual(gauntlet.evaluate_panel_votes(mixed, ["claude", "codex"], 3, rule, "near")[0], want)
        two = _votes("ssL") + _votes("WWL", "codex")
        for level, want in (("match", "bar"), ("near", "ours")):
            self.assertEqual(gauntlet.evaluate_panel_votes(two, ["claude", "codex"], 3, "per-model", level)[0], want)

        unsure = _votes("sLE") + _votes("WWW", "codex")
        for level, want in (("match", "bar"), ("near", "error")):
            self.assertEqual(gauntlet.evaluate_panel_votes(unsure, ["claude", "codex"], 3, "per-model", level)[0], want)

        # Most critics still preferred the bar here, so the page shows what is left to fix.
        self.assertEqual(gauntlet.evaluate_panel_votes(_votes("W0sss"), ["claude"], 5, "overall", "near")[4], "gap s")
        self.assertEqual(gauntlet.evaluate_panel_votes(_votes("WWs"), ["claude"], 3, "overall", "near")[4], "gap W")

        # Each question has to pass at the level on its own.
        for second, want in (("ssL", "ours"), ("sLL", "bar")):
            both = [{**v, "question": q} for q, text in ((1, "WWW"), (2, second)) for v in _votes(text)]
            self.assertEqual(gauntlet.evaluate_round(both, ["claude"], 3, "overall", "near")[0], want)
            self.assertIn(
                f"Q1 claude 3:0 (3 accepted) | Q2 claude 0:3 ({second.count('s')} accepted)",
                gauntlet._format_vote_breakdown(both, ["claude"], "near"),
            )

        # The builder hears only complaints it can act on.
        gap = gauntlet.evaluate_panel_votes(_votes("0LL"), ["claude"], 3, "overall")[4]
        self.assertEqual(gap, "- [claude] gap L\n- [claude] gap L")
        self.assertIn("gap 0", gauntlet.evaluate_panel_votes(_votes("000"), ["claude"], 3, "overall")[4])

    def test_run_passes_at_the_chosen_level_without_telling_anyone(self) -> None:
        prompts: list[str] = []

        class CloseCritic(FakeAdapter):
            def run_builder(self, prompt, **kwargs):
                prompts.append(prompt)
                return super().run_builder(prompt, **kwargs)

            def run_critic(self, prompt, **kwargs):
                prompts.append(prompt)
                schema = json.loads(kwargs["schema_path"].read_text(encoding="utf-8"))
                assert schema["properties"]["gap_size"]["enum"] == ["none", "small", "large"]
                assert "gap_size" in schema["required"]
                assert gauntlet.GAP_SIZE_GUIDE in prompt
                res = super().run_critic(prompt, **kwargs)
                # Not every CLI enforces the schema.
                res.structured["gap_size"] = "Small "
                return res

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "bar.md").write_text("bar", encoding="utf-8")
            spec = root / "spec.json"
            spec.write_text(json.dumps({"goal": "G", "pieces": [{
                "id": "p1", "title": "P", "instructions": "Do it",
                "artifact_path": "out/piece.md", "bar_path": "bar.md",
            }]}), encoding="utf-8")
            for level, rc, status, summary in (
                ("beat", 1, "stopped", "0/1 pieces won blind"),
                ("match", 1, "stopped", "0/1 pieces passed blind at --pass-level match"),
                ("near", 0, "won", "1/1 pieces passed blind at --pass-level near"),
            ):
                with self.subTest(level=level):
                    prompts.clear()
                    out = io.StringIO()
                    critic = CloseCritic("claude", win_on_round=99)
                    with mock.patch.object(gauntlet, "get_adapter", return_value=critic), redirect_stdout(out):
                        self.assertEqual(gauntlet.main([
                            "run", str(spec), "--state-dir", str(root / level), "--max-rounds", "2", "--pass-level", level,
                        ]), rc)
                    self.assertIn(summary, out.getvalue())
                    self.assertEqual("ours 0 : bar 3 | claude 0:3 (3 accepted) (overall, near) -> PASSED" in out.getvalue(), rc == 0)
                    saved = json.loads((root / level / "state.json").read_text(encoding="utf-8"))
                    self.assertEqual((saved["pass_level"], saved["pieces"][0]["status"]), (level, status))
                    if level == "near":
                        self.assertEqual(gauntlet.main([
                            "run", str(spec), "--state-dir", str(root / level), "--resume", "--pass-level", level,
                        ]), 0)
                    first = saved["pieces"][0]["rounds"][0]
                    self.assertEqual((first["ours_votes"], first["bar_votes"]), (0, 3))
                    page = (root / level / "progress.html").read_text(encoding="utf-8")
                    self.assertIn("claude picked bar, gap small", page)
                    self.assertEqual("R1 PASSED" in page and "claude 0:3 (3 accepted)" in page, level == "near")
                    self.assertNotIn("WON", page)
                    self.assertTrue(prompts)
                    for prompt in prompts:
                        self.assertNotIn("pass level", prompt.lower().replace("-", " "))

    def test_render_progress_html_shows_error_votes_for_single_backend(self) -> None:
        st = gauntlet.PieceState("p1", "Piece 1", status="running", current_round=1)
        st.rounds.append(
            gauntlet.RoundRecord(
                1, "balanced", "0:2", "bar", "weak hook", 1.0, 2.0,
                ours_votes=0, bar_votes=2, error_votes=1,
                votes=[
                    {"backend": "claude", "actual": "bar"},
                    {"backend": "claude", "actual": "bar"},
                    {"backend": "claude", "actual": "error"},
                ],
            )
        )
        page = gauntlet.render_progress_html(
            goal="Goal",
            builder_name="claude",
            critic_backends=["claude"],
            critics_per_backend=3,
            win_rule="overall",
            started_at="2026-01-01 00:00:00 UTC",
            states=[st],
            stop_file=Path("/tmp/STOP"),
        )
        self.assertIn("err 1", page)
        self.assertNotIn("<img", page)

        st.rounds[0].output = "rounds/p1/round-1.png"
        st.reference = "rounds/p1/reference.jpg"
        page = gauntlet.render_progress_html(
            goal="Goal", builder_name="claude", critic_backends=["claude"], critics_per_backend=3,
            win_rule="overall", started_at="now", states=[st], stop_file=Path("/tmp/STOP"),
        )
        self.assertIn('<a href="rounds/p1/round-1.png"><img src="rounds/p1/round-1.png" alt="Round 1 output">', page)
        self.assertLess(page.index('<img src="rounds/p1/reference.jpg"'), page.index("R1 LOST"))

    def test_progress_page_survives_hostile_model_text(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            # Model replies can hold markup and half of an emoji.
            bad = "<script>\ud83d"
            votes = [
                {"question": q, "backend": "claude", "actual": a, "gap": bad, "error": bad if a == "error" else ""}
                for q, a in ((1, "bar"), (2, "error"))
            ]
            record = gauntlet.RoundRecord(1, "A", "B", "bar", bad, 1.0, 1.0, votes=votes, builder_note=bad)
            state = gauntlet.PieceState("p1", "P", rounds=[record])
            gauntlet.StateWriter(Path(td), "G", "claude", ["claude"], 1, "overall", [state]).flush()
            page = (Path(td) / "progress.html").read_text(encoding="utf-8")
            self.assertEqual(page.count("&lt;script&gt;?"), 4)
            self.assertNotIn("<script>?", page)
            self.assertIn("Q1 claude picked bar", page)
            self.assertIn("Q2 claude failed", page)
            json.loads((Path(td) / "state.json").read_text(encoding="utf-8"))

    def test_page_shows_the_questions_critics_get(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "bar.md").write_text("bar", encoding="utf-8")
            piece = {"title": "P", "instructions": "Do it", "artifact_path": "out/piece.md", "bar_path": "bar.md"}
            spec = root / "spec.json"
            spec.write_text(json.dumps({"goal": "G", "pieces": [
                {**piece, "id": "two", "judge_criteria": ["Detail <b>?", "Light?"]},
                {**piece, "id": "one", "judge_criteria": "  Only?  "},
                {**piece, "id": "none", "judge_criteria": "  "},
            ]}), encoding="utf-8")
            pages, prompts = [], []

            class Spy(FakeAdapter):
                def run_builder(self, prompt, **kwargs):
                    pages.append((root / "st" / "progress.html").read_text(encoding="utf-8"))
                    return super().run_builder(prompt, **kwargs)

                def run_critic(self, prompt, **kwargs):
                    prompts.append(prompt)
                    return super().run_critic(prompt, **kwargs)

            with mock.patch.object(gauntlet, "get_adapter", side_effect=lambda name: Spy(name, win_on_round=1)):
                self.assertEqual(gauntlet.main([
                    "run", str(spec), "--state-dir", str(root / "st"), "--critics", "1", "--critic-workers", "1",
                ]), 0)
            # Every piece shows its questions before the first builder call.
            for shown in (
                "Judging question Q1: Detail &lt;b&gt;?<",
                "Judging question Q2: Light?<",
                "Judging question: Only?<",
                f"Judging question: {gauntlet.DEFAULT_QUESTION}<",
            ):
                self.assertIn(shown, pages[0])
            asked = [p.split("Judging question: ")[1].splitlines()[0] for p in prompts]
            self.assertEqual(asked, ["Detail <b>?", "Light?", "Only?", gauntlet.DEFAULT_QUESTION])

    def test_round_output_on_the_page_is_escaped_and_bounded(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            def render(data):
                (Path(td) / "r.html").write_bytes(data)
                return gauntlet._render_file(Path(td), "r.html", "Output", "f")

            self.assertIn("<pre>&lt;script&gt;</pre>", render(b"<script>"))
            long = render(b"x" * (gauntlet.PAGE_TEXT_LIMIT + 1))
            self.assertIn("Output (shortened)", long)
            self.assertEqual(long.count("x"), gauntlet.PAGE_TEXT_LIMIT)
            self.assertEqual(render(b"\0binary"), '<a href="r.html">Open file</a>')
            (Path(td) / "r.html").unlink()
            self.assertEqual(gauntlet._render_file(Path(td), "r.html", "Output", "f"), '<a href="r.html">Open file</a>')

    def test_loop_runs_until_ours_wins_and_hides_blind_metadata(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            bar = root / "bar.md"
            bar.write_text("strong bar content\n", encoding="utf-8")
            gauntlet_dir = root / ".gauntlet"
            gauntlet_dir.mkdir()
            schema = gauntlet_dir / "critic_schema.json"
            schema.write_text(json.dumps(gauntlet.CRITIC_SCHEMA), encoding="utf-8")

            piece = {
                "id": "secret-piece-id",
                "title": "Piece 1",
                "instructions": "Write piece 1",
                "artifact_path": "out/piece.md",
                "bar_path": "bar.md",
            }
            state = gauntlet.PieceState("secret-piece-id", "Piece 1")
            fake = FakeAdapter("fake", win_on_round=3)
            writer = gauntlet.StateWriter(
                gauntlet_dir, "Test goal", "fake", ["fake"], 1, "overall", [state]
            )

            final = gauntlet.run_piece_loop(
                goal="Test goal",
                piece=piece,
                state=state,
                workdir=root,
                schema_path=schema,
                builder=fake,
                critics=[fake],
                critics_per_backend=1,
                win_rule="overall",
                builder_model=None,
                critic_models=None,
                yolo=False,
                max_rounds=None,
                deadline=None,
                timeout_s=30,
                writer=writer,
            )

            self.assertEqual(final.status, "won")
            self.assertEqual(len(final.rounds), 3)
            self.assertEqual(fake.builder_calls, 3)
            self.assertEqual(fake.critic_calls, 3)
            self.assertEqual(len(fake.seen_gaps), 2)
            self.assertIn("fake gap from round 1", fake.seen_gaps[0])
            self.assertIn("fake gap from round 2", fake.seen_gaps[1])
            for cwd in fake.seen_cwds:
                self.assertTrue(cwd.name.startswith("cmp_"))
                self.assertNotIn("secret-piece-id", cwd.name)

            progress_html = (gauntlet_dir / "progress.html").read_text(encoding="utf-8")
            self.assertIn("WON", progress_html)
            self.assertNotIn('http-equiv="refresh"', progress_html)
            for n, record in enumerate(final.rounds, 1):
                self.assertEqual(record.output, f"{writer.rounds_dir}/secret-piece-id/round-{n}.md")
                self.assertEqual((gauntlet_dir / record.output).read_text(encoding="utf-8"), f"ours draft round {n}\n")
                self.assertEqual(record.builder_note, "updated")
                self.assertIn(f"<pre>ours draft round {n}\n</pre>", progress_html)
                self.assertIn(f"fake gap from round {n}", progress_html)
            self.assertEqual(final.reference, f"{writer.rounds_dir}/secret-piece-id/reference.md")
            self.assertIn("<pre>strong bar content\n</pre>", progress_html)
            self.assertLess(progress_html.index("strong bar content"), progress_html.index("R1 LOST"))
            self.assertEqual(progress_html.count("Builder: updated"), 3)
            self.assertEqual(progress_html.count("fake picked bar"), 2)
            self.assertEqual(progress_html.count("fake picked ours"), 1)
            # Only the winning version starts unfolded.
            self.assertEqual(progress_html.count(" open><summary>"), 1)
            self.assertIn('<details id="output-secret-piece-id-3" open>', progress_html)

    def test_multi_backend_per_model_loop(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "bar.md").write_text("strong bar\n", encoding="utf-8")
            gauntlet_dir = root / ".gauntlet"
            gauntlet_dir.mkdir()
            schema = gauntlet_dir / "critic_schema.json"
            schema.write_text(json.dumps(gauntlet.CRITIC_SCHEMA), encoding="utf-8")

            piece = {
                "id": "p1",
                "title": "Piece 1",
                "instructions": "Write piece 1",
                "artifact_path": "out/piece.md",
                "bar_path": "bar.md",
            }
            state = gauntlet.PieceState("p1", "Piece 1")
            builder = FakeAdapter("claude", win_on_round=1)
            strict_critic = FakeAdapter("codex", win_on_round=2)
            writer = gauntlet.StateWriter(
                gauntlet_dir, "Test goal", "claude", ["claude", "codex"], 2, "per-model", [state]
            )

            final = gauntlet.run_piece_loop(
                goal="Test goal",
                piece=piece,
                state=state,
                workdir=root,
                schema_path=schema,
                builder=builder,
                critics=[builder, strict_critic],
                critics_per_backend=2,
                win_rule="per-model",
                builder_model=None,
                critic_models=None,
                yolo=False,
                max_rounds=None,
                deadline=None,
                timeout_s=30,
                writer=writer,
            )

            self.assertEqual(final.status, "won")
            self.assertEqual(len(final.rounds), 2)
            self.assertEqual(builder.critic_calls, 4)
            self.assertEqual(strict_critic.critic_calls, 4)
            self.assertEqual(final.rounds[0].actual_winner, "bar")
            self.assertEqual(final.rounds[1].actual_winner, "ours")
            self.assertIn("codex gap from round 1", builder.seen_gaps[0])

    def test_piece_must_win_every_question_in_the_same_round(self) -> None:
        class PickyCritic(FakeAdapter):
            wins = {"DETAIL?": {1, 3}, "LIGHT?": {2, 3}}

            def run_critic(self, prompt, **kwargs):
                (question,) = [q for q in self.wins if q in prompt]
                round_num = int(prompt.split("ours draft round ")[1].split()[0])
                self.win_on_round = round_num if round_num in self.wins[question] else 99
                res = super().run_critic(prompt, **kwargs)
                res.structured["biggest_gap"] = f"{question} gap {round_num}"
                return res

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "bar.md").write_text("strong bar\n", encoding="utf-8")
            state = gauntlet.PieceState("p1", "Piece 1")
            fake = PickyCritic("fake", win_on_round=1)
            writer = gauntlet.StateWriter(root, "G", "fake", ["fake"], 3, "overall", [state])
            final = gauntlet.run_piece_loop(
                goal="G",
                piece={
                    "id": "p1",
                    "title": "Piece 1",
                    "instructions": "Do it",
                    "artifact_path": "out/piece.md",
                    "bar_path": "bar.md",
                    "judge_criteria": ["DETAIL?", "LIGHT?"],
                },
                state=state,
                workdir=root,
                schema_path=root / "schema.json",
                builder=fake,
                critics=[fake],
                critics_per_backend=3,
                critic_workers=1,
                builder_model=None,
                critic_models=None,
                yolo=False,
                max_rounds=4,
                deadline=None,
                timeout_s=30,
                writer=writer,
            )
            self.assertEqual(final.status, "won")
            self.assertEqual([r.actual_winner for r in final.rounds], ["bar", "bar", "ours"])
            self.assertEqual([(r.ours_votes, r.bar_votes) for r in final.rounds], [(3, 3), (3, 3), (6, 0)])
            self.assertEqual(fake.critic_calls, 18)
            # Only the lost question reaches the builder.
            self.assertIn("LIGHT? gap 1", fake.seen_gaps[0])
            self.assertNotIn("DETAIL?", fake.seen_gaps[0])
            self.assertIn("DETAIL? gap 2", fake.seen_gaps[1])
            self.assertNotIn("LIGHT?", fake.seen_gaps[1].split("Single biggest remaining gap")[1])
            # Earlier rounds stay visible in short form.
            self.assertIn("- Round 1, votes 3:3. Changed: updated. Lost because: LIGHT? gap 1\n", fake.seen_gaps[1])
            page = (root / "progress.html").read_text(encoding="utf-8")
            self.assertIn("Q1 fake 3:0 | Q2 fake 0:3", page)
            self.assertIn("3 per question", page)

    def test_round_summary_is_short_and_names_only_lost_questions(self) -> None:
        def _vote(question: int, actual: str, gap: str) -> dict:
            return {"question": question, "backend": "b", "actual": actual, "gap": gap}

        rounds = [
            gauntlet.RoundRecord(
                n, "balanced", "3:3", "bar", "- [b] " + "L" * 900, 0.0, 0.0, ours_votes=3, bar_votes=3,
                votes=[_vote(1, "bar", "minority complaint"), _vote(1, "ours", ""), _vote(2, "bar", "L" * 900)],
                builder_note=f"note {n}\n\nsecond line " + "가" * 2000,
            )
            for n in range(1, 13)
        ]
        rounds.insert(11, gauntlet.RoundRecord(99, "-", "-", "error", "", 0.0, 0.0, error="boom"))
        rounds.append(gauntlet.RoundRecord(13, "-", "-", "bar", "Measurable check failed: slow", 0.0, 0.0))
        rounds.append(gauntlet.RoundRecord(14, "-", "-", "bar", "newest complaint", 0.0, 0.0))
        text = gauntlet.summarize_rounds(rounds)
        lines = text.split("\n")
        self.assertEqual(len(lines), gauntlet.HISTORY_ROUNDS)
        self.assertTrue(lines[0].startswith("- Round 5, votes 3:3. Changed: note 5 second line 가"))
        self.assertIn("Lost because: LLL", lines[0])
        self.assertLess(len(lines[0]), 800)
        self.assertEqual(lines[-2], "- Round 13. Lost because: Measurable check failed: slow")
        self.assertEqual(lines[-1], "- Round 14")
        for absent in ("minority", "boom", "newest complaint"):
            self.assertNotIn(absent, text)
        self.assertEqual(gauntlet.summarize_rounds([]), "")

    def test_resume_continues_after_the_last_round(self) -> None:
        class Tool(FakeAdapter):
            """Build p1 and p2 as separate files. Critics pick ours in the rounds listed for each piece."""
            wins = {"p1": {4}, "p2": {1}}
            broken = stopping = late_stop = idle = False

            def __init__(self) -> None:
                super().__init__("claude", win_on_round=1)
                self.built: list[tuple[str, str]] = []

            def run_builder(self, prompt, *, cwd, **kwargs):
                pid = "p1" if "(p1)" in prompt else "p2"
                self.built.append((pid, prompt))
                if self.idle:
                    return gauntlet.RunResult(True, text="nothing")
                n = sum(p == pid for p, _ in self.built) + self.offset.get(pid, 0)
                (cwd / f"{pid}.md").write_text(f"{pid} ours draft round {n}\n", encoding="utf-8")
                return gauntlet.RunResult(True, text=f"change {n}")

            def run_critic(self, prompt, **kwargs):
                for hidden in ("Recent rounds", "Changed:", "change "):
                    assert hidden not in prompt
                if self.stopping or self.late_stop:
                    kwargs["control"].request_stop("test")
                if self.broken or self.stopping:
                    return gauntlet.RunResult(False, error="limit")
                pid = "p1" if "p1 ours" in prompt else "p2"
                n = int(prompt.split("ours draft round ")[1].split()[0])
                self.win_on_round = n if n in self.wins[pid] else 99
                return super().run_critic(prompt, **kwargs)

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            bar = root / "bar.md"
            bar.write_text("strong bar\n", encoding="utf-8")
            spec = root / "spec.json"
            pieces = [
                {
                    "id": pid, "title": pid, "instructions": "Do it",
                    "artifact_path": f"{pid}.md", "bar_path": "bar.md", "judge_criteria": "Which?",
                }
                for pid in ("p1", "p2")
            ]

            def _write_spec() -> None:
                spec.write_text(json.dumps({"goal": "G", "pieces": pieces}), encoding="utf-8")

            def _run(*extra: str, **attrs) -> tuple[int, Tool, str]:
                tool = Tool()
                tool.offset = {"p1": p1_drafts}
                for key, value in attrs.items():
                    setattr(tool, key, value)
                err = io.StringIO()
                with mock.patch.object(gauntlet, "get_adapter", return_value=tool), redirect_stderr(err):
                    rc = gauntlet.main(["run", str(spec), "--state-dir", str(root / "run"), *extra])
                return rc, tool, err.getvalue()

            def _saved() -> dict:
                return json.loads((root / "run" / "state.json").read_text(encoding="utf-8"))

            _write_spec()
            p1_drafts = 0
            rc, tool, err = _run("--resume")
            self.assertEqual((rc, tool.built), (2, []))
            self.assertIn("nothing to resume", err)
            self.assertFalse((root / "run").exists())

            rc, _, _ = _run("--max-rounds", "2")
            self.assertEqual(rc, 1)
            self.assertEqual([p["status"] for p in _saved()["pieces"]], ["stopped", "won"])

            # Votes from a different comparison must not be mixed in.
            before = (root / "run" / "state.json").read_bytes()
            rc, _, err = _run("--resume", "--critics", "5")
            self.assertEqual(rc, 2)
            self.assertIn("--critic claude --critics 3 --win-rule overall --pass-level beat", err)
            self.assertEqual(_run("--resume", "--pass-level", "near")[0], 2)
            self.assertEqual(_run("--resume", "--win-rule", "per-model")[0], 2)
            self.assertEqual(_run("--resume", "--critic", "codex")[0], 2)
            removed = pieces.pop()
            _write_spec()
            rc, _, err = _run("--resume")
            self.assertEqual(rc, 2)
            self.assertIn("no longer has p2", err)
            pieces.append(removed)
            pieces[0]["judge_criteria"] = "Other?"
            _write_spec()
            rc, _, err = _run("--resume")
            self.assertEqual(rc, 2)
            self.assertIn("judging questions of p1 changed", err)
            pieces[0]["judge_criteria"] = "Which?"
            _write_spec()
            bar.write_text("another bar\n", encoding="utf-8")
            rc, _, err = _run("--resume")
            self.assertEqual(rc, 2)
            self.assertIn("reference of p1 changed", err)
            bar.write_text("strong bar\n", encoding="utf-8")
            self.assertEqual((root / "run" / "state.json").read_bytes(), before)

            # A run from before pass levels counts as beat, and an unchanged file is not judged twice.
            older = json.loads(before)
            del older["pass_level"]
            (root / "run" / "state.json").write_text(json.dumps(older), encoding="utf-8")
            rc, tool, err = _run("--resume", idle=True)
            self.assertEqual((rc, tool.critic_calls), (1, 0))
            self.assertIn("Round 3: error: Builder finished without modifying artifact", err)
            (root / "run" / "state.json").write_bytes(before)

            # Three critic failures end the run with a finished draft that nobody judged.
            p1_drafts = 2
            crashed = json.loads(before)
            crashed["pieces"][0]["status"] = "running"
            crashed["pid"] = 999_999_999
            (root / "run" / "state.json").write_text(json.dumps(crashed), encoding="utf-8")
            rc, tool, _ = _run("--resume", broken=True)
            self.assertEqual(rc, 1)
            self.assertEqual([pid for pid, _ in tool.built], ["p1"])
            self.assertIn("This is round 3.", tool.built[0][1])
            self.assertIn("- Round 1, votes 0:3. Changed: change 1. Lost because: claude gap from round 1", tool.built[0][1])
            self.assertIn("gap to close: - [claude] claude gap from round 2" , tool.built[0][1])
            self.assertEqual([r["round_num"] for r in _saved()["pieces"][0]["rounds"]], [1, 2, 3, 4, 5])

            # Stopping while critics judge that draft does not lose it either.
            p1_drafts = 3
            rc, tool, _ = _run("--resume", stopping=True)
            self.assertEqual((rc, tool.built), (1, []))
            p1 = _saved()["pieces"][0]
            self.assertEqual((p1["status"], p1["rounds"][-1]["round_num"]), ("stopped", 6))
            self.assertIn("Stopped before the critics finished", p1["rounds"][-1]["error"])

            # The draft is judged first but still has to pass the check, and a round cap counts from the resume.
            stopped = (root / "run" / "state.json").read_bytes()
            pieces[0]["check_cmd"] = "exit 1"
            _write_spec()
            draft = (root / "p1.md").read_bytes()
            rc, tool, _ = _run("--resume", "--max-rounds", "1")
            self.assertEqual((rc, tool.built, tool.critic_calls), (1, [], 0))
            (root / "run" / "state.json").write_bytes(stopped)
            rc, tool, _ = _run("--resume", "--max-rounds", "2")
            self.assertEqual((rc, len(tool.built), tool.critic_calls), (1, 1, 0))
            (root / "p1.md").write_bytes(draft)
            del pieces[0]["check_cmd"]
            _write_spec()
            (root / "run" / "state.json").write_bytes(stopped)
            # A stop that arrives with the last vote keeps the verdict.
            rc, tool, _ = _run("--resume", late_stop=True)
            self.assertEqual((rc, tool.built, tool.critic_calls), (1, [], 3))
            last = _saved()["pieces"][0]["rounds"][-1]
            self.assertEqual((last["round_num"], last["actual_winner"], last["builder_note"]), (7, "bar", "change 3"))

            rc, tool, _ = _run("--resume")
            self.assertEqual(rc, 0)
            self.assertEqual([pid for pid, _ in tool.built], ["p1"])
            self.assertIn("claude gap from round 3", tool.built[0][1].split("gap to close")[1])
            p1, p2 = _saved()["pieces"]
            self.assertEqual((p1["status"], p1["rounds"][-1]["round_num"]), ("won", 8))
            self.assertEqual((p2["status"], len(p2["rounds"])), ("won", 1))
            page = (root / "run" / "progress.html").read_text(encoding="utf-8")
            for text in ("p1 ours draft round 1\n", "p1 ours draft round 4\n", "p2 ours draft round 1\n"):
                self.assertIn(text, page)

            state = _saved()
            state["pieces"][0]["status"] = "running"
            (root / "run" / "state.json").write_text(json.dumps(state), encoding="utf-8")
            rc, tool, err = _run("--resume")
            self.assertEqual((rc, tool.built), (2, []))
            self.assertIn(f"still active as process {os.getpid()}", err)
            with mock.patch.object(gauntlet, "create_run_dir", side_effect=AssertionError), redirect_stderr(io.StringIO()):
                self.assertEqual(gauntlet.main(["run", str(spec), "--resume"]), 2)
            (root / "run" / "state.json").write_text('{"pieces": []}', encoding="utf-8")
            rc, _, err = _run("--resume")
            self.assertEqual(rc, 2)
            self.assertIn("cannot read the earlier rounds", err)

    def test_builder_has_its_own_longer_timeout(self) -> None:
        seen = []

        class TimedAdapter(FakeAdapter):
            def run_builder(self, prompt, *, timeout_s, **kwargs):
                seen.append(("builder", timeout_s))
                return super().run_builder(prompt, timeout_s=timeout_s, **kwargs)

            def run_critic(self, prompt, *, timeout_s, **kwargs):
                seen.append(("critic", timeout_s))
                return super().run_critic(prompt, timeout_s=timeout_s, **kwargs)

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "bar.md").write_text("strong bar\n", encoding="utf-8")
            spec = root / "spec.json"
            spec.write_text(json.dumps({"goal": "G", "pieces": [{
                "id": "p1", "title": "P1", "instructions": "Do it",
                "artifact_path": "out/piece.md", "bar_path": "bar.md",
            }]}), encoding="utf-8")

            def run(*argv):
                seen.clear()
                with mock.patch.object(gauntlet, "get_adapter", side_effect=lambda name: TimedAdapter(name, win_on_round=1)):
                    rc = gauntlet.main(["run", str(spec), "--state-dir", str(root / "st"), "--critics", "1", *argv])
                return rc, list(seen)

            self.assertEqual(run(), (0, [("builder", 1800), ("critic", 600)]))
            self.assertEqual(
                run("--builder-timeout", "9000", "--timeout", "30"), (0, [("builder", 9000), ("critic", 30)])
            )
            self.assertEqual(run("--builder-timeout", "0"), (2, []))

    def test_queued_critics_do_not_outlive_the_deadline(self) -> None:
        class HangingCritic(FakeAdapter):
            def run_critic(self, prompt, *, timeout_s, **kwargs):
                self.critic_calls += 1
                time.sleep(timeout_s)
                return gauntlet.RunResult(False, error="timeout")

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "bar.md").write_text("strong bar\n", encoding="utf-8")
            state = gauntlet.PieceState("p1", "Piece 1")
            fake = HangingCritic("fake", win_on_round=1)
            final = gauntlet.run_piece_loop(
                goal="G",
                piece={
                    "id": "p1",
                    "title": "Piece 1",
                    "instructions": "Do it",
                    "artifact_path": "out/piece.md",
                    "bar_path": "bar.md",
                    "judge_criteria": ["Detail?", "Light?"],
                },
                state=state,
                workdir=root,
                schema_path=root / "schema.json",
                builder=fake,
                critics=[fake],
                critics_per_backend=3,
                critic_workers=1,
                builder_model=None,
                critic_models=None,
                yolo=False,
                max_rounds=None,
                deadline=time.monotonic() + 1.2,
                timeout_s=30,
                writer=gauntlet.StateWriter(root, "G", "fake", ["fake"], 3, "overall", [state]),
            )
            self.assertEqual((final.status, final.last_error), ("stopped", "Time limit reached"))
            self.assertLess(fake.critic_calls, 4)

    def test_evaluate_round_combines_questions(self) -> None:
        def votes(question, *actuals):
            return [
                {"question": question, "backend": "claude", "actual": a, "gap": f"gap {question}", "error": "timeout"}
                for a in actuals
            ]

        won, lost, failed = ("ours",) * 3, ("bar",) * 3, ("error",) * 3
        for first, second, expected in (
            (won, won, ("ours", 6, 0, 0)),
            (won, lost, ("bar", 3, 3, 0)),
            (won, failed, ("error", 3, 0, 3)),
            (failed, lost, ("bar", 0, 3, 3)),
        ):
            result = gauntlet.evaluate_round(votes(1, *first) + votes(2, *second), ["claude"], 3, "overall")
            self.assertEqual(result[:4], expected)
        self.assertNotIn("timeout", result[4])
        both_lost = gauntlet.evaluate_round(votes(1, *lost) + votes(2, *lost), ["claude"], 3, "overall")[4]
        self.assertIn("gap 1", both_lost)
        self.assertIn("gap 2", both_lost)

    def test_unchanged_artifact_triggers_builder_error(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "bar.md").write_text("strong bar\n", encoding="utf-8")
            gauntlet_dir = root / ".gauntlet"
            gauntlet_dir.mkdir()
            schema = gauntlet_dir / "critic_schema.json"
            schema.write_text(json.dumps(gauntlet.CRITIC_SCHEMA), encoding="utf-8")

            piece = {
                "id": "p1",
                "title": "Piece 1",
                "instructions": "Write piece 1",
                "artifact_path": "out/piece.md",
                "bar_path": "bar.md",
            }
            state = gauntlet.PieceState("p1", "Piece 1")
            fake = FakeAdapter("fake", win_on_round=99, noop_after_round=1)
            writer = gauntlet.StateWriter(
                gauntlet_dir, "Test goal", "fake", ["fake"], 1, "overall", [state]
            )
            log = io.StringIO()
            with redirect_stderr(log):
                final = gauntlet.run_piece_loop(
                    goal="Test goal",
                    piece=piece,
                    state=state,
                    workdir=root,
                    schema_path=schema,
                    builder=fake,
                    critics=[fake],
                    builder_model=None,
                    critic_models=None,
                    yolo=False,
                    max_rounds=None,
                    deadline=None,
                    timeout_s=30,
                    writer=writer,
                )
            self.assertEqual(final.status, "error")
            self.assertIn("without modifying artifact", final.last_error)
            self.assertIn("Round 2: error: ", log.getvalue())
            self.assertEqual([bool(r.output) for r in final.rounds], [True, False, False, False])
            self.assertEqual(fake.critic_calls, 1)

    def test_transient_critic_error_retries_critic_without_rebuilding(self) -> None:
        class FlakyCriticAdapter(FakeAdapter):
            def run_critic(self, prompt, *, cwd, schema_path, images, model, timeout_s, control=None):
                if self.critic_calls == 1:
                    self.critic_calls += 1
                    return gauntlet.RunResult(False, error="timeout", duration_s=0.01)
                return super().run_critic(
                    prompt, cwd=cwd, schema_path=schema_path,
                    images=images, model=model, timeout_s=timeout_s, control=control,
                )

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "bar.md").write_text("strong bar\n", encoding="utf-8")
            gauntlet_dir = root / ".gauntlet"
            gauntlet_dir.mkdir()
            schema = gauntlet_dir / "critic_schema.json"
            schema.write_text(json.dumps(gauntlet.CRITIC_SCHEMA), encoding="utf-8")

            piece = {
                "id": "p1",
                "title": "Piece 1",
                "instructions": "Write piece 1",
                "artifact_path": "out/piece.md",
                "bar_path": "bar.md",
            }
            state = gauntlet.PieceState("p1", "Piece 1")
            flaky = FlakyCriticAdapter("fake", win_on_round=2)
            writer = gauntlet.StateWriter(
                gauntlet_dir, "Test goal", "fake", ["fake"], 1, "overall", [state]
            )
            final = gauntlet.run_piece_loop(
                goal="Test goal",
                piece=piece,
                state=state,
                workdir=root,
                schema_path=schema,
                builder=flaky,
                critics=[flaky],
                builder_model=None,
                critic_models=None,
                yolo=False,
                max_rounds=2,
                deadline=None,
                timeout_s=30,
                writer=writer,
            )
            self.assertEqual(final.status, "won")
            self.assertEqual(flaky.builder_calls, 2)
            self.assertEqual(flaky.critic_calls, 3)
            # The retried panel judges the draft from round 2 again.
            self.assertEqual(
                [r.output for r in final.rounds],
                [f"{writer.rounds_dir}/p1/round-{n}.md" for n in (1, 2, 2)],
            )
            self.assertEqual([r.builder_note for r in final.rounds], ["updated"] * 3)

    def test_builder_denial_continues_when_artifact_updated_and_hints_when_not(self) -> None:
        class DeniedUpdateAdapter(FakeAdapter):
            def __init__(self, *, write_file: bool) -> None:
                super().__init__("claude", win_on_round=1)
                self.write_file = write_file
                self.prompts: list[str] = []

            def run_builder(self, prompt, *, cwd, model, yolo, timeout_s, control=None):
                del model, yolo, timeout_s, control
                self.builder_calls += 1
                self.prompts.append(prompt)
                if self.write_file:
                    out = cwd / "out" / "piece.md"
                    out.parent.mkdir(parents=True, exist_ok=True)
                    out.write_text(f"ours draft round {self.builder_calls}\n", encoding="utf-8")
                msg = "claude builder permission denied: [{'tool_name': 'Bash'}]"
                return gauntlet.RunResult(False, error=msg, denied_note=msg, duration_s=0.01)

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "bar.md").write_text("strong bar\n", encoding="utf-8")
            gauntlet_dir = root / ".gauntlet"
            gauntlet_dir.mkdir()
            schema = gauntlet_dir / "critic_schema.json"
            schema.write_text(json.dumps(gauntlet.CRITIC_SCHEMA), encoding="utf-8")
            piece = {
                "id": "p1",
                "title": "Piece 1",
                "instructions": "Write piece 1",
                "artifact_path": "out/piece.md",
                "bar_path": "bar.md",
            }

            state_ok = gauntlet.PieceState("p1", "Piece 1")
            updated = DeniedUpdateAdapter(write_file=True)
            writer_ok = gauntlet.StateWriter(
                gauntlet_dir, "Test goal", "claude", ["claude"], 1, "overall", [state_ok]
            )
            final_ok = gauntlet.run_piece_loop(
                goal="Test goal", piece=piece, state=state_ok, workdir=root, schema_path=schema,
                builder=updated, critics=[updated], builder_model=None, critic_models=None,
                yolo=False, max_rounds=1, deadline=None, timeout_s=30, writer=writer_ok,
            )
            self.assertEqual(final_ok.status, "won")
            self.assertEqual(updated.critic_calls, 1)

            (root / "out" / "piece.md").write_text("stale draft\n", encoding="utf-8")
            state_err = gauntlet.PieceState("p1", "Piece 1")
            blocked = DeniedUpdateAdapter(write_file=False)
            writer_err = gauntlet.StateWriter(
                gauntlet_dir, "Test goal", "claude", ["claude"], 1, "overall", [state_err]
            )
            final_err = gauntlet.run_piece_loop(
                goal="Test goal", piece=piece, state=state_err, workdir=root, schema_path=schema,
                builder=blocked, critics=[blocked], builder_model=None, critic_models=None,
                yolo=False, max_rounds=None, deadline=None, timeout_s=30, writer=writer_err,
            )
            self.assertEqual(final_err.status, "error")
            self.assertEqual(blocked.critic_calls, 0)
            self.assertIn("avoid shell commands", blocked.prompts[1])

            piece_cap = {**piece, "capture_cmd": "echo captured > out/piece.md"}
            (root / "out" / "piece.md").unlink()
            state_cap = gauntlet.PieceState("p1", "Piece 1")
            blocked_cap = DeniedUpdateAdapter(write_file=False)
            writer_cap = gauntlet.StateWriter(
                gauntlet_dir, "Test goal", "claude", ["claude"], 1, "overall", [state_cap]
            )
            final_cap = gauntlet.run_piece_loop(
                goal="Test goal", piece=piece_cap, state=state_cap, workdir=root, schema_path=schema,
                builder=blocked_cap, critics=[blocked_cap], builder_model=None, critic_models=None,
                yolo=False, max_rounds=None, deadline=None, timeout_s=30, writer=writer_cap,
            )
            self.assertEqual(final_cap.status, "error")
            self.assertIn("permission denied", final_cap.last_error)
            self.assertFalse((root / "out" / "piece.md").exists())

    def test_check_cmd_missing_binary_stops_after_error_cap(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "bar.md").write_text("bar\n", encoding="utf-8")
            gauntlet_dir = root / ".gauntlet"
            gauntlet_dir.mkdir()
            schema = gauntlet_dir / "critic_schema.json"
            schema.write_text(json.dumps(gauntlet.CRITIC_SCHEMA), encoding="utf-8")

            piece = {
                "id": "p1",
                "title": "Piece 1",
                "instructions": "Write piece 1",
                "artifact_path": "out/piece.md",
                "bar_path": "bar.md",
                "check_cmd": "nonexistent_gauntlet_check_binary_xyz",
            }
            state = gauntlet.PieceState("p1", "Piece 1")
            fake = FakeAdapter("fake", win_on_round=1)
            writer = gauntlet.StateWriter(
                gauntlet_dir, "Test goal", "fake", ["fake"], 1, "overall", [state]
            )
            final = gauntlet.run_piece_loop(
                goal="Test goal",
                piece=piece,
                state=state,
                workdir=root,
                schema_path=schema,
                builder=fake,
                critics=[fake],
                builder_model=None,
                critic_models=None,
                yolo=False,
                max_rounds=None,
                deadline=None,
                timeout_s=30,
                writer=writer,
            )
            self.assertEqual(final.status, "error")
            self.assertIn("could not execute", final.last_error)
            self.assertEqual(len(final.rounds), 3)

            # A version that failed the check is kept as the check left it, apart from the earlier run.
            state = gauntlet.PieceState("p1", "Piece 1")
            rerun_writer = gauntlet.StateWriter(gauntlet_dir, "G", "fake", ["fake"], 1, "overall", [state])
            self.assertNotEqual(rerun_writer.rounds_dir, writer.rounds_dir)
            final = gauntlet.run_piece_loop(
                goal="Test goal",
                piece={**piece, "check_cmd": "echo formatted>> out/piece.md && exit 1"},
                state=state,
                workdir=root,
                schema_path=schema,
                builder=fake,
                critics=[fake],
                builder_model=None,
                critic_models=None,
                yolo=False,
                max_rounds=1,
                deadline=None,
                timeout_s=30,
                writer=rerun_writer,
            )
            kept = f"{rerun_writer.rounds_dir}/p1/round-1.md"
            self.assertEqual([(r.check_passed, r.output) for r in final.rounds], [(False, kept)])
            self.assertIn("formatted", (gauntlet_dir / kept).read_text(encoding="utf-8"))

    def test_missing_bar_fails_fast(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            gauntlet_dir = root / ".gauntlet"
            gauntlet_dir.mkdir()
            schema = gauntlet_dir / "critic_schema.json"
            schema.write_text(json.dumps(gauntlet.CRITIC_SCHEMA), encoding="utf-8")
            piece = {
                "id": "p1",
                "title": "Piece 1",
                "instructions": "Write piece 1",
                "artifact_path": "out/piece.md",
                "bar_path": "does_not_exist.md",
            }
            state = gauntlet.PieceState("p1", "Piece 1")
            fake = FakeAdapter("fake", win_on_round=1)
            writer = gauntlet.StateWriter(
                gauntlet_dir, "Test goal", "fake", ["fake"], 1, "overall", [state]
            )

            final = gauntlet.run_piece_loop(
                goal="Test goal",
                piece=piece,
                state=state,
                workdir=root,
                schema_path=schema,
                builder=fake,
                critics=[fake],
                builder_model=None,
                critic_models=None,
                yolo=False,
                max_rounds=None,
                deadline=None,
                timeout_s=30,
                writer=writer,
            )
            self.assertEqual(final.status, "error")
            self.assertIn("Bar file missing", final.last_error)

    def test_stop_file_ends_a_running_builder_call(self) -> None:
        class SlowBuilder(FakeAdapter):
            def run_builder(self, prompt, *, cwd, control=None, **kwargs):
                # The file appears only once the call is under way.
                code = (
                    "import pathlib, signal, time; signal.signal(signal.SIGTERM, signal.SIG_IGN); "
                    "pathlib.Path('st/STOP').touch(); time.sleep(20)"
                )
                rc, _, err, _ = gauntlet._run_subprocess([sys.executable, "-c", code], cwd=cwd, control=control)
                return gauntlet.RunResult(rc == 0, error=err)

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "bar.md").write_text("bar", encoding="utf-8")
            spec = root / "spec.json"
            piece = {"title": "P", "instructions": "Do it", "artifact_path": "a.md", "bar_path": "bar.md"}
            spec.write_text(json.dumps({"goal": "G", "pieces": [
                {**piece, "id": "p1"}, {**piece, "id": "p2"},
            ]}), encoding="utf-8")
            loop = gauntlet.run_piece_loop

            def crash_first(**kwargs):
                if kwargs["piece"]["id"] == "p1":
                    while not (root / "st" / "STOP").exists():
                        time.sleep(0.01)
                    raise PermissionError("unreadable")
                return loop(**kwargs)

            started = time.monotonic()
            with mock.patch.object(gauntlet, "get_adapter", side_effect=lambda name: SlowBuilder(name, win_on_round=1)), \
                    mock.patch.object(gauntlet, "STOP_GRACE_S", 1), \
                    mock.patch.object(gauntlet, "run_piece_loop", crash_first), \
                    self.assertRaises(PermissionError):
                gauntlet.main(["run", str(spec), "--state-dir", str(root / "st"), "--parallel", "2"])
            # The stop also reaches a call that ignores SIGTERM while another piece has crashed.
            self.assertLess(time.monotonic() - started, 10)
            state = json.loads((root / "st" / "state.json").read_text(encoding="utf-8"))
            self.assertEqual(state["pieces"][1]["status"], "stopped")

    def test_stop_file_and_control_halt_loop(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "bar.md").write_text("bar\n", encoding="utf-8")
            gauntlet_dir = root / ".gauntlet"
            gauntlet_dir.mkdir()
            schema = gauntlet_dir / "critic_schema.json"
            schema.write_text(json.dumps(gauntlet.CRITIC_SCHEMA), encoding="utf-8")

            piece = {
                "id": "p1",
                "title": "Piece 1",
                "instructions": "Write piece 1",
                "artifact_path": "out/piece.md",
                "bar_path": "bar.md",
            }
            state = gauntlet.PieceState("p1", "Piece 1")
            fake = FakeAdapter("fake", win_on_round=99)
            writer = gauntlet.StateWriter(
                gauntlet_dir, "Test goal", "fake", ["fake"], 1, "overall", [state]
            )
            control = gauntlet.RunControl(gauntlet_dir / "STOP")
            control.request_stop("test-stop")

            final = gauntlet.run_piece_loop(
                goal="Test goal",
                piece=piece,
                state=state,
                workdir=root,
                schema_path=schema,
                builder=fake,
                critics=[fake],
                builder_model=None,
                critic_models=None,
                yolo=False,
                max_rounds=None,
                deadline=None,
                timeout_s=30,
                writer=writer,
                control=control,
            )
            self.assertEqual(final.status, "stopped")
            self.assertEqual(fake.builder_calls, 0)
            self.assertNotIn('http-equiv="refresh"', (gauntlet_dir / "progress.html").read_text())

    def test_clean_env_removes_claudecode(self) -> None:
        with mock.patch.dict("os.environ", {"CLAUDECODE": "1", "PATH": "/usr/bin"}):
            env = gauntlet._clean_env()
            self.assertNotIn("CLAUDECODE", env)
            self.assertEqual(env["PATH"], "/usr/bin")

    def test_critic_prompt_is_neutral_and_does_not_leak_measurable_bar(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            ca = root / "candidate_a.txt"
            cb = root / "candidate_b.txt"
            ca.write_text("alpha", encoding="utf-8")
            cb.write_text("beta", encoding="utf-8")
            piece = {
                "id": "p1",
                "title": "Acme Brand Homepage",
                "measurable_bar": "95 to 105 words by wc -w",
                "judge_criteria": "   ",
            }
            prompt = gauntlet.build_critic_prompt(
                piece=piece,
                artifact_type="text",
                cand_a=ca,
                cand_b=cb,
            )
            self.assertNotIn("95 to 105 words", prompt)
            self.assertNotIn("Acme", prompt)
            self.assertIn("craft, clarity, and execution", prompt)

            b_prompt = gauntlet.build_builder_prompt(
                goal="G", piece={**piece, "instructions": "Do it"},
                artifact_rel="a.txt", bar_rel="b.txt", round_num=2, last_gap=None,
            )
            self.assertNotIn("Single biggest remaining gap to close: None", b_prompt)

    def test_claude_adapter_tools_isolation_and_denials(self) -> None:
        adapter = gauntlet.ClaudeAdapter()
        with tempfile.TemporaryDirectory() as td:
            schema = Path(td) / "s.json"
            schema.write_text(json.dumps(gauntlet.CRITIC_SCHEMA, indent=2), encoding="utf-8")
            ok_payload = json.dumps({
                "is_error": False,
                "result": "",
                "structured_output": {"winner": "A", "biggest_gap": "gap"},
            })
            with mock.patch.object(gauntlet, "_run_subprocess", return_value=(0, ok_payload, "", 0.5)) as mocked:
                res = adapter.run_critic("judge", cwd=Path(td), schema_path=schema, images=[], model=None, timeout_s=10)
                self.assertTrue(res.ok)
                cmd = mocked.call_args.args[0]
                self.assertEqual(cmd[cmd.index("--tools") + 1], "")
                self.assertIn("--safe-mode", cmd)
                self.assertFalse([arg for arg in cmd if "\n" in arg])

            with mock.patch.object(gauntlet, "_run_subprocess", return_value=(0, ok_payload, "", 0.5)) as mocked:
                res = adapter.run_critic(
                    "judge", cwd=Path(td), schema_path=schema,
                    images=[Path(td) / "a.png", Path(td) / "b.png"], model=None, timeout_s=10,
                )
                self.assertTrue(res.ok)
                cmd = mocked.call_args.args[0]
                self.assertEqual(cmd[cmd.index("--tools") + 1], "Read")

            denied_img_payload = json.dumps({
                "is_error": False,
                "result": "",
                "structured_output": {"winner": "A", "biggest_gap": "guessed"},
                "permission_denials": [{"tool": "Read"}],
            })
            with mock.patch.object(gauntlet, "_run_subprocess", return_value=(0, denied_img_payload, "", 0.5)):
                res = adapter.run_critic(
                    "judge", cwd=Path(td), schema_path=schema,
                    images=[Path(td) / "a.png", Path(td) / "b.png"], model=None, timeout_s=10,
                )
                self.assertFalse(res.ok)
                self.assertIn("permission denied", res.error)

            denied_payload = json.dumps({
                "is_error": False,
                "result": "I could not write the file because permission was denied.",
                "permission_denials": [{"tool": "Write"}],
            })
            with mock.patch.object(gauntlet, "_run_subprocess", return_value=(0, denied_payload, "", 0.5)) as mocked:
                res = adapter.run_builder("build", cwd=Path(td), model=None, yolo=False, timeout_s=10)
                self.assertFalse(res.ok)
                self.assertIn("permission denied", res.error)
                self.assertIn("permission denied", res.denied_note)
                cmd = mocked.call_args.args[0]
                self.assertIn("--permission-mode", cmd)
                self.assertNotIn("--dangerously-skip-permissions", cmd)

            ok_build = json.dumps({"is_error": False, "result": "done"})
            with mock.patch.object(gauntlet, "_run_subprocess", return_value=(0, ok_build, "", 0.5)) as mocked:
                res = adapter.run_builder("build", cwd=Path(td), model=None, yolo=True, timeout_s=10)
                self.assertTrue(res.ok)
                cmd = mocked.call_args.args[0]
                self.assertIn("--dangerously-skip-permissions", cmd)

    def test_claude_failure_keeps_the_reason(self) -> None:
        adapter = gauntlet.ClaudeAdapter()
        failed = json.dumps({"usage": {"pad": "x" * 900}, "is_error": True, "result": "Usage limit reached"})
        no_result = json.dumps({"usage": {"pad": "x" * 900}, "is_error": True, "errors": ["bad schema", "gave up"]})
        with tempfile.TemporaryDirectory() as td:
            schema = Path(td) / "s.json"
            schema.write_text(json.dumps(gauntlet.CRITIC_SCHEMA), encoding="utf-8")
            for out, err, want in (
                (failed, "", "Usage limit reached"),
                (failed, "unrelated warning", "Usage limit reached"),
                (no_result, "unrelated warning", "bad schema; gave up"),
                ("", "claude: not logged in", "claude: not logged in"),
                ("[]", "", "[]"),
            ):
                with mock.patch.object(gauntlet, "_run_subprocess", return_value=(1, out, err, 0.5)):
                    built = adapter.run_builder("build", cwd=Path(td), model=None, yolo=False, timeout_s=10)
                    judged = adapter.run_critic(
                        "judge", cwd=Path(td), schema_path=schema, images=[], model=None, timeout_s=10
                    )
                self.assertEqual(built.error, f"claude builder rc=1: {want}")
                self.assertEqual(judged.error, f"claude critic rc=1: {want}")

    def test_codex_adapter_uses_double_dash_before_stdin(self) -> None:
        adapter = gauntlet.CodexAdapter()
        with tempfile.TemporaryDirectory() as td:
            schema = Path(td) / "s.json"
            schema.write_text(json.dumps(gauntlet.CRITIC_SCHEMA), encoding="utf-8")
            img_a = Path(td) / "a.png"
            img_b = Path(td) / "b.png"

            def fake_run(cmd, **kwargs):
                del kwargs
                if cmd[1] == "mcp":
                    return 0, "[]", "", 0.1
                out_file = Path(cmd[cmd.index("-o") + 1])
                out_file.write_text(json.dumps({"winner": "B", "biggest_gap": "blurry"}), encoding="utf-8")
                return 0, "", "", 0.4

            with mock.patch.object(gauntlet, "_run_subprocess", side_effect=fake_run) as mocked:
                res = adapter.run_critic(
                    "judge", cwd=Path(td), schema_path=schema,
                    images=[img_a, img_b], model="gpt-5.4", timeout_s=10,
                )
                self.assertTrue(res.ok)
                cmd = mocked.call_args.args[0]
                self.assertEqual(cmd[-2:], ["--", "-"])
                self.assertIn("-i", cmd)

            with mock.patch.object(gauntlet, "_run_subprocess", return_value=(0, "ok", "", 0.3)) as mocked:
                res = adapter.run_builder("build", cwd=Path(td), model=None, yolo=True, timeout_s=10)
                self.assertTrue(res.ok)
                cmd = mocked.call_args.args[0]
                self.assertIn("--dangerously-bypass-approvals-and-sandbox", cmd)
                self.assertNotIn("--sandbox", cmd)

            with mock.patch.object(gauntlet, "_run_subprocess", return_value=(0, "ok", "", 0.3)) as mocked:
                res = adapter.run_builder("build", cwd=Path(td), model=None, yolo=False, timeout_s=10)
                self.assertTrue(res.ok)
                cmd = mocked.call_args.args[0]
                self.assertIn("--sandbox", cmd)
                self.assertIn("workspace-write", cmd)
                self.assertNotIn("--dangerously-bypass-approvals-and-sandbox", cmd)

    def test_codex_critic_home_has_login_and_config_only(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            user_home = Path(td) / "codex"
            user_home.mkdir()
            files = {"AGENTS.md": "global rules", "hooks.json": "{}", "auth.json": "login", ".env": "K=1",
                     "config.toml": 'model = "m1"\ndeveloper_instructions = "be nice"\n'}
            for name, text in files.items():
                (user_home / name).write_text(text, encoding="utf-8")
            seen = {}

            def fake_run(cmd, **kwargs):
                home = Path(kwargs["env"]["CODEX_HOME"])
                if cmd[1] == "mcp":
                    return 0, '[{"name": "repl"}, {"name": "a.b"}]', "", 0.1
                seen.update(home=home, cmd=cmd, files=sorted(f.name for f in home.iterdir()),
                            config=(home / "config.toml").read_text(encoding="utf-8"))
                (home / "auth.json").write_text("refreshed", encoding="utf-8")
                Path(cmd[cmd.index("-o") + 1]).write_text('{"winner":"A","biggest_gap":"g"}', encoding="utf-8")
                return 0, "", "", 0.1

            def judge():
                return gauntlet.CodexAdapter().run_critic(
                    "judge", cwd=Path(td), schema_path=Path(td) / "s.json", images=[], model=None, timeout_s=10,
                )

            with mock.patch.dict(os.environ, {"CODEX_HOME": str(user_home)}):
                with mock.patch.object(gauntlet, "_run_subprocess", side_effect=fake_run):
                    res = judge()
                self.assertTrue(res.ok, res.error)
                self.assertEqual(seen["files"], [".env", "auth.json", "config.toml"])
                self.assertEqual(seen["config"], files["config.toml"])
                self.assertIn('developer_instructions=""', seen["cmd"])
                self.assertIn("skills.include_instructions=false", seen["cmd"])
                disabled = [seen["cmd"][i + 1] for i, arg in enumerate(seen["cmd"]) if arg == "--disable"]
                self.assertEqual(disabled, ["hooks", "apps", "plugins"])
                self.assertIn('web_search="disabled"', seen["cmd"])
                self.assertIn('mcp_servers={"repl"={enabled=false},"a.b"={enabled=false}}', seen["cmd"])
                self.assertAlmostEqual(res.duration_s, 0.2)
                self.assertFalse(seen["home"].exists())
                self.assertEqual((user_home / "auth.json").read_text(encoding="utf-8"), "refreshed")

                with mock.patch.object(gauntlet._ctx_compat, "create_symlink", side_effect=OSError("no symlinks")):
                    res = judge()
                self.assertFalse(res.ok)
                self.assertIn("no symlinks", res.error)

                (user_home / "auth.json").unlink()
                with mock.patch.object(gauntlet, "_run_subprocess", side_effect=[(0, "[]", "", 0.1), (1, "", "401", 0.1)]):
                    res = judge()
                self.assertIn("keyring", res.error)

    def test_agy_adapter_uses_stream_json_stdin_and_sandbox(self) -> None:
        adapter = gauntlet.AgyAdapter()
        denied_stream = (
            '{"event":"init","conversation_id":"c1"}\n'
            + json.dumps({
                "event": "result",
                "result": {
                    "status": "SUCCESS",
                    "response": "Could not read file.",
                    "denied_actions": [{"action": "read_file"}],
                },
            })
            + "\n"
        )
        with mock.patch.object(gauntlet, "_run_subprocess", return_value=(0, denied_stream, "", 1.0)) as mocked:
            res = adapter.run_builder("hi", cwd=Path("."), model=None, yolo=True, timeout_s=10)
            self.assertFalse(res.ok)
            self.assertIn("denied actions", res.error)
            self.assertIn("denied actions", res.denied_note)
            cmd = mocked.call_args.args[0]
            self.assertIn("--input-format", cmd)
            self.assertIn("stream-json", cmd)
            self.assertIn("--disable-slash-commands", cmd)
            self.assertIn("--mode", cmd)
            self.assertIn("auto", cmd)
            self.assertIn("--dangerously-skip-permissions", cmd)
            self.assertFalse(any(arg.startswith("--print=") for arg in cmd))
            sent = json.loads(mocked.call_args.kwargs["stdin_text"])
            self.assertEqual(sent, {"event": "user", "message": {"content": "hi"}})

        with mock.patch.object(gauntlet, "_run_subprocess", return_value=(0, denied_stream, "", 1.0)) as mocked:
            adapter.run_builder("hi", cwd=Path("."), model=None, yolo=False, timeout_s=10)
            cmd = mocked.call_args.args[0]
            self.assertIn("--mode", cmd)
            self.assertNotIn("--dangerously-skip-permissions", cmd)

        ok_stream = json.dumps({
            "event": "result",
            "result": {
                "status": "SUCCESS",
                "response": '{"winner":"A","biggest_gap":"sharper"}',
                "structured_output": {"winner": "A", "biggest_gap": "sharper"},
            },
        }) + "\n"
        with tempfile.TemporaryDirectory() as td:
            schema = Path(td) / "s.json"
            schema.write_text(json.dumps(gauntlet.CRITIC_SCHEMA), encoding="utf-8")
            with mock.patch.object(gauntlet, "_run_subprocess", return_value=(0, ok_stream, "", 1.0)) as mocked:
                res = adapter.run_critic(
                    "judge", cwd=Path(td), schema_path=schema,
                    images=[Path(td) / "a.png"], model=None, timeout_s=10,
                )
                self.assertTrue(res.ok)
                self.assertEqual(res.structured["winner"], "A")
                cmd = mocked.call_args.args[0]
                self.assertIn("--sandbox", cmd)
                self.assertEqual(cmd[cmd.index("--mode") + 1], "auto")
                self.assertEqual(cmd[cmd.index("--agent") + 1], "blind-critic")
                agent_file = Path(td) / ".agents" / "agents" / "blind-critic" / "agent.md"
                agent = agent_file.read_text(encoding="utf-8")
                self.assertIn("inheritCustomizations: false", agent)
                self.assertIn("tools: [read_file]", agent)
                adapter.run_critic("judge", cwd=Path(td), schema_path=schema, images=[], model=None, timeout_s=10)
                self.assertIn("tools: []", agent_file.read_text(encoding="utf-8"))

            denied_img_stream = json.dumps({
                "event": "result",
                "result": {
                    "status": "SUCCESS",
                    "response": '{"winner":"A","biggest_gap":"guessed"}',
                    "structured_output": {"winner": "A", "biggest_gap": "guessed"},
                    "denied_actions": [{"action": "read_file"}],
                },
            }) + "\n"
            with mock.patch.object(gauntlet, "_run_subprocess", return_value=(0, denied_img_stream, "", 1.0)):
                res = adapter.run_critic(
                    "judge", cwd=Path(td), schema_path=schema,
                    images=[Path(td) / "a.png"], model=None, timeout_s=10,
                )
                self.assertFalse(res.ok)
                self.assertIn("denied actions", res.error)

    def test_run_subprocess_handles_oserror(self) -> None:
        with mock.patch("subprocess.Popen", side_effect=OSError(7, "Argument list too long")):
            rc, _, err, _ = gauntlet._run_subprocess(["echo", "hi"], cwd=Path("."))
            self.assertEqual(rc, 126)
            self.assertIn("Argument list too long", err)

    def test_cli_schema_check_and_run_defaults(self) -> None:
        buf = io.StringIO()
        with redirect_stdout(buf):
            rc = gauntlet.main(["schema"])
        self.assertEqual(rc, 0)
        self.assertIn('"artifact_type": "text"', buf.getvalue())

        self.assertEqual(gauntlet.main(["check", "--backends", ""]), 2)

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "bar.md").write_text("bar\n", encoding="utf-8")
            spec_path = root / "spec.json"
            spec_path.write_text(
                json.dumps({
                    "goal": "G",
                    "workdir": ".",
                    "pieces": [{
                        "id": "p1",
                        "title": "P1",
                        "instructions": "Do it",
                        "artifact_path": "out/piece.md",
                        "bar_path": "bar.md",
                    }],
                }),
                encoding="utf-8",
            )
            self.assertEqual(gauntlet.main(["run", str(spec_path), "--max-minutes", "0"]), 2)
            self.assertEqual(gauntlet.main(["run", str(spec_path), "--max-minutes", "nan"]), 2)
            self.assertEqual(
                gauntlet.main(["run", str(spec_path), "--builder", "claude", "--critic", "codex", "--model", "sonnet"]),
                2,
            )

            non_obj = root / "bad.json"
            non_obj.write_text("[]", encoding="utf-8")
            self.assertEqual(gauntlet.main(["run", str(non_obj)]), 2)

            null_wd = root / "null_wd.json"
            null_wd.write_text(
                json.dumps({
                    "goal": "G",
                    "workdir": None,
                    "pieces": [{
                        "id": "p1",
                        "title": "P1",
                        "instructions": "Do it",
                        "artifact_path": "out/piece.md",
                        "bar_path": "bar.md",
                    }],
                }),
                encoding="utf-8",
            )
            with mock.patch.object(gauntlet, "get_adapter", side_effect=lambda name: FakeAdapter(name, win_on_round=1)):
                self.assertEqual(gauntlet.main(["run", str(null_wd)]), 0)

            seen_critics: list[str] = []
            created: list[FakeAdapter] = []

            def fake_get_adapter(name: str):
                seen_critics.append(name)
                inst = FakeAdapter(name, win_on_round=1)
                created.append(inst)
                return inst

            with mock.patch.object(gauntlet, "get_adapter", side_effect=fake_get_adapter):
                rc = gauntlet.main(["run", str(spec_path), "--builder", "codex"])
            self.assertEqual(rc, 0)
            self.assertEqual(seen_critics, ["codex", "codex"])
            self.assertEqual(created[0].seen_yolos, [True])

            created.clear()
            with mock.patch.object(gauntlet, "get_adapter", side_effect=fake_get_adapter):
                rc = gauntlet.main(["run", str(spec_path), "--builder", "codex", "--no-yolo"])
            self.assertEqual(rc, 0)
            self.assertEqual(created[0].seen_yolos, [False])



    def test_init_and_state_dir_isolation(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            state_root = root / "state_root"
            project = root / "my_project"
            project.mkdir()

            with mock.patch.dict(os.environ, {"Z_GAUNTLET_STATE_DIR": str(state_root)}):
                buf = io.StringIO()
                with redirect_stdout(buf):
                    rc = gauntlet.main(["init", "--workdir", str(project), "--name", "demo"])
                self.assertEqual(rc, 0)
                info = json.loads(buf.getvalue())
                run_dir = Path(info["run_dir"])
                bar_dir = Path(info["bar_dir"])
                spec_path = Path(info["spec_path"])
                self.assertTrue(run_dir.is_dir())
                self.assertTrue(bar_dir.is_dir())
                self.assertTrue(gauntlet._is_strictly_under(run_dir, state_root))
                self.assertIn("-demo-", run_dir.name)
                self.assertEqual(Path(info["workdir"]).resolve(), project.resolve())
                expected_url = Path(gauntlet._ctx_compat.canon_path(info["progress_html"])).as_uri()
                self.assertEqual(info["progress_url"], expected_url)
                self.assertTrue(info["progress_url"].startswith("file:///"))

                bar_file = bar_dir / "essay.txt"
                bar_file.write_text("reference prose\n", encoding="utf-8")
                spec_path.write_text(
                    json.dumps({
                        "goal": "Write essay",
                        "workdir": info["workdir"],
                        "pieces": [{
                            "id": "essay",
                            "title": "Essay",
                            "instructions": "Write it",
                            "artifact_path": "out/piece.md",
                            "bar_path": str(bar_file),
                        }],
                    }),
                    encoding="utf-8",
                )

                run_buf = io.StringIO()
                with mock.patch.object(gauntlet, "get_adapter", side_effect=lambda name: FakeAdapter(name, win_on_round=1)):
                    with redirect_stdout(run_buf):
                        rc = gauntlet.main(["run", str(spec_path), "--builder", "claude"])
                self.assertEqual(rc, 0)
                run_out = run_buf.getvalue()
                self.assertIn(f"Progress page: {expected_url}", run_out)
                self.assertIn(f"Progress: {expected_url}", run_out)
                self.assertTrue((run_dir / "state.json").is_file())
                self.assertTrue((run_dir / "progress.html").is_file())
                self.assertTrue((project / "out" / "piece.md").is_file())
                self.assertFalse((project / ".gauntlet").exists())
                self.assertIn(f"Output directory: {project.resolve()}", run_out)
                self.assertNotIn("It is deleted", run_out)

                buf = io.StringIO()
                with redirect_stdout(buf):
                    self.assertEqual(gauntlet.main(["init"]), 0)
                info = json.loads(buf.getvalue())
                out_dir = Path(info["run_dir"]) / "out"
                self.assertEqual(Path(info["workdir"]), out_dir)
                self.assertTrue(out_dir.is_dir())
                Path(info["spec_path"]).write_text(
                    json.dumps({
                        "goal": "Write essay",
                        "workdir": info["workdir"],
                        "pieces": [{
                            "id": "essay",
                            "title": "Essay",
                            "instructions": "Write it",
                            "artifact_path": "out/piece.md",
                            "bar_path": str(bar_file),
                        }],
                    }),
                    encoding="utf-8",
                )
                run_buf = io.StringIO()
                with mock.patch.dict(os.environ, {"Z_GAUNTLET_RETENTION_COUNT": "5"}), \
                        mock.patch.object(gauntlet, "get_adapter", side_effect=lambda name: FakeAdapter(name, win_on_round=1)), \
                        redirect_stdout(run_buf):
                    self.assertEqual(gauntlet.main(["run", info["spec_path"], "--builder", "claude"]), 0)
                self.assertIn(f"Output directory: {out_dir}", run_buf.getvalue())
                self.assertIn("deleted after 5 newer runs", run_buf.getvalue())

                # Ad-hoc spec placed directly in project still writes runtime state under state_root.
                adhoc_bar = root / "ext_bar.txt"
                adhoc_bar.write_text("ext bar\n", encoding="utf-8")
                adhoc_spec = project / "spec.json"
                adhoc_spec.write_text(
                    json.dumps({
                        "goal": "Ad-hoc",
                        "workdir": ".",
                        "pieces": [{
                            "id": "p2",
                            "title": "P2",
                            "instructions": "Do it",
                            "artifact_path": "out/piece.md",
                            "bar_path": str(adhoc_bar),
                        }],
                    }),
                    encoding="utf-8",
                )
                out_buf = io.StringIO()
                with mock.patch.object(gauntlet, "get_adapter", side_effect=lambda name: FakeAdapter(name, win_on_round=1)):
                    with redirect_stdout(out_buf):
                        rc = gauntlet.main(["run", str(adhoc_spec), "--builder", "claude"])
                self.assertEqual(rc, 0)
                self.assertFalse((project / ".gauntlet").exists())
                self.assertFalse((project / "state.json").exists())
                self.assertFalse((project / "progress.html").exists())
                self.assertIn(str(state_root.resolve()), out_buf.getvalue())
                state_root_uri = Path(gauntlet._ctx_compat.canon_path(str(state_root))).as_uri()
                progress_lines = [
                    line for line in out_buf.getvalue().splitlines()
                    if line.startswith("Progress page: ")
                ]
                self.assertEqual(len(progress_lines), 1)
                self.assertTrue(progress_lines[0].startswith(f"Progress page: {state_root_uri}/"))
                self.assertTrue(progress_lines[0].endswith("/progress.html"))

    def test_progress_url_encodes_special_chars_and_prints_on_interrupt(self) -> None:
        import unicodedata
        from urllib.parse import urlparse
        from urllib.request import url2pathname

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            nfd_name = unicodedata.normalize("NFD", "state dir #1 café")
            state_root = root / nfd_name
            project = root / "my project"
            project.mkdir()

            with mock.patch.dict(os.environ, {"Z_GAUNTLET_STATE_DIR": str(state_root)}):
                buf = io.StringIO()
                with redirect_stdout(buf):
                    rc = gauntlet.main(["init", "--workdir", str(project), "--name", "demo"])
                self.assertEqual(rc, 0)
                info = json.loads(buf.getvalue())
                progress_url = info["progress_url"]
                self.assertTrue(progress_url.startswith("file:///"))
                self.assertTrue(progress_url.endswith("/progress.html"))
                self.assertIn("%20", progress_url)
                self.assertIn("%23", progress_url)
                self.assertNotIn(" ", progress_url)
                self.assertNotIn("#", progress_url)
                roundtrip = url2pathname(urlparse(progress_url).path)
                self.assertEqual(roundtrip, unicodedata.normalize("NFC", info["progress_html"]))

                bar_file = Path(info["bar_dir"]) / "piece.txt"
                bar_file.write_text("bar\n", encoding="utf-8")
                spec_path = Path(info["spec_path"])
                spec_path.write_text(
                    json.dumps({
                        "goal": "Spaces",
                        "workdir": info["workdir"],
                        "pieces": [{
                            "id": "p1",
                            "title": "P1",
                            "instructions": "Write it",
                            "artifact_path": "out/piece.md",
                            "bar_path": str(bar_file),
                        }],
                    }),
                    encoding="utf-8",
                )

                run_buf = io.StringIO()
                with mock.patch.object(gauntlet, "get_adapter", side_effect=lambda name: FakeAdapter(name, win_on_round=1)):
                    with redirect_stdout(run_buf):
                        rc = gauntlet.main(["run", str(spec_path), "--builder", "claude"])
                self.assertEqual(rc, 0)
                self.assertIn(f"Progress page: {progress_url}", run_buf.getvalue())
                self.assertIn("critics=claude x3 (3 per question, overall, beat)", run_buf.getvalue())
                self.assertIn(f"Progress: {progress_url}", run_buf.getvalue())

                int_buf = io.StringIO()
                with mock.patch.object(gauntlet, "get_adapter", side_effect=lambda name: FakeAdapter(name, win_on_round=1)):
                    with mock.patch.object(gauntlet, "run_piece_loop", side_effect=KeyboardInterrupt):
                        with redirect_stdout(int_buf):
                            rc = gauntlet.main(["run", str(spec_path), "--builder", "claude"])
                self.assertEqual(rc, 130)
                self.assertIn(f"Interrupted by user. Progress: {progress_url}", int_buf.getvalue())
                self.assertIn(f"Output directory: {info['workdir']}", int_buf.getvalue())

    def test_review_criteria_asks_each_critic_once(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            (root / "bar.txt").write_text("bar prose", encoding="utf-8")
            (root / "bar.png").write_bytes(b"png")
            piece = {"title": "T", "instructions": "Do it", "judge_criteria": "Which has more insight per sentence?"}
            spec = {"goal": "Write essay", "pieces": [
                {**piece, "id": "text", "artifact_path": "a.txt", "bar_path": "bar.txt"},
                {**piece, "id": "image", "artifact_path": "a.png", "bar_path": "bar.png", "artifact_type": "image"},
                {**piece, "id": "none", "artifact_path": "b.txt", "bar_path": "bar.txt", "judge_criteria": None},
            ]}
            (root / "spec.json").write_text(json.dumps(spec), encoding="utf-8")
            issue = {"quote": "per sentence", "problem": "p", "fix": "f"}
            calls = []

            class Reviewer:
                def __init__(self, name):
                    self.name = name

                def run_critic(self, prompt, *, cwd, schema_path, images, model, timeout_s, control=None):
                    calls.append((self.name, prompt, [i.name for i in images], cwd))
                    assert all(i.parent == cwd and i.is_file() and str(i) in prompt for i in images)
                    assert (model, timeout_s) == ("m1", 7) and control is not None
                    assert "issues" in json.loads(schema_path.read_text(encoding="utf-8"))["properties"]
                    if self.name == "agy" and images:
                        return gauntlet.RunResult(False, error="boom")
                    return gauntlet.RunResult(True, structured={"issues": [issue]})

            def review(*argv):
                buf = io.StringIO()
                with mock.patch.object(gauntlet, "get_adapter", side_effect=Reviewer), redirect_stdout(buf), \
                        redirect_stderr(io.StringIO()):
                    return gauntlet.main([
                        "review-criteria", str(root / "spec.json"), "--timeout", "7", *argv,
                    ]), buf.getvalue()

            rc, out = review("--critic", "claude,agy", "--critic-model", "claude=m1,agy=m1")
            self.assertEqual(rc, 1)
            self.assertEqual(json.loads(out), {
                "text": {"claude": {"issues": [issue]}, "agy": {"issues": [issue]}},
                "image": {"claude": {"issues": [issue]}, "agy": {"error": "boom"}},
            })
            self.assertEqual(len(calls), 4)
            for _, prompt, images, cwd in calls:
                for text in ("insight per sentence", "Write essay", "Do it", "Do not add, drop, or replace a quality"):
                    self.assertIn(text, prompt)
                self.assertEqual("bar prose" in prompt, not images)
                self.assertFalse(cwd.exists())

            self.assertEqual(review("--critic", "claude", "--critic-model", "m1")[0], 0)

            first = threading.Lock()

            def interrupted(*args, control, **kwargs):
                # A second signal would raise KeyboardInterrupt in the main thread.
                if first.acquire(blocking=False):
                    os.kill(os.getpid(), signal.SIGTERM)
                while not control.is_stopped():
                    time.sleep(0.01)
                return gauntlet.RunResult(False, error="stopped")

            with mock.patch.object(Reviewer, "run_critic", interrupted):
                self.assertEqual(review("--critic", "claude"), (130, ""))
            self.assertEqual(signal.getsignal(signal.SIGTERM), signal.SIG_DFL)

            spec["pieces"][0]["judge_criteria"] = ["First?", "Second?"]
            (root / "spec.json").write_text(json.dumps(spec), encoding="utf-8")
            calls.clear()
            rc, out = review("--critic", "claude", "--critic-model", "m1")
            self.assertEqual((rc, list(json.loads(out))), (0, ["text question 1", "text question 2", "image"]))
            asked = [prompt for _, prompt, images, _ in calls if not images]
            self.assertEqual(sorted("First?" in p for p in asked), [False, True])
            self.assertEqual(sorted("Second?" in p for p in asked), [False, True])

            spec["pieces"] = spec["pieces"][2:]
            (root / "spec.json").write_text(json.dumps(spec), encoding="utf-8")
            self.assertEqual(review("--critic", "claude")[0], 2)

    def test_schema_notes_and_tilde_bar_path(self) -> None:
        buf = io.StringIO()
        with redirect_stdout(buf):
            rc = gauntlet.main(["schema"])
        self.assertEqual(rc, 0)
        out = buf.getvalue()
        self.assertIn("z-gauntlet init", out)
        self.assertIn("measurable_bar is builder-only", out)

        with tempfile.TemporaryDirectory() as td:
            root = Path(td)
            home = root / "home"
            home.mkdir()
            (home / "ref.txt").write_text("bar\n", encoding="utf-8")
            project = root / "proj"
            project.mkdir()
            with mock.patch.dict(os.environ, {"HOME": str(home), "Z_GAUNTLET_STATE_DIR": str(root / "st")}):
                resolved = gauntlet._resolve_path(project, "~/ref.txt")
                self.assertEqual(resolved, (home / "ref.txt").resolve())

                # Reject blank or missing workdir in cmd_run, and reject a directory passed as bar_path.
                bad_wd = root / "bad_wd.json"
                for wd_val in ("   ", str(root / "no-such-dir")):
                    bad_wd.write_text(
                        json.dumps({
                            "goal": "G",
                            "workdir": wd_val,
                            "pieces": [{
                                "id": "p1",
                                "title": "P1",
                                "instructions": "Do it",
                                "artifact_path": "out/piece.md",
                                "bar_path": str(home / "ref.txt"),
                            }],
                        }),
                        encoding="utf-8",
                    )
                    self.assertEqual(gauntlet.main(["run", str(bad_wd)]), 2)

                dir_bar = root / "dir_bar"
                dir_bar.mkdir()
                dir_spec = root / "dir_bar.json"
                dir_spec.write_text(
                    json.dumps({
                        "goal": "G",
                        "workdir": str(project),
                        "pieces": [{
                            "id": "p1",
                            "title": "P1",
                            "instructions": "Do it",
                            "artifact_path": "out/piece.md",
                            "bar_path": str(dir_bar),
                        }],
                    }),
                    encoding="utf-8",
                )
                with mock.patch.object(gauntlet, "get_adapter", side_effect=lambda name: FakeAdapter(name, win_on_round=1)):
                    self.assertEqual(gauntlet.main(["run", str(dir_spec)]), 1)

    def test_retention_sweep_and_prune(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td).resolve()
            state_root = root / "state_root"
            project = root / "proj"
            project.mkdir()
            outside = root / "outside_target"
            outside.mkdir()
            (outside / "keep.txt").write_text("do not delete\n", encoding="utf-8")

            def _make_run(proj_name: str, run_name: str, *, age_days: float, state: dict | None, extra_bytes: int = 0) -> Path:
                rdir = state_root / proj_name / run_name
                (rdir / "bar").mkdir(parents=True, exist_ok=True)
                if extra_bytes > 0:
                    (rdir / "bar" / "ref.bin").write_bytes(b"x" * extra_bytes)
                if state is not None:
                    (rdir / "state.json").write_text(json.dumps(state), encoding="utf-8")
                ts = time.time() - age_days * 86400.0
                for p in [rdir / "bar" / "ref.bin", rdir / "state.json", rdir / "bar", rdir]:
                    if p.exists():
                        os.utime(p, (ts, ts))
                return rdir

            active_old = _make_run(
                "cur-proj",
                "20260101-000000-live",
                age_days=30,
                state={"pid": os.getpid(), "pieces": [{"id": "p1", "status": "running"}]},
                extra_bytes=512,
            )
            r1_oldest = _make_run(
                "old-proj",
                "20260102-000000-aaaa",
                age_days=28,
                state={"pid": 999999, "pieces": [{"id": "p1", "status": "won"}]},
                extra_bytes=2048,
            )
            r2_crashed = _make_run(
                "old-proj",
                "20260103-000000-dead",
                age_days=25,
                state={"pid": 999999, "pieces": [{"id": "p1", "status": "running"}]},
                extra_bytes=1024,
            )
            r3_old_kept = _make_run(
                "proj-a",
                "20260105-000000-r003",
                age_days=20,
                state={"pid": 999999, "pieces": [{"id": "p1", "status": "won"}]},
                extra_bytes=512,
            )
            r4 = _make_run(
                "proj-a",
                "20261220-000000-r004",
                age_days=8,
                state={"pid": 999999, "pieces": [{"id": "p1", "status": "won"}]},
                extra_bytes=512,
            )
            r5 = _make_run(
                "proj-b",
                "20261223-000000-r005",
                age_days=6,
                state={"pid": 999999, "pieces": [{"id": "p1", "status": "won"}]},
                extra_bytes=512,
            )
            r6 = _make_run(
                "proj-b",
                "20261227-000000-r006",
                age_days=2,
                state={"pid": 999999, "pieces": [{"id": "p1", "status": "won"}]},
                extra_bytes=512,
            )
            legacy_recent = _make_run(
                "cur-proj",
                "20261229-000000-leg1",
                age_days=0.1,
                state={"pieces": [{"id": "p1", "status": "running"}]},
            )

            # Symlinks under state_root must never be traversed or deleted outside state_root.
            os.symlink(str(outside), str(state_root / "cur-proj" / "20260101-000000-link"))

            env_base = {"Z_GAUNTLET_STATE_DIR": str(state_root)}
            with mock.patch.dict(os.environ, env_base, clear=False), \
                    mock.patch.object(gauntlet, "DEFAULT_RETENTION_COUNT", 5):
                with mock.patch.object(gauntlet._ctx_compat, "pid_alive", side_effect=lambda p: p == os.getpid()):
                    self.assertEqual(gauntlet.main(["prune", "--keep", "-1"]), 2)
                    with self.assertRaises(ValueError):
                        gauntlet.prune_runs(-1)

                    # Dry run keeps the 5 most recent runs regardless of age.
                    buf = io.StringIO()
                    with redirect_stdout(buf):
                        rc = gauntlet.main(["prune", "--dry-run", "--json"])
                    self.assertEqual(rc, 0)
                    dry = json.loads(buf.getvalue())
                    self.assertTrue(dry["dry_run"])
                    self.assertEqual(dry["keep"], 5)
                    self.assertEqual(len(dry["removed"]), 2)
                    self.assertIn(str(r1_oldest), dry["removed"])
                    self.assertIn(str(r2_crashed), dry["removed"])
                    self.assertNotIn(str(r3_old_kept), dry["removed"])
                    self.assertIn(str(active_old), dry["skipped_active"])
                    self.assertIn(str(legacy_recent), dry["skipped_active"])
                    self.assertGreaterEqual(dry["freed_bytes"], 3072)
                    self.assertTrue(r1_oldest.is_dir())

                    # Z_GAUNTLET_RETENTION_COUNT=0 disables auto-sweep on init.
                    with mock.patch.dict(os.environ, {"Z_GAUNTLET_RETENTION_COUNT": "0"}):
                        init_buf = io.StringIO()
                        with redirect_stdout(init_buf):
                            rc = gauntlet.main(["init", "--workdir", str(project)])
                        self.assertEqual(rc, 0)
                        init_disabled_run = Path(json.loads(init_buf.getvalue())["run_dir"])
                        self.assertTrue(r1_oldest.is_dir())
                        self.assertTrue(r2_crashed.is_dir())

                    # Manual prune without --keep still defaults to 5 when env disables auto-sweep.
                    with mock.patch.dict(os.environ, {"Z_GAUNTLET_RETENTION_COUNT": "0"}):
                        buf_zero_env = io.StringIO()
                        with redirect_stdout(buf_zero_env):
                            rc = gauntlet.main(["prune", "--dry-run", "--json"])
                        self.assertEqual(rc, 0)
                        self.assertEqual(json.loads(buf_zero_env.getvalue())["keep"], 5)

                    # Ensure deterministic ordering between consecutive init calls on coarse clocks.
                    ts_prev = time.time() - 5.0
                    for root_str, dirs, files in os.walk(str(init_disabled_run), topdown=False):
                        for name in files:
                            os.utime(os.path.join(root_str, name), (ts_prev, ts_prev))
                        for name in dirs:
                            os.utime(os.path.join(root_str, name), (ts_prev, ts_prev))
                    os.utime(init_disabled_run, (ts_prev, ts_prev))

                    # Default latest-5 auto-sweep on init prunes older inactive runs and empty project dirs.
                    with mock.patch.dict(os.environ, {"Z_GAUNTLET_RETENTION_COUNT": ""}):
                        init_buf = io.StringIO()
                        with redirect_stdout(init_buf):
                            rc = gauntlet.main(["init", "--workdir", str(project)])
                        self.assertEqual(rc, 0)
                        init_run2 = Path(json.loads(init_buf.getvalue())["run_dir"])
                        self.assertFalse(r1_oldest.exists())
                        self.assertFalse(r2_crashed.exists())
                        self.assertFalse((state_root / "old-proj").exists())
                        self.assertFalse(r3_old_kept.exists())
                        self.assertFalse(r4.exists())
                        self.assertFalse((state_root / "proj-a").exists())
                        self.assertTrue(init_run2.is_dir())
                        self.assertTrue(init_disabled_run.is_dir())
                        self.assertTrue(legacy_recent.is_dir())
                        self.assertTrue(r6.is_dir())
                        self.assertTrue(r5.is_dir())
                        self.assertTrue(active_old.is_dir())

                    # Z_GAUNTLET_RETENTION_COUNT sets the default count for manual prune.
                    with mock.patch.dict(os.environ, {"Z_GAUNTLET_RETENTION_COUNT": "2"}):
                        buf_env = io.StringIO()
                        with redirect_stdout(buf_env):
                            rc = gauntlet.main(["prune", "--dry-run", "--json"])
                        self.assertEqual(rc, 0)
                        env_dry = json.loads(buf_env.getvalue())
                        self.assertEqual(env_dry["keep"], 2)
                        self.assertEqual(set(env_dry["removed"]), {str(r6), str(r5)})

                    # Manual prune --keep 0 clears remaining inactive runs while preserving active runs and symlink targets.
                    buf = io.StringIO()
                    with redirect_stdout(buf):
                        rc = gauntlet.main(["prune", "--keep", "0", "--json"])
                    self.assertEqual(rc, 0)
                    pruned = json.loads(buf.getvalue())
                    self.assertEqual(pruned["keep"], 0)
                    self.assertEqual(
                        set(pruned["removed"]),
                        {str(init_run2), str(init_disabled_run), str(r6), str(r5)},
                    )
                    self.assertFalse(r6.exists())
                    self.assertFalse(r5.exists())
                    self.assertTrue(active_old.is_dir())
                    self.assertTrue(legacy_recent.is_dir())
                    self.assertTrue((outside / "keep.txt").is_file())

                    # Running an old pre-created run dir excludes itself from auto-sweep.
                    for idx in range(5):
                        _make_run(
                            "filler-proj",
                            f"2026122{idx}-000000-fil{idx}",
                            age_days=5 - idx,
                            state={"pid": 999999, "pieces": [{"id": "p1", "status": "won"}]},
                        )
                    old_self = _make_run("self-proj", "20260101-000000-self", age_days=30, state=None)
                    (old_self / "bar" / "ref.txt").write_text("bar\n", encoding="utf-8")
                    self_spec = old_self / "spec.json"
                    self_spec.write_text(
                        json.dumps({
                            "goal": "G",
                            "workdir": str(project),
                            "pieces": [{
                                "id": "p1",
                                "title": "P1",
                                "instructions": "Do it",
                                "artifact_path": "out/piece.md",
                                "bar_path": str(old_self / "bar" / "ref.txt"),
                            }],
                        }),
                        encoding="utf-8",
                    )
                    ts_old = time.time() - 30 * 86400.0
                    for p in [old_self / "bar" / "ref.txt", self_spec, old_self / "bar", old_self]:
                        os.utime(p, (ts_old, ts_old))
                    with mock.patch.object(gauntlet, "get_adapter", side_effect=lambda name: FakeAdapter(name, win_on_round=1)):
                        rc = gauntlet.main(["run", str(self_spec), "--builder", "claude"])
                    self.assertEqual(rc, 0)
                    self.assertTrue((old_self / "state.json").is_file())
                    saved = json.loads((old_self / "state.json").read_text(encoding="utf-8"))
                    self.assertEqual(saved.get("pid"), os.getpid())

    def test_prune_edge_cases_and_safety_guards(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            root = Path(td).resolve()
            missing_state = root / "missing_state"
            with mock.patch.dict(os.environ, {"Z_GAUNTLET_STATE_DIR": str(missing_state)}):
                buf = io.StringIO()
                with redirect_stdout(buf):
                    rc = gauntlet.main(["prune", "--json"])
                self.assertEqual(rc, 0)
                missing_payload = json.loads(buf.getvalue())
                self.assertEqual(missing_payload["removed"], [])
                self.assertEqual(missing_payload["keep"], 10)

                buf_txt = io.StringIO()
                with redirect_stdout(buf_txt):
                    rc = gauntlet.main(["prune"])
                self.assertEqual(rc, 0)
                self.assertIn("Nothing to prune.", buf_txt.getvalue())

            state_root = root / "state_root"
            ts_old = time.time() - 20 * 86400.0

            # Unrelated empty dir under state_root must not be removed when untouched.
            unrelated_empty = state_root / "other-empty"
            unrelated_empty.mkdir(parents=True)

            # Unrelated 2-level dir without gauntlet markers must never be deleted.
            unrelated = state_root / "other-app" / "data"
            unrelated.mkdir(parents=True)
            (unrelated / "notes.txt").write_text("keep\n", encoding="utf-8")
            os.utime(unrelated / "notes.txt", (ts_old, ts_old))
            os.utime(unrelated, (ts_old, ts_old))

            # Ten newer runs push the two older edge-case runs past the default latest-10 window.
            newer_runs: list[Path] = []
            for idx in range(10):
                rdir = state_root / "recent" / f"2026122{idx}-000000-new{idx}"
                rdir.mkdir(parents=True)
                (rdir / "state.json").write_text(
                    json.dumps({"pid": 999999, "pieces": [{"id": "p1", "status": "won"}]}),
                    encoding="utf-8",
                )
                ts_recent = time.time() - (10 - idx) * 3600.0
                os.utime(rdir / "state.json", (ts_recent, ts_recent))
                os.utime(rdir, (ts_recent, ts_recent))
                newer_runs.append(rdir)

            # Non-UTF-8 corrupt state.json must not crash init/run/prune and is treated as inactive.
            corrupt_run = state_root / "p" / "20260101-000000-bad1"
            corrupt_run.mkdir(parents=True)
            (corrupt_run / "state.json").write_bytes(b"\xff\xfe\x00invalid")
            os.utime(corrupt_run / "state.json", (ts_old, ts_old))
            os.utime(corrupt_run, (ts_old, ts_old))

            # Legacy active run older than 24h grace is pruned once past the keep window.
            legacy_expired = state_root / "p" / "20260101-000000-leg2"
            legacy_expired.mkdir(parents=True)
            (legacy_expired / "state.json").write_text(
                json.dumps({"pieces": [{"id": "p1", "status": "running"}]}),
                encoding="utf-8",
            )
            os.utime(legacy_expired / "state.json", (ts_old, ts_old))
            os.utime(legacy_expired, (ts_old, ts_old))

            with mock.patch.dict(os.environ, {"Z_GAUNTLET_STATE_DIR": str(state_root)}):
                # Invalid or negative env var falls back to 10 with a warning instead of disabling.
                for bad_val in ("5x", "3.5", "-2"):
                    err_buf = io.StringIO()
                    with mock.patch.dict(os.environ, {"Z_GAUNTLET_RETENTION_COUNT": bad_val}):
                        with redirect_stderr(err_buf):
                            self.assertEqual(gauntlet.retention_count_from_env(), 10)
                    self.assertIn("Warning:", err_buf.getvalue())

                # Human-readable prune output removes corrupt + expired legacy runs, keeps 10 newer + unrelated dir.
                buf_human = io.StringIO()
                with redirect_stdout(buf_human):
                    rc = gauntlet.main(["prune"])
                self.assertEqual(rc, 0)
                self.assertIn("Pruned 2 run(s)", buf_human.getvalue())
                self.assertFalse(corrupt_run.exists())
                self.assertFalse(legacy_expired.exists())
                for rdir in newer_runs:
                    self.assertTrue(rdir.is_dir())
                self.assertTrue((unrelated / "notes.txt").is_file())
                self.assertTrue(unrelated_empty.is_dir())

                # Equal mtime_ns breaks ties by run directory name descending.
                tied_ts_ns = int((time.time() - 10) * 1e9)
                tie_a = state_root / "tie" / "20261229-000001-aaaa"
                tie_b = state_root / "tie" / "20261229-000002-bbbb"
                for rdir in (tie_a, tie_b):
                    rdir.mkdir(parents=True)
                    sf = rdir / "state.json"
                    sf.write_text(json.dumps({"pid": 999999, "pieces": [{"id": "p1", "status": "won"}]}), encoding="utf-8")
                    os.utime(sf, ns=(tied_ts_ns, tied_ts_ns))
                    os.utime(rdir, ns=(tied_ts_ns, tied_ts_ns))
                tie_dry = gauntlet.prune_runs(1, dry_run=True)
                self.assertIn(str(tie_a), tie_dry["removed"])
                self.assertNotIn(str(tie_b), tie_dry["removed"])
                shutil.rmtree(state_root / "tie")

                # Running with --state-dir elsewhere still protects spec_path.parent under state_root.
                project = root / "proj2"
                project.mkdir()
                spec_holder = state_root / "old-holder" / "20260101-000000-hold"
                (spec_holder / "bar").mkdir(parents=True)
                bar_file = spec_holder / "bar" / "ref.txt"
                bar_file.write_text("bar\n", encoding="utf-8")
                spec_file = spec_holder / "spec.json"
                spec_file.write_text(
                    json.dumps({
                        "goal": "G",
                        "workdir": str(project),
                        "pieces": [{
                            "id": "p1",
                            "title": "P1",
                            "instructions": "Do it",
                            "artifact_path": "out/piece.md",
                            "bar_path": str(bar_file),
                        }],
                    }),
                    encoding="utf-8",
                )
                for p in [bar_file, spec_file, spec_holder / "bar", spec_holder]:
                    os.utime(p, (ts_old, ts_old))
                alt_state = root / "alt_state"
                with mock.patch.object(gauntlet, "get_adapter", side_effect=lambda name: FakeAdapter(name, win_on_round=1)):
                    rc = gauntlet.main(["run", str(spec_file), "--builder", "claude", "--state-dir", str(alt_state)])
                self.assertEqual(rc, 0)
                self.assertTrue(bar_file.is_file())
                self.assertTrue((alt_state / "state.json").is_file())

            self.assertEqual(gauntlet._format_bytes(512), "512 B")
            self.assertEqual(gauntlet._format_bytes(2048), "2.0 KB")

class _TapResult(unittest.TestResult):
    def addSuccess(self, test):
        super().addSuccess(test)
        print(f"PASS {test._testMethodName}", flush=True)

    def addFailure(self, test, err):
        super().addFailure(test, err)
        print(f"FAIL {test._testMethodName}\n{self._exc_info_to_string(err, test)}", flush=True)

    def addError(self, test, err):
        super().addError(test, err)
        print(f"FAIL {test._testMethodName}\n{self._exc_info_to_string(err, test)}", flush=True)


if __name__ == "__main__":
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(GauntletUnitTests)
    result = _TapResult()
    suite.run(result)
    passed = result.testsRun - len(result.failures) - len(result.errors)
    failed = len(result.failures) + len(result.errors)
    print(f"pass={passed} fail={failed}", flush=True)
    raise SystemExit(0 if failed == 0 else 1)
PY
