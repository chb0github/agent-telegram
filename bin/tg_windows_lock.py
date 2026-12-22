"""The flock subset used by tg, implemented with Windows stdlib locking."""

import errno
import msvcrt
import os
import time

LOCK_EX = 2
LOCK_NB = 4
LOCK_UN = 8


def flock(file, operation):
    # All callers coordinate on byte zero, including empty files. Windows
    # permits locking a byte beyond EOF; no sentinel data is necessary.
    file.flush()
    fd = file.fileno()
    position = os.lseek(fd, 0, os.SEEK_CUR)
    try:
        os.lseek(fd, 0, os.SEEK_SET)
        if operation == LOCK_UN:
            msvcrt.locking(fd, msvcrt.LK_UNLCK, 1)
            return
        if operation not in (LOCK_EX, LOCK_EX | LOCK_NB):
            raise ValueError("Unsupported flock operation")
        while True:
            try:
                msvcrt.locking(fd, msvcrt.LK_NBLCK, 1)
                return
            except OSError as exc:
                if exc.errno not in (errno.EACCES, errno.EAGAIN, errno.EDEADLK):
                    raise
                if operation & LOCK_NB:
                    raise BlockingIOError(exc.errno, "File is locked") from None
                time.sleep(0.05)
    finally:
        os.lseek(fd, position, os.SEEK_SET)
