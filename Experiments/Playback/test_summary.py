import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from summary import depth_trends, display_windows, sections, summarize


def section(n):
    counts = dict(received=n, presented=n, within25ms=n, replaced=0, cancelled=0,
                  skipped=0, failed=0, rejected=0, inputGapsOver25ms=0,
                  regularInputPairs=0, displayGapsWithRegularInput=0, adjacentBothGaps=0)
    video = dict(counts=counts, presentationIntervalMS=dict(count=n, mean=1000/60, variance=0),
                 gpuEndToDisplayMS=dict(count=n), displayGrid120Hz=dict(over26ms=0))
    return dict(live=True, build="11", settled=True, video=video, videoSeconds=n/60,
                counterSeconds=n/60, videoMbps=40, maxThermalState=0, hiddenTicks=0,
                audioGaps=0, audioDrops=0, audioRejectedFrames=0, audioPaddingFrames=0,
                audioClockJumps=0, audioArrivalGapsOver25ms=0, opusConcealments=0,
                opusDecoderMisses=0, overlappingAVPauses=0, acceptedAudioFrames=0,
                renderedAudioFrames=0, videoFECFailures=0, lost=0, audioPulls=n,
                postPullQueueFrameSum=480*n,
                receiveWork=dict(admissionWaits=0, overOneFrame=0, audioGapsHalfOccupied=0))


class SummaryTests(unittest.TestCase):
    def test_depth_fit_splits_on_discontinuities(self):
        rows = [section(3600) for _ in range(11)]
        for index, row in enumerate(rows):
            row.update(renderedAudioFrames=48000*60, postPullQueueFrameSum=(480+index*12)*3600)
        rows[5]["audioPaddingFrames"] = 1
        trends = depth_trends(rows)
        self.assertEqual(len(trends), 2)
        self.assertEqual(trends[0], dict(sections=5, queueSlopePPMAt48k=4.1667, rSquared=1.0))
        rows[4]["video"]["launch"] = {}
        self.assertEqual(len(depth_trends(rows)), 1)

    def test_display_samples_need_both_grid_and_lag(self):
        row = section(3600)
        grid = dict(one=0, two=120, three=0, four=0, fiveOrMore=0, offGrid=0)
        sample = dict(ticks=2, visible=2, fullscreen=2, active=2, key=2, transitioning=0,
                      overlay=0, badge=0, lowPower=0, hdr=2)
        slow = dict(presented=120, matched=120, grid=grid, postGPUSumMS=2400, display=sample)
        row["video"]["slices"] = [slow, slow | dict(postGPUSumMS=1200), slow | dict(matched=60),
                                   slow | dict(grid=grid | dict(two=20, offGrid=100))] + [dict(presented=0, matched=0, grid=grid)]*26 + [slow]
        result = display_windows([row])
        self.assertEqual(set(result), {"gridAlignedHighDelay", "lowDelay", "insufficient", "other"})
        self.assertTrue(all(r["windows"] == 1 and r["ticks"] == 2 for r in result.values()))
        with self.assertRaises(ValueError):
            summarize([section(3600), row | {"build": "12"}])

    def test_unsettled_tail_and_weighting(self):
        a, b = section(3600), section(60)
        b.update(settled=False, videoMbps=10, audioGaps=1, postPullQueueFrameSum=0)
        b["video"]["counts"]["within25ms"] = 0
        b["video"]["presentationIntervalMS"].update(mean=1000/60 + 3, variance=16)
        result = summarize([a, b])
        self.assertEqual(result["unsettled"], 1)
        self.assertEqual(result["audioGaps"], 1)
        self.assertEqual(result["within25msPerReceived"], round(60/61, 4))
        self.assertEqual(result["meanPostPullFrames"], round(480*60/61, 4))
        self.assertEqual(result["videoMbps"], round(2410/61, 4))
        self.assertEqual(result["intervalRMS60MS"], round(5/61**0.5, 3))

    def test_silent_section_and_wrong_build(self):
        row = section(0)
        row.update(settled=False, videoSeconds=1, counterSeconds=1)
        self.assertIsNone(summarize([row])["presentedPerReceived"])
        self.assertIsNone(summarize([row])["meanPostPullFrames"])
        with self.assertRaises(ValueError):
            summarize([row, section(1) | {"build": "10"}])

    def test_away_requests_do_not_copy_private_fields(self):
        row = section(60)
        row["build"] = "13"
        request = dict(path="wireGuard", kbps=12000, extra="omit")
        row["video"]["launch"] = dict(stream=request)
        row["video"]["slices"] = [dict(presented=0, matched=0, grid=dict(
            one=0, two=0, three=0, four=0, fiveOrMore=0, offGrid=0))] * 31
        row["receiveWork"]["receiver"] = dict.fromkeys(
            "frames matched repairs noParity expiries skippedPackets queueOver4ms assemblyMS queueMS pairs "
            "deliveryGaps gapsWithQueue4ms gapsWithFirstPacketGap targets rtts losses targetSum rttSum lossSum".split(), 0)
        for build in ("13", "14"):
            result = summarize([row | {"build": build}])
            self.assertEqual(result["streamRequests"], [dict(path="wireGuard", kbps=12000)])
            self.assertIn("receiver", result)
        request["path"] = "psn"
        self.assertEqual(summarize([row | {"build": "14"}])["streamRequests"], [dict(path="psn", kbps=12000)])
        request["path"] = "unknown"
        with self.assertRaises(ValueError):
            summarize([row])

    def test_session_sequence(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            (root / "000001.json").write_text(json.dumps(section(60)))
            self.assertEqual(summarize(sections(root))["received"], 60)
            (root / "000003.json").write_text(json.dumps(section(1)))
            with self.assertRaises(ValueError):
                summarize(sections(root))


if __name__ == "__main__":
    unittest.main()
