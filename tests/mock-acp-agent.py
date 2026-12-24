#!/usr/bin/env python3
"""A fake ACP agent for the ai-repl integration tests.

Speaks newline-delimited JSON-RPC over stdio, using only the standard library.
It never touches the network and echoes every prompt back.

A prompt containing SLOW keeps the turn open until the client sends
session/cancel, the --release file appears, or --slow-seconds pass.

Every message received is appended to the --log file (default: $MOCK_ACP_LOG)
as one JSON object per line: {"agent", "pid", "cwd", "message"}.  A line whose
"message" is {"method": "$start"} records that the process started.

Models and modes are advertised as config options, or, with --legacy, through
the older models/modes fields and session/set_model and session/set_mode.
"""

import argparse
import json
import os
import sys
import threading
import time

MODELS = [("mock-small", "Mock Small"), ("mock-large", "Mock Large")]
MODES = [("ask", "Ask First"), ("auto", "Auto Accept")]


class RpcError(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


class Agent:
    def __init__(self, options):
        self.options = options
        self.write_lock = threading.Lock()
        self.sessions = {}
        self.session_count = 0

    # Wire

    def log(self, message):
        if not self.options.log:
            return
        entry = {
            "agent": self.options.name,
            "pid": os.getpid(),
            "cwd": os.getcwd(),
            "message": message,
        }
        line = (json.dumps(entry) + "\n").encode()
        # One O_APPEND write per line, so agents sharing a log never interleave.
        fd = os.open(self.options.log, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
        try:
            os.write(fd, line)
        finally:
            os.close(fd)

    def send(self, message):
        with self.write_lock:
            sys.stdout.write(json.dumps({"jsonrpc": "2.0", **message}) + "\n")
            sys.stdout.flush()

    def update(self, session_id, update):
        self.send(
            {
                "method": "session/update",
                "params": {"sessionId": session_id, "update": update},
            }
        )

    def run(self):
        self.log({"method": "$start"})
        for line in sys.stdin:
            if not line.strip():
                continue
            message = json.loads(line)
            self.log(message)
            if "method" in message:
                self.dispatch(message)

    def dispatch(self, message):
        method, params = message["method"], message.get("params") or {}
        if "id" not in message:
            if method == "session/cancel":
                self.session(params)["cancel"].set()
            return
        if method == "session/prompt":
            # Prompts run beside the reader, so a cancel can still arrive.
            threading.Thread(
                target=self.respond, args=(message["id"], self.prompt, params), daemon=True
            ).start()
            return
        handlers = {
            "initialize": self.initialize,
            "session/new": self.session_new,
            "session/list": self.session_list,
            "session/load": self.session_load,
            "session/resume": self.session_load,
            "session/set_config_option": self.set_config_option,
            "session/set_model": self.set_model,
            "session/set_mode": self.set_mode,
        }
        self.respond(message["id"], handlers.get(method, self.unsupported), params)

    def respond(self, request_id, handler, params):
        try:
            self.send({"id": request_id, "result": handler(params)})
        except RpcError as error:
            self.send(
                {"id": request_id, "error": {"code": error.code, "message": str(error)}}
            )

    def unsupported(self, _params):
        raise RpcError(-32601, "Method not found")

    # Sessions

    def session(self, params):
        try:
            return self.sessions[params.get("sessionId")]
        except KeyError:
            raise RpcError(-32602, "Unknown session") from None

    def add_session(self, session_id):
        self.sessions[session_id] = {
            "model": MODELS[0][0],
            "mode": MODES[0][0],
            "cancel": threading.Event(),
        }
        return self.describe(self.sessions[session_id])

    def describe(self, session):
        if self.options.legacy:
            return {
                "models": {
                    "currentModelId": session["model"],
                    "availableModels": [{"modelId": i, "name": n} for i, n in MODELS],
                },
                "modes": {
                    "currentModeId": session["mode"],
                    "availableModes": [{"id": i, "name": n} for i, n in MODES],
                },
            }
        return {
            "configOptions": [
                {
                    "id": key,
                    "name": key.capitalize(),
                    "category": key,
                    "type": "select",
                    "currentValue": session[key],
                    "options": [{"value": i, "name": n} for i, n in choices],
                }
                for key, choices in (("model", MODELS), ("mode", MODES))
            ]
        }

    def initialize(self, _params):
        time.sleep(self.options.startup_seconds)
        if self.options.exit_startup:
            os._exit(3)
        if self.options.fail_startup:
            raise RpcError(-32000, "Not logged in")
        return {
            "protocolVersion": 1,
            "agentCapabilities": {
                "loadSession": True,
                "promptCapabilities": {"image": False, "embeddedContext": False},
                "sessionCapabilities": {"list": {}, "resume": {}},
            },
            "authMethods": [],
        }

    def session_new(self, _params):
        self.session_count += 1
        session_id = f"{self.options.name}-{os.getpid()}-{self.session_count}"
        return {"sessionId": session_id, **self.add_session(session_id)}

    def session_list(self, params):
        return {
            "sessions": [
                {
                    "sessionId": "past-session",
                    "cwd": params.get("cwd"),
                    "title": "Past mock session",
                    "updatedAt": "2026-01-01T00:00:00Z",
                }
            ]
        }

    def session_load(self, params):
        return self.add_session(params["sessionId"])

    # Settings

    def set_config_option(self, params):
        session = self.session(params)
        choices = {"model": MODELS, "mode": MODES}.get(params.get("configId"), [])
        self.choose(session, params.get("configId"), params.get("value"), choices)
        return self.describe(session)

    def set_model(self, params):
        self.choose(self.session(params), "model", params.get("modelId"), MODELS)
        return {}

    def set_mode(self, params):
        self.choose(self.session(params), "mode", params.get("modeId"), MODES)
        return {}

    def choose(self, session, key, value, choices):
        if value not in [choice for choice, _ in choices]:
            raise RpcError(-32602, f"Unknown {key}: {value}")
        session[key] = value

    # Prompts

    def prompt(self, params):
        session = self.session(params)
        session["cancel"].clear()
        text = "".join(
            block.get("text", "") for block in params["prompt"] if block["type"] == "text"
        )
        self.update(
            params["sessionId"],
            {
                "sessionUpdate": "agent_message_chunk",
                "content": {"type": "text", "text": f"ECHO: {text}"},
            },
        )
        if "SLOW" in text and self.wait(session["cancel"]):
            return {"stopReason": "cancelled"}
        return {"stopReason": "end_turn"}

    def wait(self, cancel):
        """Stay busy; return True when cancelled."""
        deadline = time.monotonic() + self.options.slow_seconds
        while time.monotonic() < deadline:
            if cancel.wait(0.02):
                return True
            if self.options.release and os.path.exists(self.options.release):
                return False
        return False


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--name", default="mock")
    parser.add_argument("--log", default=os.environ.get("MOCK_ACP_LOG"))
    parser.add_argument("--fail-startup", action="store_true")
    parser.add_argument("--exit-startup", action="store_true")
    parser.add_argument("--legacy", action="store_true")
    parser.add_argument("--slow-seconds", type=float, default=2.0)
    parser.add_argument("--startup-seconds", type=float, default=0.0)
    parser.add_argument("--release", help="file whose existence ends SLOW prompts")
    Agent(parser.parse_args()).run()


if __name__ == "__main__":
    main()
