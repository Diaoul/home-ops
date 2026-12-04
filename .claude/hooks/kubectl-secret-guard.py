#!/usr/bin/python3 -I
import json
import re
import shlex
import sys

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


def reveals(words):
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
        deny = reveals(list(tokens(command)))
    except ValueError:
        deny = re.search("secret", command, re.IGNORECASE)
    if deny:
        decision = {"permissionDecision": "deny", "permissionDecisionReason": REASON}
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "PreToolUse", **decision}}))
