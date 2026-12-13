import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from summary import sections, summarize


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
