# Claude Code runs this at set moments (see the "hooks" section in ~/.claude/settings.json).
# Each session gets its own file in sessions/: line 1 is its state, line 2 is the chat's name.
# The traffic light combines the states into one colour and lists the chats by name.
#
#   hook.py prompt      I sent a message               -> working
#   hook.py tool        Claude is about to use a tool  -> working, or waiting if the tool asks me something
#   hook.py tool-done   the tool finished              -> working
#   hook.py needs-you   Claude wants my permission     -> waiting
#   hook.py stop        Claude finished its reply      -> idle, or waiting if it ended on a blocking question
#   hook.py end         the session closed             -> its file is removed
#
# The light shows: waiting = red, working or asking = yellow, idle = green.

import json
import os
import re
import sys

QUESTION_TOOLS = ["AskUserQuestion", "ExitPlanMode"]
WRAP_UP_TOOL = "mcp__ccd_turn__wrap_up"
TITLE_LINES = ('{"type":"custom-title"', '{"type":"ai-title"')  # how a title line starts in a transcript
DATE_IN_FRONT = re.compile(r"^\d{4}-\d{2}-\d{2}\s*")
LONGEST_NAME = 28

def newest_title(text):
    # The last title line in this piece of the transcript ("" if there is none)
    for line in reversed(text.splitlines()):
        if not line.startswith(TITLE_LINES):
            continue
        try:
            entry = json.loads(line)
        except ValueError:
            continue
        return entry.get("customTitle") or entry.get("aiTitle") or ""
    return ""


def chat_name(transcript_path, previous_name):
    # The chat's title, without the date in front, cut short so it fits in the list
    try:
        with open(transcript_path, "rb") as f:
            start = f.read(200_000).decode("utf-8", errors="ignore")
            f.seek(0, 2)
            size = f.tell()
            f.seek(max(0, size - 200_000))
            end = f.read().decode("utf-8", errors="ignore")
    except OSError:
        return previous_name
    title = newest_title(end) or previous_name or newest_title(start)
    title = " ".join(title.split())
    title = DATE_IN_FRONT.sub("", title)
    if len(title) > LONGEST_NAME:
        title = title[:LONGEST_NAME - 1].rstrip() + "…"
    return title


folder = os.path.expanduser("~/.claude/agent-light/sessions")
os.makedirs(folder, exist_ok=True)

moment = sys.argv[1]
event = json.load(sys.stdin)
session_id = event.get("session_id", "unknown")
session_file = os.path.join(folder, session_id)

if moment == "end":
    if os.path.exists(session_file):
        os.remove(session_file)
    sys.exit(0)

previous = ""
previous_name = ""
if os.path.exists(session_file):
    with open(session_file, encoding="utf-8") as f:
        lines = f.read().splitlines()
    if len(lines) > 0:
        previous = lines[0].strip()
    if len(lines) > 1:
        previous_name = lines[1].strip()

tool_name = event.get("tool_name", "")
tool_input = event.get("tool_input", {})

state = "working"
if moment == "tool" and tool_name in QUESTION_TOOLS:
    state = "waiting"
if moment == "tool" and tool_name == WRAP_UP_TOOL and tool_input.get("blocked"):
    state = "asking"  # the reply is about to end on a question the work is stuck on
if moment == "tool-done" and previous == "asking":
    state = "asking"
if moment == "needs-you":
    state = "waiting"
if moment == "stop" and previous == "asking":
    state = "waiting"
if moment == "stop" and previous != "asking":
    state = "idle"

name = chat_name(event.get("transcript_path", ""), previous_name)

# Write a hidden copy first, then swap it in, so the light never reads a half-written file
new_file = os.path.join(folder, "." + session_id + "." + str(os.getpid()))
with open(new_file, "w", encoding="utf-8") as f:
    f.write(state + "\n" + name + "\n")
os.replace(new_file, session_file)
