#!/usr/bin/env python3
"""双镜时间线规划的确定性测试。

直接调用 .build/blood.dylib 与 .build/rust.dylib 的 suggest_zooms，并跑 timeline/plan.py。
两个引擎必须给出相同结果。只使用 Python 3.9+ 标准库。

    python3 timeline/test_plan.py
"""

import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from fractions import Fraction

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import plan  # noqa: E402

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEMO = os.path.join(REPO, "examples", "demo")
NORM = plan.NORM


def load_json(path):
    with open(path, encoding="utf-8") as handle:
        return json.load(handle)


def read_text(path):
    with open(path, encoding="utf-8") as handle:
        return handle.read()


def suggest(engine, clicks, reserved, duration, out_n=None):
    flat_c = [v for triple in clicks for v in triple]
    flat_r = [v for pair in reserved for v in pair]
    if out_n is None:
        out_n = 4 * (len(clicks) if clicks else 0)
    return engine.raw(flat_c, flat_r, out_n, duration)


class Native(unittest.TestCase):
    """两个引擎的 suggest_zooms：分组、冲突、delay、入参校验。"""

    @classmethod
    def setUpClass(cls):
        cls.engines = [plan.Engine(plan.engine_path(name), name) for name in plan.ENGINES]

    def both(self, clicks, reserved, duration, out_n=None):
        results = [suggest(engine, clicks, reserved, duration, out_n) for engine in self.engines]
        self.assertEqual(results[0][0], results[1][0], results)
        if results[0][0] >= 0:
            self.assertEqual(results[0][1], results[1][1], results)
        return results[0]

    def regions(self, clicks, reserved, duration):
        rc, out = self.both(clicks, reserved, duration)
        self.assertGreaterEqual(rc, 0, out)
        return [tuple(out[4 * i:4 * i + 4]) for i in range(rc)]

    def test_one_click_lead_and_delay(self):
        # f=2000：start=1000，end=2500，delay=min(500, 500, 余量)=500 → [1500, 3000)
        self.assertEqual(self.regions([(2000, 100, 200)], [], 10000), [(1500, 3000, 100, 200)])

    def test_early_click_delay_clamped_at_zero(self):
        # f=100 时 lead 被片头截断，f-start-500 < 0，delay=0 → [0, 600)
        self.assertEqual(self.regions([(100, 1, 2)], [], 10000), [(0, 600, 1, 2)])

    def test_click_at_zero(self):
        self.assertEqual(self.regions([(0, 0, 0)], [], 1000), [(0, 500, 0, 0)])

    def test_gap_2500_merges_and_uses_first_focus(self):
        # 间隔恰好 2500 仍合并；焦点取第一下，尾部按最后一下 +500，再整体后移 500。
        self.assertEqual(
            self.regions([(0, 10, 20), (2500, 30, 40)], [], 10000),
            [(0, 3000, 10, 20)],
        )

    def test_gap_2501_splits(self):
        self.assertEqual(
            self.regions([(0, 10, 20), (2501, 30, 40)], [], 10000),
            [(0, 500, 10, 20), (2001, 3501, 30, 40)],
        )

    def test_equal_timestamps_merge(self):
        self.assertEqual(
            self.regions([(1000, 1, 2), (1000, 9, 9)], [], 5000),
            [(500, 2000, 1, 2)],
        )

    def test_chain_of_2500_gaps_is_one_cluster(self):
        clicks = [(i * 2500, i, i) for i in range(5)]
        self.assertEqual(self.regions(clicks, [], 20000), [(0, 10500, 0, 0)])

    def test_conflict_with_reserved_drops_cluster(self):
        # f < b 且 l >= a：整段跳过，后面的簇照常输出。
        clicks = [(1000, 1, 2), (2000, 3, 4), (6000, 5, 6)]
        self.assertEqual(self.regions(clicks, [(1500, 2500)], 20000), [(5500, 7000, 5, 6)])

    def test_touching_reserved_end_does_not_conflict(self):
        # 保留区间是半开 [0, 2000)，点击落在 2000 不算重叠。
        self.assertEqual(self.regions([(2000, 1, 2)], [(0, 2000)], 10000), [(2000, 2500, 1, 2)])

    def test_touching_reserved_start_conflicts(self):
        self.assertEqual(self.regions([(2000, 1, 2)], [(2000, 3000)], 10000), [])

    def test_reserved_before_clips_lead(self):
        # lo=2500 > f-1000，delay 被压成 0 → [2500, 3500)
        self.assertEqual(self.regions([(3000, 5, 6)], [(0, 2500)], 10000), [(2500, 3500, 5, 6)])

    def test_reserved_after_clips_hold_and_delay(self):
        # hi=2000，end 被截到 2000，右边没有余量，delay=0。
        self.assertEqual(self.regions([(1000, 5, 6)], [(2000, 4000)], 10000), [(500, 2000, 5, 6)])

    def test_delay_limited_by_clip_end(self):
        # f=9800，end 顶到 10000，delay 只剩 200 → [8800, 10000)
        self.assertEqual(self.regions([(9800, 7, 8)], [], 10000), [(8800, 10000, 7, 8)])

    def test_last_millisecond(self):
        self.assertEqual(self.regions([(9999, 1, 2)], [], 10000), [(8999, 10000, 1, 2)])

    def test_duration_bounds(self):
        self.assertEqual(self.regions([(0, 1, 2)], [], 1), [(0, 1, 1, 2)])
        self.assertEqual(self.regions([(0, 1, 2)], [], plan.MAX_DURATION_MS), [(0, 500, 1, 2)])
        near = plan.MAX_DURATION_MS - 1
        # start=near-1000，end 先顶到片尾，右边没有余量，delay 为 0。
        self.assertEqual(
            self.regions([(near, 1, 2)], [], plan.MAX_DURATION_MS),
            [(near - 1000, plan.MAX_DURATION_MS, 1, 2)],
        )

    def test_coordinate_bounds(self):
        self.assertEqual(self.regions([(100, 0, 0)], [], 1000), [(0, 600, 0, 0)])
        self.assertEqual(
            self.regions([(100, NORM, NORM)], [], 1000),
            [(0, 600, NORM, NORM)],
        )

    def test_no_clicks(self):
        rc, out = self.both([], [], 1000, out_n=0)
        self.assertEqual(rc, 0)
        self.assertEqual(out, [])
        rc, out = self.both([], [(0, 10)], 1000, out_n=4)
        self.assertEqual(rc, 0)

    def test_reserved_may_touch(self):
        # 相接（start == 上一段 end）合法，不算重叠。
        self.assertEqual(
            self.regions([(5000, 1, 2)], [(0, 1000), (1000, 2000)], 10000),
            [(4500, 6000, 1, 2)],
        )

    def test_multiple_reserved_picks_nearest(self):
        reserved = [(0, 100), (1000, 2000), (3000, 4000)]
        self.assertEqual(self.regions([(5000, 1, 1)], reserved, 10000), [(4500, 6000, 1, 1)])

    def test_full_duration_reserved_drops_everything(self):
        self.assertEqual(self.regions([(0, 1, 1), (500, 2, 2)], [(0, 1000)], 1000), [])

    def test_invalid_returns_minus_one_and_keeps_buffer(self):
        cases = [
            ([(100, 1, 2), (50, 3, 4)], [], 10000, None),          # 时间倒退
            ([(100, NORM + 1, 0)], [], 1000, None),                # 坐标越界
            ([(100, 0, NORM + 1)], [], 1000, None),
            ([(1000, 1, 2)], [], 1000, None),                      # t == duration
            ([(0, 1, 2)], [], 0, None),
            ([(0, 1, 2)], [], plan.MAX_DURATION_MS + 1, None),
            ([(10, 1, 2)], [(5, 5)], 100, None),                   # start == end
            ([(10, 1, 2)], [(0, 101)], 100, None),                 # end 超出成片
            ([(10, 1, 2)], [(0, 100), (50, 200)], 1000, None),     # 保留区间重叠
            ([(5000, 1, 2)], [(500, 600), (100, 200)], 10000, None),  # 保留区间未排序
            ([(10, 1, 2), (20, 3, 4)], [], 1000, 4),               # 输出缓冲必须为两次点击预留 8 个元素
        ]
        for clicks, reserved, duration, out_n in cases:
            for engine in self.engines:
                rc, out = suggest(engine, clicks, reserved, duration, out_n)
                self.assertEqual(rc, -1, (engine.name, clicks, reserved, duration, out_n, out))
                self.assertEqual(out, [0] * len(out), f"{engine.name} 非法输入不应写输出缓冲")

    def test_odd_lengths_rejected(self):
        for engine in self.engines:
            rc, _ = engine.raw([10, 1, 2, 9], [], 8, 1000)
            self.assertEqual(rc, -1, engine.name)
            rc, _ = engine.raw([10, 1, 2], [0], 4, 1000)
            self.assertEqual(rc, -1, engine.name)

    def test_engines_agree_on_a_mixed_timeline(self):
        clicks = [(0, 0, 0), (100, 10, 20), (2600, 30, 40), (2601, NORM, 1), (8000, 7, 8)]
        reserved = [(500, 700), (4000, 4500)]
        self.regions(clicks, reserved, 10000)


