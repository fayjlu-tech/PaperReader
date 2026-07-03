import httpx

from . import config


def _extract_text(data: dict) -> str:
    text = ""
    for item in data.get("output", []):
        for c in item.get("content", []):
            text += c.get("text", "")
    return text.strip()


def _call_responses(content: list[dict]) -> str:
    resp = httpx.post(
        f"{config.RELAY_BASE_URL}/v1/responses",
        headers={
            "Authorization": f"Bearer {config.RELAY_API_KEY}",
            "Content-Type": "application/json",
        },
        json={
            "model": config.RELAY_MODEL,
            "input": [{"role": "user", "content": content}],
        },
        timeout=120,
    )
    resp.raise_for_status()
    return _extract_text(resp.json())


def summarize(text: str) -> str:
    prompt = f"请用中文简要总结这段学术文本的核心内容，3-5句话：\n\n{text}"
    return _call_responses([{"type": "input_text", "text": prompt}])


def translate(text: str, target_language: str = "中文") -> str:
    prompt = f"请把下面这段学术文本翻译成{target_language}，保持专业术语准确：\n\n{text}"
    return _call_responses([{"type": "input_text", "text": prompt}])


def ask(question: str, context: str) -> str:
    prompt = (
        f"基于下面这段论文内容回答问题。如果内容里没有足够信息回答，请明确说明。\n\n"
        f"论文内容：\n{context}\n\n问题：{question}"
    )
    return _call_responses([{"type": "input_text", "text": prompt}])
