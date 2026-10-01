#!/usr/bin/env python3
"""Summarize the agent's most recent turn from a Claude Code transcript.

Prints TSV: detail<TAB>chip|chip|chip
The turn is everything after the last real user prompt (tool results are
user-role too, so those don't count as a boundary).
"""
import json, sys, collections, os

def load(path, limit=600):
    rows = []
    with open(path, "r", errors="replace") as handle:
        for line in handle.readlines()[-limit:]:
            try:
                rows.append(json.loads(line))
            except ValueError:
                continue
    return rows

def is_user_prompt(row):
    if row.get("type") != "user":
        return False
    content = row.get("message", {}).get("content")
    if isinstance(content, str):
        return True
    if isinstance(content, list):
        return not any(b.get("type") == "tool_result" for b in content if isinstance(b, dict))
    return False

def main():
    path = sys.argv[1]
    if not os.path.exists(path):
        print("\t"); return
    rows = load(path)
    start = 0
    for index in range(len(rows) - 1, -1, -1):
        if is_user_prompt(rows[index]):
            start = index + 1
            break
    turn = rows[start:]

    texts, tools, files = [], collections.Counter(), set()
    for row in turn:
        if row.get("type") != "assistant":
            continue
        for block in row.get("message", {}).get("content", []) or []:
            if not isinstance(block, dict):
                continue
            if block.get("type") == "text" and block.get("text", "").strip():
                texts.append(block["text"].strip())
            elif block.get("type") == "tool_use":
                tools[block.get("name", "?")] += 1
                target = (block.get("input") or {}).get("file_path")
                if target:
                    files.add(os.path.basename(target))

    detail = " ".join(texts[-1].split()) if texts else "finished responding"
    detail = detail[:240]

    chips = []
    total = sum(tools.values())
    if total:
        top = tools.most_common(1)[0][0]
        chips.append(f"{total} tools · {top.lower()}" if total > 1 else f"1 {top.lower()}")
    if files:
        # One chip, one line: a single filename reads better than a truncated list.
        chips.append(sorted(files)[0] if len(files) == 1 else f"{len(files)} files")
    print(detail + "\t" + "|".join(chips))

main()