class Projection(unittest.TestCase):
    def test_trim_and_speed(self):
        clip = plan.Clip(plan._number(1, "start") * 1000, plan._number(5, "end") * 1000, plan._number(2, "speed"))
        self.assertEqual(clip.duration, 2000)
        self.assertIsNone(clip.to_edited(Fraction(999)))
        self.assertEqual(clip.to_edited(Fraction(1000)), 0)
        self.assertEqual(clip.to_edited(Fraction(1400)), 200)
        self.assertEqual(clip.to_edited(Fraction(4999)), 1999)
        self.assertIsNone(clip.to_edited(Fraction(5000)))
        self.assertEqual(clip.interval_to_edited(Fraction(1500), Fraction(2000)), (250, 500))

    def test_half_up_not_bankers(self):
        clip = plan.Clip(Fraction(0), Fraction(5000), Fraction(1))
        clicks = [(1000, Fraction("0.0000005"), Fraction("0.1234565"))]
        self.assertEqual(plan.project_clicks(clip, clicks), [(1000, 1, 123457)])
        self.assertEqual(plan.project_clicks(clip, [(0, Fraction(0), Fraction(1))]), [(0, 0, NORM)])

    def test_speed_bounds_and_duration_cap(self):
        with self.assertRaises(plan.PlanError):
            plan.build_clip({"input": "v.mp4", "end": 1, "speed": 0.249}, ".")
        with self.assertRaises(plan.PlanError):
            plan.build_clip({"input": "v.mp4", "end": 1, "speed": 4.001}, ".")
        with self.assertRaises(plan.PlanError):
            plan.build_clip({"input": "v.mp4", "start": 1, "end": 1, "speed": 1}, ".")
        clip = plan.build_clip({"input": "v.mp4", "end": 86400, "speed": 1}, ".")
        self.assertEqual(clip.duration, plan.MAX_DURATION_MS)
        with self.assertRaises(plan.PlanError):
            plan.build_clip({"input": "v.mp4", "end": 86400.001, "speed": 1}, ".")

    def test_manual_intervals_merge_when_overlapping(self):
        clip = plan.Clip(Fraction(0), Fraction(10000), Fraction(1))
        spans = plan.parse_manual({"manual": [
            {"start": 1, "end": 3, "x": 0, "y": 0},
            {"start": 2, "end": 4, "x": 1, "y": 1},
            {"start": 4, "end": 5, "x": 0.5, "y": 0.5},
        ]})
        self.assertEqual(plan.reservations(clip, spans), [(1000, 5000)])

    def test_short_window_expands_to_one_millisecond(self):
        # start=0.0009s、speed=0.25 时，成片第 0 毫秒向内取整不足 1 毫秒。
        clip = plan.build_clip({"input": "v.mp4", "start": 0.0009, "end": 0.1, "speed": 0.25}, ".")
        self.assertIsNone(clip.interval_to_source(0, 1))
        # 成片 [0, 1) 对应原始 [0.9, 1.15) 毫秒，不能扩到裁剪起点以前。
        self.assertEqual(plan._one_ms(clip, [], 0, 1), (1, 2))
        # [1, 2) 会碰到 1.15 起的手动聚焦，不能挪到别处。
        manual = [(Fraction("1.15"), Fraction(50))]
        self.assertIsNone(plan._one_ms(clip, manual, 0, 1))
        # 窗口已被手动聚焦占满。
        self.assertIsNone(plan._one_ms(clip, [(Fraction("0.9"), Fraction(100))], 0, 1))
        # 成片 [100, 101) 对应原始 [25.9, 26.15)，[25, 26) 不包含点击时刻 26。
        self.assertEqual(plan._one_ms(clip, [], 100, 101), (26, 27))
        self.assertIsNone(plan._one_ms(clip, [(Fraction("26.15"), Fraction(30))], 100, 101))

    def test_short_suggestion_cannot_extend_past_trim_end(self):
        clip = plan.Clip(Fraction(0), Fraction("10.25"), Fraction("0.25"))
        self.assertIsNone(plan._one_ms(clip, [], 40, 41))


