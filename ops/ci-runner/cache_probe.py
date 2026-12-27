#!/usr/bin/env python3
"""Does the remote cache take writes? Stores a new small blob and reads it back.

Usage: cache_probe.py HOST:PORT. Exit 0: yes. Exit 1: no, with the reason on stderr.
Speaks the Remote Execution API's BatchUpdateBlobs and BatchReadBlobs (gRPC without TLS) through curl, so the host
needs no gRPC library. The instance name is the one of cache/server.json5.
"""

import hashlib
import os
import subprocess
import sys
import tempfile

INSTANCE = b"aird"
SERVICE = "build.bazel.remote.execution.v2.ContentAddressableStorage"
LIMIT_S = "20"


def varint(value):
    out = bytearray()
    while value > 0x7F:
        out.append(value & 0x7F | 0x80)
        value >>= 7
    out.append(value)
    return bytes(out)


def field(number, value):
    """A length-delimited protobuf field."""
    return varint(number << 3 | 2) + varint(len(value)) + value


def fields(message):
    """The fields of a protobuf message as {number: [values]}; only the two wire types these replies use."""
    out, at = {}, 0

    def read():
        nonlocal at
        value, shift = 0, 0
        while True:
            byte = message[at]
            at += 1
            value |= (byte & 0x7F) << shift
            shift += 7
            if not byte & 0x80:
                return value

    while at < len(message):
        key = read()
        value = read()
        if key & 7 == 2:
            value, at = message[at : at + value], at + value
        elif key & 7 != 0:
            raise ValueError("unexpected wire type")
        out.setdefault(key >> 3, []).append(value)
    return out


def call(endpoint, method, message):
    with tempfile.TemporaryDirectory() as tmp:
        headers, body = os.path.join(tmp, "headers"), os.path.join(tmp, "body")
        done = subprocess.run(
            ["curl", "-sS", "--http2-prior-knowledge", "--noproxy", "*", "--max-time", LIMIT_S,
             "-H", "content-type: application/grpc", "-H", "te: trailers", "--data-binary", "@-",
             "-D", headers, "-o", body, f"http://{endpoint}/{SERVICE}/{method}"],
            input=b"\0" + len(message).to_bytes(4, "big") + message,
            capture_output=True,
        )
        if done.returncode != 0:
            raise ValueError(done.stderr.decode(errors="replace").strip() or f"curl exit {done.returncode}")
        with open(headers, encoding="latin-1") as f:
            seen = dict(line.strip().split(": ", 1) for line in f if ": " in line)
        if seen.get("grpc-status") != "0":
            raise ValueError(f"{method}: grpc-status {seen.get('grpc-status')} {seen.get('grpc-message', '')}".rstrip())
        with open(body, "rb") as f:
            return f.read()[5:]


def blob_status(reply, status_field):
    """The one per-blob answer of a batch reply; raises unless its status is OK."""
    answers = fields(reply).get(1, [])
    if len(answers) != 1:
        raise ValueError("the reply names no blob")
    answer = fields(answers[0])
    code = fields(answer.get(status_field, [b""])[0]).get(1, [0])[0]
    if code != 0:
        raise ValueError(f"the server refused the blob (status {code})")
    return answer


def probe(endpoint):
    data = b"aird cache probe " + os.urandom(32).hex().encode()
    digest = field(1, hashlib.sha256(data).hexdigest().encode()) + varint(2 << 3) + varint(len(data))
    write = field(1, INSTANCE) + field(2, field(1, digest) + field(2, data))
    blob_status(call(endpoint, "BatchUpdateBlobs", write), 2)
    read = field(1, INSTANCE) + field(2, digest)
    if blob_status(call(endpoint, "BatchReadBlobs", read), 3).get(2, [b""])[0] != data:
        raise ValueError("the blob read back is not the blob written")


def main(argv):
    if len(argv) != 2:
        print("usage: cache_probe.py HOST:PORT", file=sys.stderr)
        return 2
    try:
        probe(argv[1])
    except (OSError, ValueError, IndexError) as error:
        print(f"cache_probe.py: {argv[1]}: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
