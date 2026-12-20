"""R matrix, Linux and macOS. No service or models required."""
import os
from pathlib import Path
import tempfile
import unittest

from stage_evidence import stage


class EvidenceTest(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.source = Path(work.name) / "service-process"
        self.output = Path(work.name) / "artifact"
        self.temp = self.source / "frontend-kill/inherited-shared-temp/Rtmp123"
        self.temp.mkdir(parents=True)

    def test_partial_run_keeps_all_files_and_leaves_pipes_in_place(self):
        for name in ("supervisor_stdin1", "supervisor_stdout1"):
            os.mkfifo(self.temp / name)
        (self.source / "frontend.log").write_bytes(b"partial\x00")
        (self.temp / "supervisor_stdin2").touch()
        stage(self.source, self.output)
        self.assertEqual((self.output / "frontend.log").read_bytes(), b"partial\x00")
        staged = self.output / self.temp.relative_to(self.source)
        self.assertEqual(list(staged.iterdir()), [staged / "supervisor_stdin2"])
        self.assertEqual((staged / "supervisor_stdin2").read_bytes(), b"")
        self.assertTrue((self.temp / "supervisor_stdin1").is_fifo())
        self.assertTrue((self.temp / "supervisor_stdout1").is_fifo())

    def test_unexpected_pipe_fails(self):
        os.mkfifo(self.source / "supervisor_stdin1")
        with self.assertRaises(ValueError):
            stage(self.source, self.output)

    def test_never_follow_links(self):
        (self.temp / "supervisor_stdout1").symlink_to(self.source)
        with self.assertRaises(ValueError):
            stage(self.source, self.output)


if __name__ == "__main__":
    unittest.main()
