#!/usr/bin/env python3
"""Write a deterministic fake provider-log corpus under HOME (argv[1]) for the perf gate.

Claude: 24 project logs x 1,500 turns; Codex: 12 rollouts x 1,500 token_count events.
Each turn also carries ~1.5 KB of message text (real logs are mostly prompt/response text the
adapters must skip), so the corpus is ~140 MB. Timestamps are spread over the last 20 days.
"""
import json, os, sys, random
from datetime import datetime, timedelta, timezone

home = sys.argv[1]
rng = random.Random(7)
now = datetime.now(timezone.utc).replace(microsecond=0)
TEXT = "lorem ipsum dolor sit amet " * 56  # ~1.5 KB

def ts(i, n):
    return (now - timedelta(days=20) + timedelta(seconds=int(20 * 86400 * i / n))).strftime("%Y-%m-%dT%H:%M:%S.000Z")

claude_root = os.path.join(home, ".claude", "projects")
for p in range(24):
    d = os.path.join(claude_root, f"-w-proj{p}")
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, f"session-{p}.jsonl"), "w") as f:
        for i in range(1500):
            t = ts(i, 1500)
            f.write(json.dumps({"type": "user", "uuid": f"u{p}-{i}", "timestamp": t, "cwd": f"/w/proj{p}",
                                "message": {"role": "user", "content": TEXT}}, separators=(",", ":")) + "\n")
            f.write(json.dumps({"type": "assistant", "uuid": f"a{p}-{i}", "requestId": f"req{p}-{i}", "timestamp": t,
                                "cwd": f"/w/proj{p}",
                                "message": {"id": f"msg{p}-{i}", "model": "claude-opus-4-6",
                                            "content": [{"type": "text", "text": TEXT}],
                                            "usage": {"input_tokens": rng.randint(5, 900), "output_tokens": rng.randint(5, 900),
                                                      "cache_read_input_tokens": rng.randint(0, 20000)}}},
                               separators=(",", ":")) + "\n")

for s in range(12):
    day = now - timedelta(days=20 - s)
    d = os.path.join(home, ".codex", "sessions", day.strftime("%Y"), day.strftime("%m"), day.strftime("%d"))
    os.makedirs(d, exist_ok=True)
    inp = out = cached = 0
    with open(os.path.join(d, f"rollout-{s:04d}.jsonl"), "w") as f:
        f.write(json.dumps({"timestamp": ts(0, 1), "type": "session_meta",
                            "payload": {"id": f"sess-{s}", "cwd": f"/w/codex{s}", "cli_version": "0.99.0"}}) + "\n")
        f.write(json.dumps({"timestamp": ts(0, 1), "type": "turn_context",
                            "payload": {"cwd": f"/w/codex{s}", "model": "gpt-5-codex"}}) + "\n")
        for i in range(1500):
            t = ts(s * 1500 + i, 12 * 1500)
            f.write(json.dumps({"timestamp": t, "type": "response_item",
                                "payload": {"type": "message", "role": "assistant", "content": [{"type": "output_text", "text": TEXT}]}},
                               separators=(",", ":")) + "\n")
            di, do, dc = rng.randint(100, 9000), rng.randint(10, 900), rng.randint(0, 5000)
            inp += di; out += do; cached += dc
            usage = lambda a, b, c: {"input_tokens": a, "cached_input_tokens": c, "output_tokens": b,
                                     "reasoning_output_tokens": 0, "total_tokens": a + b}
            f.write(json.dumps({"timestamp": t, "type": "event_msg", "payload": {
                "type": "token_count",
                "info": {"total_token_usage": usage(inp, out, cached), "last_token_usage": usage(di, do, dc),
                         "model_context_window": 258400},
                "rate_limits": {"limit_id": "codex",
                                "primary": {"used_percent": 10.0, "window_minutes": 300, "resets_at": int(now.timestamp()) + 3600},
                                "secondary": {"used_percent": 40.0, "window_minutes": 10080, "resets_at": int(now.timestamp()) + 86400},
                                "plan_type": "plus"}}}, separators=(",", ":")) + "\n")
