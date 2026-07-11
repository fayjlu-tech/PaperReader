"""
LLM relay — dispatches all AI calls through MultiKeyRelay.
Token estimation is approximate; if the upstream relay returns usage in its
response, those real counts are preferred.
"""

from __future__ import annotations

from . import api_keys, config


def _extract_text(data: dict) -> str:
    """Extract plain text from a /v1/responses response."""
    text = ""
    for item in data.get("output", []):
        for c in item.get("content", []):
            text += c.get("text", "")
    return text.strip()


def _extract_chat_text(data: dict) -> str:
    """Extract text from a standard /v1/chat/completions response."""
    choices = data.get("choices", [])
    if choices:
        return choices[0].get("message", {}).get("content", "")
    return ""


def _extract_anthropic_text(data: dict) -> str:
    """Extract text from an Anthropic /v1/messages response."""
    content = data.get("content", [])
    if content and isinstance(content, list):
        for block in content:
            if block.get("type") == "text":
                return block.get("text", "")
    return ""


def _estimate_tokens(text: str) -> int:
    """Rough estimate: ~4 chars per token for Chinese, ~0.75 for English."""
    chinese = sum(1 for c in text if ord(c) > 0x4E00)
    english = len(text) - chinese
    return int(chinese * 0.25 + english * 1.3)


def _call(messages: list[dict], operation: str) -> tuple[str, int, int]:
    """
    Dispatch to the active MultiKeyRelay.
    Returns (text, input_tokens, output_tokens).
    Tokens are estimated if not returned by the provider.
    """
    relay = api_keys.get_relay()
    resp = relay.call(messages, operation)

    # Detect provider style from response shape
    if "output" in resp:
        text = _extract_text(resp)
        usage = resp.get("usage", {})
        # miaomiaocode may return usage in a non-standard field
        inp = usage.get("input_tokens") or usage.get("inputTokenCount") or 0
        out = usage.get("output_tokens") or usage.get("outputTokenCount") or 0
        if not inp:
            inp = _estimate_tokens(str(messages))
        if not out:
            out = _estimate_tokens(text)
        return text, inp, out
    elif "choices" in resp:
        text = _extract_chat_text(resp)
        usage = resp.get("usage", {})
        inp = usage.get("prompt_tokens", 0) or _estimate_tokens(str(messages))
        out = usage.get("completion_tokens", 0) or _estimate_tokens(text)
        return text, inp, out
    elif "content" in resp:
        text = _extract_anthropic_text(resp)
        usage = resp.get("usage", {})
        inp = usage.get("input_tokens", 0) or _estimate_tokens(str(messages))
        out = usage.get("output_tokens", 0) or _estimate_tokens(text)
        return text, inp, out
    else:
        # Fallback: serialise whatever we got
        import json
        text = json.dumps(resp, ensure_ascii=False)[:500]
        return text, _estimate_tokens(str(messages)), _estimate_tokens(text)


def summarize(text: str) -> tuple[str, int, int]:
    prompt = [{"type": "input_text", "text": f"请用中文简要总结这段学术文本的核心内容，3-5句话：\n\n{text}"}]
    result, inp, out = _call(prompt, "summarize")
    return result, inp, out


def translate(text: str, target_language: str = "中文") -> tuple[str, int, int]:
    prompt = [{"type": "input_text", "text": f"请把下面这段学术文本翻译成{target_language}，保持专业术语准确：\n\n{text}"}]
    result, inp, out = _call(prompt, "translate")
    return result, inp, out


def ask(question: str, context: str) -> tuple[str, int, int]:
    prompt = [{"type": "input_text", "text": (
        f"基于下面这段论文内容回答问题。如果内容里没有足够信息回答，请明确说明。\n\n"
        f"论文内容：\n{context}\n\n问题：{question}"
    )}]
    result, inp, out = _call(prompt, "ask")
    return result, inp, out


def interpret_image(image_base64: str, mime_type: str = "image/jpeg") -> tuple[str, int, int]:
    """Interpret a cropped chart/figure/table image from a paper page."""
    prompt = [
        {"type": "input_text", "text": (
            "这是一张学术论文中的图表（图/表格）截图。请用中文简要解读："
            "1) 这张图表展示的是什么内容或数据；2) 关键发现或趋势；3) 对理解论文的意义。"
        )},
        {"type": "input_image", "image_url": f"data:{mime_type};base64,{image_base64}"},
    ]
    result, inp, out = _call(prompt, "interpret_image")
    return result, inp, out
