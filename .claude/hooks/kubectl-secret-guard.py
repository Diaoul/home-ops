#!/usr/bin/python3 -I
import json
import re
import shlex
import sys
from urllib.parse import unquote

KEYS = "go-template={{range $k, $_ := .data}}{{println $k}}{{end}}"
# No annotations: last-applied-configuration holds the values.
PATH = r"\.(type|metadata\.(name|namespace|uid|creationTimestamp|labels|ownerReferences|finalizers))[\w.\[\]*/\\-]*"
SAFE_OUTPUT = re.compile(rf"name|wide|custom-columns=[\w-]+:{PATH}(,[\w-]+:{PATH})*|{re.escape(KEYS)}")
SECRET = re.compile(r"(^|[,=/{])secrets?([./,{}]|$)|^api-resources$", re.IGNORECASE)
IGNORED = {"awk", "git", "grep", "rg"}

REASON = f"""This could print Secret values. Allowed, in a command of its own:
kubectl get secret [NAME] -n NS [-o name|wide]
kubectl get secret NAME -n NS -o custom-columns=TYPE:.type,OWNER:.metadata.ownerReferences[*].name
kubectl get secret NAME -n NS -o '{KEYS}' (key names)"""


def tokens(command):
    command = re.sub(r"\\\n|\d*[<>]&[\d-]|&>", " ", command)
    lexer = shlex.shlex(command, posix=True, punctuation_chars=";|&()`\n")
    lexer.whitespace = " \t\r"
    lexer.whitespace_split = True
    lexer.commenters = ""
    segment = []
    for token in [*lexer, ";"]:
        if token and not token.strip(";|&()`\n"):
            if segment and segment[0] not in IGNORED:
                for word in segment:
                    if re.search(r"\s", word) and re.search("kubectl|view-secret", word):
                        yield from tokens(word)
                    else:
                        yield word
            segment = []
        else:
            segment.append(token)


def decoded(word):
    # The apiserver decodes %-escapes, so `--raw .../%73ecrets` reads Secrets.
    while (plain := unquote(word)) != word:
        word = plain
    return word


def reveals(words):
    words = [decoded(w) for w in words]
    if "view-secret" in words:
        return True
    if not any(w.rsplit("/", 1)[-1] == "kubectl" for w in words) or not any(map(SECRET.search, words)):
        return False
    for i, word in enumerate(words):
        if word == "describe" or re.match(r"--(raw|template|v)\b|-v", word):
            return True
        if output := re.fullmatch(r"(?:-[AwR]*o|--output(?==|$))=?(.*)", word, re.DOTALL):
            value = output[1] or "".join(words[i + 1 : i + 2])
            if not SAFE_OUTPUT.fullmatch(value):
                return True
    return False


command = json.load(sys.stdin)["tool_input"]["command"]
if "kubectl" in command or "view-secret" in command:
    try:
        words = list(tokens(command))
        deny = reveals(words)
    except ValueError:
        words = []
        deny = re.search("secret", decoded(command), re.IGNORECASE)
    if deny:
        decision = {"permissionDecision": "deny", "permissionDecisionReason": REASON}
    elif any(re.match(r"--raw\b", w) for w in words):
        decision = {"permissionDecision": "ask", "permissionDecisionReason": "kubectl --raw reaches any API path"}
    else:
        sys.exit()
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", **decision}}))
