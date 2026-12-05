#!/usr/bin/python3 -I
import json
import re
import shlex
import sys

# A permission glob cannot stop a second URL after the allowed one, so any upload from disk asks.
UPLOAD = re.compile(r"-[a-zA-Z]*[TK][a-zA-Z]*|--(upload-file|config)(=.*)?|@.*|[^=\s]*=[@<].*")


def segments(command):
    lexer = shlex.shlex(command, posix=True, punctuation_chars=";|&()`\n")
    lexer.whitespace_split = True
    segment = []
    for token in [*lexer, ";"]:
        if token and not token.strip(";|&()`\n"):
            yield segment
            segment = []
        else:
            segment.append(token)


def uploads(words):
    words = words[1:] if words[:1] == ["rtk"] else words
    if not words or words[0].rsplit("/", 1)[-1] != "curl":
        return False
    for option, value in zip(words, words[1:] + [""]):
        if UPLOAD.fullmatch(option):
            return True
        if option == "--data-urlencode" and "@" in value.split("=", 1)[0]:
            return True
    return False


command = json.load(sys.stdin)["tool_input"]["command"]
if "curl" in command:
    try:
        ask = any(uploads(words) for words in segments(command))
    except ValueError:
        ask = True
    if ask:
        decision = {"permissionDecision": "ask", "permissionDecisionReason": "curl would send a local file"}
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", **decision}}))
