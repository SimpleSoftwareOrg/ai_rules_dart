"""The worker protocol's client."""
import os, subprocess, threading, time
from pathlib import Path

def proc_rss_mb(pid: int) -> float:
    try:
        for line in Path(f'/proc/{pid}/status').read_text().splitlines():
            if line.startswith('VmRSS:'):
                return int(line.split()[1]) / 1024.0
    except OSError:
        return -1.0
    return -1.0


def varint(n: int) -> bytes:
    out = bytearray()
    while True:
        b = n & 0x7F
        n >>= 7
        if n:
            out.append(b | 0x80)
        else:
            out.append(b)
            break
    return bytes(out)


def field_bytes(num: int, data: bytes) -> bytes:
    return varint((num << 3) | 2) + varint(len(data)) + data


def encode_request(args: list[str], inputs: list[tuple[str, bytes]]) -> bytes:
    msg = bytearray()
    for a in args:
        msg += field_bytes(1, a.encode('utf-8'))
    for path, digest in inputs:
        inp = field_bytes(1, path.encode('utf-8')) + field_bytes(2, digest)
        msg += field_bytes(2, inp)
    return varint(len(msg)) + bytes(msg)


def read_varint(stream) -> int | None:
    shift = 0
    val = 0
    while True:
        b = stream.read(1)
        if not b:
            return None
        byte = b[0]
        val |= (byte & 0x7F) << shift
        if not (byte & 0x80):
            return val
        shift += 7


def decode_response(data: bytes) -> tuple[int, str]:
    i = 0
    n = len(data)
    exit_code = 0
    output = b''
    while i < n:
        key = 0
        shift = 0
        while True:
            b = data[i]
            i += 1
            key |= (b & 0x7F) << shift
            if not (b & 0x80):
                break
            shift += 7
        field_no = key >> 3
        wire = key & 7
        if wire == 0:
            val = 0
            shift = 0
            while True:
                b = data[i]
                i += 1
                val |= (b & 0x7F) << shift
                if not (b & 0x80):
                    break
                shift += 7
            if field_no == 1:
                exit_code = val
        elif wire == 2:
            length = 0
            shift = 0
            while True:
                b = data[i]
                i += 1
                length |= (b & 0x7F) << shift
                if not (b & 0x80):
                    break
                shift += 7
            val = data[i : i + length]
            i += length
            if field_no == 2:
                output = val
        else:
            break
    return exit_code, output.decode('utf-8', 'replace')


class WorkerClient:
    def __init__(self, cmd: list[str], cwd: str = '.'):
        self.cmd = cmd
        self.cwd = cwd
        self.proc = subprocess.Popen(
            cmd,
            cwd=cwd,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            bufsize=0,
        )
        self._stderr_lock = threading.Lock()
        self._stderr_chunks: list[bytes] = []
        self._stderr_thread = threading.Thread(target=self._reader_loop, daemon=True)
        self._stderr_thread.start()

    def _reader_loop(self):
        fd = self.proc.stderr.fileno()
        while True:
            try:
                data = os.read(fd, 65536)
                if not data:
                    break
                with self._stderr_lock:
                    self._stderr_chunks.append(data)
            except OSError:
                break

    def _drain_stderr(self) -> str:
        with self._stderr_lock:
            if not self._stderr_chunks:
                return ''
            data = b''.join(self._stderr_chunks)
            self._stderr_chunks.clear()
        return data.decode('utf-8', 'replace')

    def send(
        self, args: list[str], inputs: list[tuple[str, bytes]], wait_timing: bool = True
    ) -> tuple[int, str, str, float, float]:
        t0 = time.monotonic()
        self.proc.stdin.write(encode_request(args, inputs))
        self.proc.stdin.flush()
        n = read_varint(self.proc.stdout)
        if n is None:
            time.sleep(0.05)
            err = self._drain_stderr()
            raise RuntimeError(f'worker closed stdout unexpectedly; stderr:\n{err}')
        resp = b''
        while len(resp) < n:
            chunk = self.proc.stdout.read(n - len(resp))
            if not chunk:
                break
            resp += chunk
        dt_ms = (time.monotonic() - t0) * 1000.0
        code, output = decode_response(resp)
        err = ''
        if wait_timing:
            for _ in range(40):
                err += self._drain_stderr()
                if 'timing ' in err:
                    time.sleep(0.005)
                    err += self._drain_stderr()
                    break
                time.sleep(0.002)
        else:
            time.sleep(0.002)
            err = self._drain_stderr()
        rss = proc_rss_mb(self.proc.pid)
        return code, output, err, dt_ms, rss

    def close(self) -> str:
        try:
            self.proc.stdin.close()
        except OSError:
            pass
        self.proc.wait(timeout=30)
        self._stderr_thread.join(timeout=2)
        return self._drain_stderr()