class Command(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        missing = [n for n in ("project.json", "screen.mp4", "trace.csv") if not os.path.isfile(os.path.join(DEMO, n))]
        if missing:
            raise RuntimeError(f"缺少演示素材 {missing}，请先运行 make fixture（或 make test-timeline）")
        cls.tmp = tempfile.mkdtemp(prefix="timeline-plan-")
        cls.video = os.path.join(cls.tmp, "screen.mp4")
        shutil.copy(os.path.join(DEMO, "screen.mp4"), cls.video)

    @classmethod
    def tearDownClass(cls):
        shutil.rmtree(cls.tmp, ignore_errors=True)

    def setUp(self):
        self.work = tempfile.mkdtemp(prefix="case-", dir=self.tmp)
        self.addCleanup(shutil.rmtree, self.work, True)

    def write_project(self, name, data):
        path = os.path.join(self.work, name)
        with open(path, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False)
        return path

    def write_trace(self, name, body):
        path = os.path.join(self.work, name)
        with open(path, "w", encoding="utf-8", newline="") as f:
            f.write(body)
        return path

    def run_plan(self, args):
        proc = subprocess.run(
            [sys.executable, os.path.join(REPO, "timeline", "plan.py"), *args],
            cwd=REPO, capture_output=True, text=True,
        )
        return proc.returncode, proc.stdout, proc.stderr

    def test_demo_project_both_engines_keep_original(self):
        original = os.path.join(DEMO, "project.json")
        with open(original, "rb") as handle:
            digest = hashlib.sha256(handle.read()).digest()
        manuals = []
        for engine in plan.ENGINES:
            out = os.path.join(self.work, f"{engine}.duojing")
            rc, stdout, stderr = self.run_plan([original, out, "--engine", engine])
            self.assertEqual(rc, 0, stderr)
            self.assertIn("已关闭自动缩放", stdout)
            data = load_json(out)
            self.assertFalse(data["autoZoom"])
            for key in ("input", "trace", "webcam"):
                self.assertEqual(
                    os.path.normpath(os.path.join(self.work, data[key])),
                    os.path.join(DEMO, {"input": "screen.mp4", "trace": "trace.csv", "webcam": "webcam.mov"}[key]),
                    key,
                )
            manuals.append(data["manual"])
            with open(original, "rb") as handle:
                self.assertEqual(hashlib.sha256(handle.read()).digest(), digest)
        self.assertEqual(manuals[0], manuals[1])
        self.assertEqual(manuals[0], [
            {"start": 0.9, "end": 4.6, "x": 0.218, "y": 0.6819},
            {"start": 5.7, "end": 7.2, "x": 0.5, "y": 0.79},
        ])

    def test_end_zero_uses_ffprobe(self):
        trace = os.path.join(DEMO, "trace.csv")
        src = self.write_project("e0.json", {"input": "screen.mp4", "trace": os.path.relpath(trace, self.work)})
        os.symlink(self.video, os.path.join(self.work, "screen.mp4"))
        out = os.path.join(self.work, "e0-out.json")
        rc, stdout, stderr = self.run_plan([src, out, "--engine", "rust"])
        self.assertEqual(rc, 0, stderr)
        data = load_json(out)
        self.assertEqual(data["manual"][0]["start"], 0.9)
        self.assertEqual(data["manual"][0]["end"], 4.6)
        self.assertTrue(data["trace"].endswith("trace.csv"))

    def test_trim_speed_and_manual_conflict(self):
        # 1s–5s、2 倍速。1400ms 与 3600ms 投影后间隔 1100ms，合成一簇，
        # 并与手动聚焦 [1.5, 2.0) 在成片上的 [250, 500) 冲突，整簇舍弃。
        trace = self.write_trace("t.csv",
            "time_ms,x,y,click\n1400,0.2180,0.6819,1\n3600,0.8375,0.1681,1\n")
        src = self.write_project("p.json", {
            "input": "v.mp4", "start": 1, "end": 5, "speed": 2,
            "manual": [{"start": 1.5, "end": 2.0, "x": 0.2, "y": 0.3}],
            "captions": [{"start": 1, "end": 2, "text": "打开菜单"}],
        })
        outs = []
        for engine in plan.ENGINES:
            out = os.path.join(self.work, f"{engine}.json")
            rc, _, stderr = self.run_plan([src, out, "--engine", engine, "--trace", trace])
            self.assertEqual(rc, 0, stderr)
            outs.append(load_json(out))
        self.assertEqual(outs[0], outs[1])
        self.assertEqual(outs[0]["manual"], [{"start": 1.5, "end": 2.0, "x": 0.2, "y": 0.3}])
        self.assertFalse(outs[0]["autoZoom"])
        self.assertEqual(outs[0]["captions"][0]["text"], "打开菜单")

    def test_speed_projects_surviving_click(self):
        # 只有 3600ms 一次点击：成片 1300，建议 [500, 2000) 换回原始 [2.0, 5.0)。
        trace = self.write_trace("one.csv", "time_ms,x,y,click\n3600,0.5000005,0.25,1\n")
        src = self.write_project("p.json", {"input": "v.mp4", "start": 1, "end": 5, "speed": 2})
        out = os.path.join(self.work, "out.json")
        rc, _, stderr = self.run_plan([src, out, "--engine", "blood", "--trace", trace])
        self.assertEqual(rc, 0, stderr)
        manual = load_json(out)["manual"]
        self.assertEqual(manual, [{"start": 2.0, "end": 5.0, "x": 0.500001, "y": 0.25}])

    def test_boundary_cases_through_cli(self):
        cases = {
            "merge": ("2000,0.10,0.20,1\n4500,0.30,0.40,1\n", [
                {"start": 1.5, "end": 5.5, "x": 0.1, "y": 0.2},
            ]),
            "split": ("2000,0.10,0.20,1\n4501,0.30,0.40,1\n", [
                {"start": 1.5, "end": 3.0, "x": 0.1, "y": 0.2},
                {"start": 4.001, "end": 5.501, "x": 0.3, "y": 0.4},
            ]),
            "early": ("100,0.25,0.75,1\n", [
                {"start": 0.0, "end": 0.6, "x": 0.25, "y": 0.75},
            ]),
            "late": ("9800,0.5,0.5,1\n", [
                {"start": 8.8, "end": 10.0, "x": 0.5, "y": 0.5},
            ]),
        }
        src = self.write_project("p.json", {"input": "v.mp4", "end": 10})
        for name, (rows, expected) in cases.items():
            trace = self.write_trace(name + ".csv", "time_ms,x,y,click\n" + rows)
            for engine in plan.ENGINES:
                out = os.path.join(self.work, f"{name}-{engine}.json")
                rc, _, stderr = self.run_plan([src, out, "--engine", engine, "--trace", trace])
                self.assertEqual(rc, 0, stderr)
                self.assertEqual(load_json(out)["manual"], expected, name)

    def test_click_at_trim_end_is_excluded(self):
        trace = self.write_trace("edge.csv", "time_ms,x,y,click\n1000,0.25,0.75,1\n")
        src = self.write_project("p.json", {"input": "v.mp4", "start": 0, "end": 1})
        out = os.path.join(self.work, "out.json")
        rc, _, stderr = self.run_plan([src, out, "--engine", "rust", "--trace", trace])
        self.assertEqual(rc, 0, stderr)
        self.assertEqual(load_json(out)["manual"], [])

    def test_short_suggestion_skipped_if_no_room_beside_manual(self):
        trace = self.write_trace("z.csv", "time_ms,x,y,click\n1,0.5,0.25,1\n")
        src = self.write_project("p.json", {
            "input": "v.mp4", "start": 0.0009, "end": 0.1, "speed": 0.25,
            "manual": [{"start": 0.00115, "end": 0.05, "x": 0.2, "y": 0.3}],
        })
        for engine in plan.ENGINES:
            out = os.path.join(self.work, f"{engine}.json")
            rc, stdout, stderr = self.run_plan([src, out, "--engine", engine, "--trace", trace])
            self.assertEqual(rc, 0, stderr)
            self.assertIn("另有 1 条", stdout)
            self.assertIn("已忽略", stdout)
            self.assertEqual(load_json(out)["manual"], load_json(src)["manual"])

    def test_paths_absolute_and_rebased(self):
        trace = self.write_trace("trace.csv", "time_ms,x,y,click\n100,0.2,0.2,1\n")
        nested = os.path.join(self.work, "in")
        os.makedirs(nested)
        src = os.path.join(nested, "p.duojing")
        with open(src, "w", encoding="utf-8") as f:
            json.dump({"input": os.path.abspath(self.video), "trace": "../trace.csv", "webcam": "cam.mov", "end": 2}, f)
        out_dir = os.path.join(self.work, "out")
        os.makedirs(out_dir)
        out = os.path.join(out_dir, "q.json")
        rc, _, stderr = self.run_plan([src, out, "--engine", "rust"])
        self.assertEqual(rc, 0, stderr)
        data = load_json(out)
        self.assertEqual(data["input"], os.path.abspath(self.video))
        self.assertEqual(os.path.normpath(os.path.join(out_dir, data["trace"])), trace)
        self.assertEqual(data["webcam"], os.path.join("..", "in", "cam.mov"))

    def test_refuses_to_overwrite_original_trace_or_missing_dir(self):
        src = self.write_project("p.json", {"input": "v.mp4", "end": 1, "trace": "t.csv"})
        trace = self.write_trace("t.csv", "time_ms,x,y,click\n10,0.1,0.2,1\n")
        rc, _, stderr = self.run_plan([src, src, "--engine", "blood", "--force"])
        self.assertEqual(rc, 1)
        self.assertIn("绝不覆盖原工程", stderr)
        rc, _, stderr = self.run_plan([src, trace, "--engine", "blood"])
        self.assertEqual(rc, 1)
        self.assertIn("trace", stderr)
        rc, _, stderr = self.run_plan([src, os.path.join(self.work, "missing", "o.json"), "--engine", "blood"])
        self.assertEqual(rc, 1)
        self.assertIn("输出目录不存在", stderr)
        self.assertEqual(read_text(src)[:1], "{")

    def test_force_overwrites_only_the_output(self):
        src = self.write_project("p.json", {"input": "v.mp4", "end": 2})
        trace = self.write_trace("t.csv", "time_ms,x,y,click\n10,0.1,0.2,1\n")
        out = os.path.join(self.work, "out.json")
        with open(out, "w", encoding="utf-8") as handle:
            handle.write("旧内容")
        rc, _, stderr = self.run_plan([src, out, "--engine", "blood", "--trace", trace])
        self.assertEqual(rc, 1, stderr)
        self.assertEqual(read_text(out), "旧内容")
        rc, _, stderr = self.run_plan([src, out, "--engine", "rust", "--trace", trace, "--force"])
        self.assertEqual(rc, 0, stderr)
        self.assertFalse(load_json(out)["autoZoom"])
        self.assertTrue(read_text(out).endswith("\n"))

    def test_rejects_bad_trace_and_project(self):
        src = self.write_project("p.json", {"input": "v.mp4", "end": 2})
        out = os.path.join(self.work, "out.json")
        samples = [
            ("time_ms,x,y,click\n10,0.1,0.2,1\n5,0.1,0.2,1\n", "时间倒退"),
            ("time_ms,x,y,click\n1,1.1,0.2,1\n", "坐标必须在 0 到 1"),
            ("time_ms,x,y,click\n1,0.1,0.2,2\n", "只能是 0 或 1"),
            ("time_ms,x,y,click\n-1,0.1,0.2,1\n", "非负整数"),
            ("t,x,y,c\n1,0.1,0.2,1\n", "表头"),
            ("time_ms,x,y,click\n1,0.1,0.2,1,9\n", "4 列"),
        ]
        for body, needle in samples:
            trace = self.write_trace("bad.csv", body)
            rc, _, stderr = self.run_plan([src, out, "--engine", "blood", "--trace", trace, "--force"])
            self.assertEqual(rc, 1, body)
            self.assertIn(needle, stderr)
            self.assertFalse(os.path.exists(out))
        rc, _, stderr = self.run_plan([
            self.write_project("empty.json", {"input": ""}), out, "--engine", "blood", "--trace", trace,
        ])
        self.assertEqual(rc, 1)
        self.assertIn("input", stderr)
        rc, _, stderr = self.run_plan([
            self.write_project("fast.json", {"input": "v.mp4", "end": 1, "speed": 9}),
            out, "--engine", "rust", "--trace", self.write_trace("ok.csv", "time_ms,x,y,click\n1,0.1,0.2,1\n"),
        ])
        self.assertEqual(rc, 1)
        self.assertIn("speed", stderr)

    def test_bom_header_and_blank_lines(self):
        path = os.path.join(self.work, "bom.csv")
        with open(path, "w", encoding="utf-8-sig", newline="") as f:
            f.write("time_ms,x,y,click\n\n100,0.5,0.5,0\n100,0.25,0.75,1\n")
        src = self.write_project("p.json", {"input": "v.mp4", "end": 2})
        out = os.path.join(self.work, "out.json")
        rc, _, stderr = self.run_plan([src, out, "--engine", "blood", "--trace", path])
        self.assertEqual(rc, 0, stderr)
        self.assertEqual(load_json(out)["manual"][0]["x"], 0.25)

    def test_missing_library(self):
        src = self.write_project("p.json", {"input": "v.mp4", "end": 1, "trace": "t.csv"})
        self.write_trace("t.csv", "time_ms,x,y,click\n1,0.1,0.2,1\n")
        rc, _, stderr = self.run_plan([
            src, os.path.join(self.work, "o.json"), "--engine", "blood",
            "--lib", os.path.join(self.work, "no.dylib"),
        ])
        self.assertEqual(rc, 1)
        self.assertIn("找不到", stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
