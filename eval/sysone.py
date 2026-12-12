"""System One 風格的決策呼叫：狀態 + 候選選項 → 每個選項的機率。只用標準庫。

支援的 prompt 格式（fmt）：
  apus             APUS-Reflex / OpenJev-v1 的訓練格式（狀態在前）
                   https://huggingface.co/apus-ailab/APUS-Reflex-4B-GGUF 的 openjev_contracts.py
  apus_state_last  同上，但固定的任務與選項放前面、狀態放最後，可搭配 prime() 重用快取
  openjev          openjev/openjev（27B）的格式：State / Question / Options [A] ...
                   https://huggingface.co/openjev/openjev-GGUF

原版 Qwen3.5 沒有專屬格式，用 apus 格式當基準，比較才公平。
"""

import json
import math
import time
import urllib.request

LABELS = tuple("ABCDEFGHIJKLMNOP")
CHAT = "<|im_start|>user\n{prompt}<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n"
STATE_HEADER = "\n\nShared state:\n"
FORMATS = ("apus", "apus_state_last", "openjev")


def _task_json(instructions, criteria, primitive):
    task = {
        "primitive": primitive,
        "instructions": instructions,
        "criteria": [
            {"label": label, "description": c["description"]}
            for label, c in zip(LABELS, criteria)
        ],
    }
    return json.dumps(task, ensure_ascii=False, sort_keys=True)


def render_prompt(state, instructions, criteria, primitive="choice", fmt="apus"):
    if not 2 <= len(criteria) <= len(LABELS):
        raise ValueError("criteria must contain 2..16 candidates")
    letters = ", ".join(LABELS[: len(criteria)])
    if fmt == "apus":
        return (
            "Shared state:\n" + state + "\n\n"
            + _task_json(instructions, criteria, primitive)
            + f"\nReturn only the selected letter: {letters}.\nAnswer:"
        )
    if fmt == "apus_state_last":
        return (
            _task_json(instructions, criteria, primitive)
            + STATE_HEADER + state
            + f"\n\nReturn only the selected letter: {letters}.\nAnswer:"
        )
    if fmt == "openjev":
        options = "\n".join(
            f"[{label}] {c['id']}: {c['description']}" for label, c in zip(LABELS, criteria)
        )
        return (
            f"State:\n{state}\n\nQuestion: {instructions}\nOptions:\n{options}"
            "\n\nAnswer with the letter of the best option only."
        )
    raise ValueError(f"unknown fmt {fmt!r}, expected one of {FORMATS}")


def _post(url, payload, timeout=300):
    req = urllib.request.Request(
        url, json.dumps(payload).encode(), {"Content-Type": "application/json"}
    )
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return json.loads(resp.read())


def prime(url, instructions, criteria, primitive="choice", id_slot=0):
    """apus_state_last 專用：先送出固定前綴，讓 llama-server 在前綴結尾建立 context checkpoint。

    Qwen3.5 這類混合（遞迴）架構無法把快取回捲到任意位置，只能從 checkpoint 恢復，
    而 checkpoint 只建在 prompt 結尾前 4 與 4+n_ubatch 個 token 處。先送前綴，之後同一 slot
    的請求就能從前綴結尾接著算，只需處理狀態那段。
    """
    full = render_prompt("§", instructions, criteria, primitive, fmt="apus_state_last")
    prefix = CHAT.format(prompt=full).split("§")[0]
    _post(
        url.rstrip("/") + "/completion",
        {"prompt": prefix, "n_predict": 1, "cache_prompt": True, "id_slot": id_slot},
    )


def decide(url, state, instructions, criteria, primitive="choice", fmt="apus", id_slot=-1):
    """呼叫 llama-server，回傳 {choice, probabilities, complete, latency_ms, server_ms, ...}。"""
    labels = LABELS[: len(criteria)]
    prompt = CHAT.format(prompt=render_prompt(state, instructions, criteria, primitive, fmt))
    t0 = time.perf_counter()
    data = _post(
        url.rstrip("/") + "/completion",
        {
            "prompt": prompt,
            "n_predict": 1,
            "n_probs": 1024,
            "temperature": 0,
            "cache_prompt": True,
            "id_slot": id_slot,
        },
    )
    latency_ms = (time.perf_counter() - t0) * 1000
    (pos,) = data["completion_probabilities"]
    logprobs = {}
    for e in pos["top_logprobs"]:
        tok = e["token"].strip()  # " A" 與 "A" 視為同一個選項
        if tok in labels:
            logprobs[tok] = max(logprobs.get(tok, -1e9), e["logprob"])
    complete = all(l in logprobs for l in labels)
    floor = min((e["logprob"] for e in pos["top_logprobs"]), default=-50.0)
    # 不在前 1024 名的選項，用最低值近似（極小機率）
    lp = {l: logprobs.get(l, floor) for l in labels}
    peak = max(lp.values())
    w = {l: math.exp(v - peak) for l, v in lp.items()}
    total = sum(w.values())
    probs = {c["id"]: w[l] / total for l, c in zip(labels, criteria)}
    # 選項字母在整個詞表中佔的機率質量（太低代表模型想輸出別的東西）
    label_mass = sum(math.exp(v) for v in logprobs.values())
    timings = data.get("timings", {})
    return {
        "choice": max(probs, key=probs.get),
        "probabilities": probs,
        "complete": complete,
        "label_mass": label_mass,
        "raw_token": pos.get("token"),
        "latency_ms": latency_ms,
        "server_ms": timings.get("prompt_ms", 0) + timings.get("predicted_ms", 0),
        "prompt_tokens": timings.get("prompt_n"),
    }
