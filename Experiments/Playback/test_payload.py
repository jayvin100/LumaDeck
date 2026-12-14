import unittest

from payload import fifo


class PayloadTests(unittest.TestCase):
    def test_regular_no_backlog(self):
        row = fifo([12500]*120, 12)
        self.assertEqual(row["maxQueueMS"], 0)
        self.assertEqual(row["gapsOver25MS"], 0)
        self.assertEqual(row["delayP95MS"], 8.333)

    def test_burst_and_threshold(self):
        self.assertEqual(fifo([12500, 25000], 12)["gapsOver25MS"], 0)
        row = fifo([12500, 37500, 12500, 12500], 12)
        self.assertEqual(row["maxQueueMS"], 8.333)
        self.assertEqual(row["gapsOver25MS"], 1)
        self.assertEqual(row["maxDelayMS"], 25)

    def test_overloaded(self):
        row = fifo([50000]*3, 12)
        self.assertEqual(row["maxQueueMS"], 33.333)
        self.assertEqual(row["maxDelayMS"], 66.667)
        self.assertEqual(row["gapsOver25MS"], 2)

    def test_invalid(self):
        for sizes, rate in [([], 12), ([0], 12), ([1], 0)]:
            with self.assertRaises(ValueError):
                fifo(sizes, rate)


if __name__ == "__main__":
    unittest.main()
