"""python -m unittest discover -s nlu（不載入模型或使用顯示卡）。"""
import json
import random
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import dsl
import hand
import pre
import schema
import train_timing


class HandTest(unittest.TestCase):
    def test_timing_update(self):
        good, errors = hand.load(sorted((hand.HERE / "hand").glob("*.jsonl")))
        self.assertFalse(errors)
        _, dev = hand.partition(good, random.Random(0))
        excluded = hand.test_sentences() | {hand._norm(d["t"]) for _, d, _ in dev}
        rows = list(train_timing.training_rows())
        self.assertTrue(rows)
        self.assertTrue(excluded.isdisjoint(hand._norm(r["state"]["整句"]) for r in rows))
        # 同個說法要有對照，不能只靠看到方向就立刻轉。
        by_text = {}
        for r in rows:
            if "kind" in r["expected"]:
                by_text.setdefault(r["state"]["整句"], set()).add(r["expected"]["kind"])
        self.assertTrue(any({"fix", "corner"} <= kinds for kinds in by_text.values()))

    def test_multiclause(self):
        parsed = hand.parse_line({"t": "五十後左九十｜，接著靠右三公尺", "c": [
            {"kind": "corner", "dir": "left", "nums": ["dist", "angle"]},
            {"kind": "lane", "dir": "right", "lane_size": "number", "nums": ["meters"]},
        ]})
        text, clauses, cuts, labs, _, _ = parsed
        self.assertEqual(text, "50後左90,接著靠右3公尺")
        self.assertEqual(cuts, [6])
        split, turn, lane = hand.to_rows(*parsed, random.Random(0))
        self.assertEqual({k for k, v in split["expected"].items() if v}, {"cut6", "cut7"})
        self.assertNotIn("cut5", split["questions"])
        self.assertEqual(turn["expected"]["n1"], "angle")
        self.assertEqual(lane["expected"]["n0"], "meters")
        self.assertEqual(dsl.show(hand.gold(clauses, labs)), "turn L 90 @50; lane R 3 +0")

    def test_target_and_history(self):
        parsed = hand.parse_line({"t": "右邊要轉很多", "h": "turn R ? @0; lane L 3 @40", "c": [
            {"kind": "fix", "fix": "tighter", "fix_size": "big", "dir": "right", "target": 2},
        ]})
        row = hand.to_rows(*parsed, random.Random(0))[-1]
        self.assertIn("（2）右轉，正在做", row["state"]["之前的指令"])
        self.assertEqual(row["expected"]["target"], "2")
        self.assertEqual(dsl.show(hand.gold(parsed[1], parsed[3])), "fix tighter #2; fix tighter #2")

    def test_reject_bad_annotations(self):
        for bad in [
            {"t": "左1｜20", "c": [{"kind": "corner"}, {"kind": "dist"}]},
            {"t": "左一｜百", "c": [{"kind": "corner"}, {"kind": "dist"}]},
            {"t": "左二十", "c": [{"kind": "corner"}]},
            {"t": "第二個", "c": [{"kind": "chat", "nums": ["other"]}]},
            {"t": "靠左", "c": [{"kind": "lane", "lane_size": "number"}]},
            {"t": "取消", "c": [{"kind": "fix", "fix": "cancel", "target": 3}]},
            {"t": "打直", "c": [{"kind": "fix"}]},
            {"t": "左", "h": "cmd slow", "c": [{"kind": "answer"}]},
            {"t": "停", "c": [{"kind": "stop", "manner": "sharp"}]},
        ]:
            with self.subTest(row=bad), self.assertRaises(ValueError):
                hand.parse_line(bad)

    def test_invalid_input_preserves_output(self):
        with tempfile.TemporaryDirectory() as tmp:
            src, out = Path(tmp) / "bad.jsonl", Path(tmp) / "out.jsonl"
            src.write_text('{"t": "沒標答案"}\n')
            out.write_text("untouched")
            result = subprocess.run([sys.executable, hand.__file__, str(src), "--out", str(out)],
                                    capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("bad.jsonl:1", result.stdout)
            self.assertEqual(out.read_text(), "untouched")

    def test_overlap(self):
        self.assertEqual(hand._norm("左九十｜，然後剎車啦"), hand._norm("左９０然後煞車"))
        self.assertEqual(hand._norm(" OK！"), hand._norm("ok"))
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "repeat.jsonl"
            row = {"t": "請給我七十五公尺的空間", "c": [{"kind": "chat", "nums": ["other"]}]}
            path.write_text(json.dumps(row) + "\n" + json.dumps(dict(row, t="請給我75公尺的空間！")))
            good, errors = hand.load([path])
            self.assertEqual(len(good), 1)
            self.assertEqual(len(errors), 1)
            self.assertIn("重複", errors[0])

    def test_corpus(self):
        good, errors = hand.load(sorted((hand.HERE / "hand").glob("*.jsonl")))
        self.assertFalse(errors, errors[:5])
        train, dev = hand.partition(good, random.Random(0))
        self.assertTrue(train and dev)
        self.assertEqual(len(train) + len(dev), len(good))
        self.assertEqual(hand.partition(good, random.Random(0)), (train, dev))
        train_keys = {hand._norm(d["t"]) for _, d, _ in train}
        dev_keys = {hand._norm(d["t"]) for _, d, _ in dev}
        self.assertTrue(train_keys.isdisjoint(dev_keys))
        self.assertTrue((train_keys | dev_keys).isdisjoint(hand.test_sentences()))
        rng = random.Random(0)
        for where, _, parsed in good:
            text, clauses, cuts, labs, _, _ = parsed
            rows = hand.to_rows(*parsed, rng)
            for row in rows:
                self.assertEqual(row["questions"].keys(), row["expected"].keys(), where)
            if pre.candidates(text):
                predicted = [int(k[3:]) for k, v in rows[0]["expected"].items() if v]
                self.assertEqual([c.text for c in pre.split_at(text, predicted)], [c.text for c in clauses], where)
            actions = hand.gold(clauses, labs)
            self.assertEqual(schema.canon(dsl.parse(dsl.show(actions))), schema.canon(actions), where)


if __name__ == "__main__":
    unittest.main()
