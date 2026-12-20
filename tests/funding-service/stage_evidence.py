"""Prepare the finished service test directory for actions/upload-artifact."""
from pathlib import Path
import shutil
import stat
import sys


def stage(source, destination):
    if source.is_symlink() or not source.is_dir():
        raise ValueError("Expected the service test directory")

    def skip_pipes(directory, names):
        skipped = []
        for name in names:
            path = Path(directory) / name
            mode = path.lstat().st_mode
            if stat.S_ISREG(mode) or stat.S_ISDIR(mode):
                continue
            # A killed R process can leave processx supervisor FIFOs behind.
            # Opening one to copy its contents would block on a missing writer.
            relative = path.relative_to(source)
            if (stat.S_ISFIFO(mode) and
                    relative.parent.match("*/inherited-shared-temp/Rtmp*") and
                    name.startswith(("supervisor_stdin", "supervisor_stdout"))):
                print(f"Skipping supervisor FIFO: {relative}")
                skipped.append(name)
            else:
                raise ValueError(f"Unexpected service evidence entry: {relative}")
        return skipped

    shutil.copytree(source, destination, ignore=skip_pipes)


if __name__ == "__main__":
    stage(Path(sys.argv[1]), Path(sys.argv[2]))
