#!/usr/bin/env python3
"""Game-agnostic JSONL host. Game behavior lives under Modules/<game_id>/."""

import argparse
import logging
import os
import signal
import sys
import time
from pathlib import Path
from contextvars import ContextVar

BACKEND_ROOT = Path(__file__).resolve().parents[1]
# Always put the worker's own backend first, even when PYTHONPATH already
# contains it behind another checkout.
sys.path.insert(0, str(BACKEND_ROOT))

# Direct script execution needs the Backend path before importing core.
from core.operation_profile import correlation, operation, record  # noqa: E402
from core.framing import JsonLineFileSession, decode_json  # noqa: E402
from core.protocol import JsonlRequestRouter  # noqa: E402
from core.registry import available_games, create_adapter  # noqa: E402

_LOG_FORMAT = '%(levelname)s %(message)s'


_log_request = ContextVar("backend_log_request", default=None)


class _RequestLogFormatter(logging.Formatter):
    def format(self, record):
        text = super().format(record)
        request_id = _log_request.get()
        if request_id is None:
            return text
        return "\n".join(f"MGT-REQUEST {request_id} {line}" for line in text.split("\n"))


class _BackendLoggingSession:
    """Forward backend diagnostics through stderr; Host owns persistence/retention."""

    def __init__(self):
        self.root = logging.getLogger()
        self.original_level = self.root.level
        self.handler = logging.StreamHandler(sys.stderr)
        self.handler.setLevel(logging.INFO)
        self.handler.setFormatter(_RequestLogFormatter(_LOG_FORMAT))
        self.root.addHandler(self.handler)
        if self.root.level > logging.INFO:
            self.root.setLevel(logging.INFO)

    def close(self):
        if self.handler in self.root.handlers:
            self.root.removeHandler(self.handler)
        self.handler.close()
        self.root.setLevel(self.original_level)


def parse_args(argv=None):
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument('--game', default=os.environ.get('MGT_GAME_ID'))
    return parser.parse_args(argv)


def encode_reply(router, reply):
    """Serialize one response without allowing a bad module result to kill the host."""
    try:
        return router.encode_reply(reply)
    except Exception:
        logging.exception('Backend reply serialization failed')
        fallback = router.core_error_reply(
            None,
            'protocol_error',
            'backend reply could not be serialized as strict JSON',
        )
        return router.encode_reply(fallback)


def process_line(router, line):
    """One ordinary JSONL record, shared by the server and offline probes."""
    started = time.perf_counter()
    request = decode_json(line)
    decode = time.perf_counter() - started
    return _process_request(router, request, decode, len(line.encode('utf-8')) if isinstance(line, str) else len(line))


def _process_request(router, request, decode_seconds, request_bytes):
    identity = request.get('id') if isinstance(request, dict) else None
    command = request.get('command', '') if isinstance(request, dict) else ''
    token = _log_request.set(
        identity
        if isinstance(identity, str)
        and identity.isascii()
        and len(identity) == 36
        and identity.replace("-", "").isalnum()
        else None
    )
    try:
        with operation(identity, command):
            if correlation() is not None:
                record('backend.request_decode', decode_seconds, request_bytes=request_bytes)
            encoded = router.handle_encoded(request)
            if correlation() is not None:
                record('backend.reply_ready', 0.0, reply_bytes=len(encoded.encode('utf-8')) + 1)
            return encoded
    finally:
        _log_request.reset(token)


def main(argv=None):
    args = parse_args(argv)
    if args.game:
        game_id = args.game
    else:
        games = available_games()
        if len(games) == 1:
            game_id = games[0]['id']
        elif not games:
            raise RuntimeError('没有安装任何游戏模块。')
        else:
            raise RuntimeError('检测到多个游戏模块；必须使用 --game 明确选择。')

    logging_session = _BackendLoggingSession()
    router = None
    framing = None
    try:
        framing = JsonLineFileSession.from_environment()
        try:
            adapter = create_adapter(game_id)
        except Exception:
            logging.exception('Backend adapter initialization failed game=%s', game_id)
            raise

        router = JsonlRequestRouter(adapter)

        def interrupt(signum, frame):
            raise KeyboardInterrupt()

        signal.signal(signal.SIGTERM, interrupt)
        signal.signal(signal.SIGINT, interrupt)
        try:
            input_stream = getattr(sys.stdin, 'buffer', sys.stdin)
            inline_bytes = framing.inline_bytes if framing is not None else 65536
            while True:
                line = input_stream.readline(inline_bytes + 1)
                if not line:
                    break
                line_bytes = 0
                request_id = None
                try:
                    line_bytes = len(line.encode('utf-8')) if isinstance(line, str) else len(line)
                    if line_bytes > inline_bytes:
                        raise ValueError('请求过长。')
                    started = time.perf_counter()
                    request = framing.decode(line) if framing is not None else decode_json(line)
                    request_id = request.get('id') if isinstance(request, dict) else None
                    encoded = _process_request(router, request, time.perf_counter() - started, line_bytes)
                except Exception as error:
                    request_id = getattr(error, 'request_id', request_id)
                    reply = router.core_error_reply(request_id, 'invalid_request', str(error))
                    encoded = encode_reply(router, reply)
                if framing is not None:
                    encoded = framing.encode(encoded, request_id)
                print(encoded, flush=True)
                if line_bytes > inline_bytes:
                    # Stay in sync with the next JSONL record without holding
                    # the rest of this untrusted line in memory.
                    while line and line[-1:] not in ('\n', b'\n'):
                        line = input_stream.readline(inline_bytes + 1)
        except KeyboardInterrupt:
            pass
    finally:
        if router is not None:
            try:
                router.close()
            except Exception:
                logging.exception('Backend close failed')
        if framing is not None:
            framing.close(remove_if_orphaned=True)
        logging_session.close()


if __name__ == '__main__':
    main()
