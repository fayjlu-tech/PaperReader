#!/usr/bin/env python3
"""
App Store Connect API - 填写 PaperReader 元数据

使用前请设置环境变量:
- APP_STORE_CONNECT_ISSUER_ID: 您的 Issuer ID
- APP_STORE_CONNECT_KEY_ID: 密钥 ID (从文件名获取: FMLL5LJ4LQ)
- APP_STORE_CONNECT_PRIVATE_KEY_PATH: .p8 私钥文件路径

或者直接在代码中填写这些值。
"""

import os
import jwt
import requests
import datetime
from pathlib import Path

# ============ 配置区域 ============
# 请填写您的 Issuer ID (从 App Store Connect 获取)
ISSUER_ID = "d29b324c-c57c-486f-9c8a-fa915f1d86c8"
KEY_ID = "FMLL5LJ4LQ"  # 从私钥文件名获取
PRIVATE_KEY_PATH = "/Users/heo/Desktop/APP开发/AuthKey_FMLL5LJ4LQ.p8"

# 您的 App Bundle ID
BUNDLE_ID = "com.heo.PaperReader"

# API 基础地址
BASE_URL = "https://api.appstoreconnect.apple.com/v1"
# ============ 配置区域结束 ============


def create_jwt_token():
    """创建 JWT token 用于 App Store Connect API 认证"""
    with open(PRIVATE_KEY_PATH, 'r') as f:
        private_key = f.read()

    now = datetime.datetime.utcnow()
    payload = {
        "iss": ISSUER_ID,
        "iat": now,
        "exp": now + datetime.timedelta(minutes=20),
        "aud": "appstoreconnect-v1"
    }
    headers = {
        "kid": KEY_ID,
        "alg": "ES256"
    }

    token = jwt.encode(payload, private_key, algorithm="ES256", headers=headers)
    return token


def api_headers():
    """获取 API 请求头"""
    token = create_jwt_token()
    return {
        "Authorization": f"Bearer {token}",
        "Content-Type": "application/json",
        "Accept": "application/json"
    }


def get_app_info():
    """获取 App 信息"""
    url = f"{BASE_URL}/apps?filter[bundleId]={BUNDLE_ID}"
    response = requests.get(url, headers=api_headers())
    if response.status_code == 200:
        data = response.json()
        if data['data']:
            return data['data'][0]
    print(f"获取 App 信息失败: {response.status_code}")
    print(response.text)
    return None


def update_app_localization(app_id: str, locale: str, data: dict):
    """
    更新 App 当地化元数据

    data 包含:
    - name: App 名称
    - subtitle: 副标题
    - description: App 描述
    - keywords: 关键词 (逗号分隔)
    - promotionalText: 宣传文本
    - privacyPolicyUrl: 隐私政策 URL
    """
    # 先获取现有元数据 ID
    url = f"{BASE_URL}/appLocalizations"
    params = {
        "filter[app][id]": app_id,
        "filter[locale]": locale
    }
    response = requests.get(url, headers=api_headers(), params=params)

    existing_id = None
    if response.status_code == 200:
        data_list = response.json()['data']
        if data_list:
            existing_id = data_list[0]['id']

    # 构建请求体
    attributes = {
        "locale": locale,
        "name": data.get("name"),
        "subtitle": data.get("subtitle"),
        "description": data.get("description"),
        "keywords": data.get("keywords"),
        "promotionalText": data.get("promotionalText"),
        "privacyPolicyUrl": data.get("privacyPolicyUrl"),
    }
    # 移除 None 值
    attributes = {k: v for k, v in attributes.items() if v is not None}

    if existing_id:
        # 更新现有
        url = f"{BASE_URL}/appLocalizations/{existing_id}"
        method = "PATCH"
        payload = {
            "data": {
                "id": existing_id,
                "type": "appLocalizations",
                "attributes": attributes
            }
        }
    else:
        # 创建新的
        url = f"{BASE_URL}/appLocalizations"
        method = "POST"
        payload = {
            "data": {
                "type": "appLocalizations",
                "attributes": attributes,
                "relationships": {
                    "app": {
                        "data": {
                            "id": app_id,
                            "type": "apps"
                        }
                    }
                }
            }
        }

    response = requests.request(method, url, headers=api_headers(), json=payload)
    return response


def update_app_preview_sets(app_id: str, locale: str):
    """
    上传 App Store 截图需要使用 Transporter App 或专门的截图上传 API
    这里只是记录截图集的创建
    """
    # 截图上传需要使用 TMSharedFramework 或 Transporter
    print("截图上传请使用 Transporter App 或 Xcode")
    pass


# ============ PaperReader 元数据内容 ============

CHINESE_METADATA = {
    "name": "爱读文献",
    "subtitle": "学术论文AI阅读助手",
    "description": """📚 爱读文献 — 您的智能学术阅读伙伴

核心功能：

🔍 智能文献库
• 轻松导入 PDF 论文，支持从文件App直接打开
• 自动提取论文元数据（标题、作者、页数）
• 按阅读进度排序，快速找到未读论文

📖 沉浸式阅读
• 双栏重排版：专为学术论文设计的竖屏阅读体验
• 流畅翻页，保留原始排版
• 可调节字体大小，保护视力

🤖 AI 智能助手
• 整页摘要：快速把握论文核心内容
• 精准翻译：中英文互译，保留专业术语
• 智能问答：针对论文内容提问，获得即时解答
• 图表解读：深入理解论文中的图表和数据

📝 高效笔记
• 划词高亮：标记重要段落
• AI 解读：选中任意内容，获取 AI 分析
• 摘录管理：整理和回顾您的读书笔记

🔒 隐私安全
• 本地 AI 处理：所有 AI 分析在本地完成，数据不上传
• 支持自定义 API：使用您自己的 API Key，完全掌控数据

💡 订阅说明
• 7 天免费试用
• 月度订阅：¥38/月
• 年度订阅：¥298/年（节省约 35%）

支持 iOS 17.0 及以上系统""",
    "keywords": "文献,论文,PDF,阅读,学术,AI,翻译,摘要,科研,助手,笔记,高亮",
    "promotionalText": "🆓 7天免费试用 | 本地AI保护隐私 | 支持自定义API Key",
    "privacyPolicyUrl": "https://YOUR_USERNAME.github.io/paperreader-privacy/"  # 发布后替换
}

ENGLISH_METADATA = {
    "name": "PaperReader",
    "subtitle": "AI Reading Assistant for Academic Papers",
    "description": """📚 PaperReader — Your Smart Academic Reading Companion

Key Features:

🔍 Smart Library
• Easily import PDF papers, open directly from Files app
• Auto-extract metadata (title, author, page count)
• Sort by reading progress, find unread papers quickly

📖 Immersive Reading
• Dual-column reflow: Vertical reading optimized for academic papers
• Smooth page turning, preserves original layout
• Adjustable font size, protects your vision

🤖 AI Smart Assistant
• Page Summary: Quickly grasp the core content
• Precise Translation: Chinese-English translation, preserves technical terms
• Smart Q&A: Ask questions about the paper content, get instant answers
• Chart Interpretation: Deep understanding of figures and data

📝 Efficient Notes
• Highlight: Mark important passages
• AI Analysis: Select any text, get AI insights
• Excerpt Management: Organize and review your reading notes

🔒 Privacy & Security
• Local AI Processing: All AI analysis done locally, no data uploaded
• BYOK Support: Use your own API Key, full data control

💡 Subscription
• 7-day free trial
• Monthly: $5.99/month
• Yearly: $49.99/year (save ~35%)

Supports iOS 17.0 and above""",
    "keywords": "paper,academic,PDF,reader,research,AI,translation,summary,study,notes,highlight",
    "promotionalText": "🆓 7-day free trial | Local AI protects privacy | BYOK support",
    "privacyPolicyUrl": "https://YOUR_USERNAME.github.io/paperreader-privacy/"  # Replace after publishing
}


def main():
    print("=" * 50)
    print("App Store Connect API - PaperReader 元数据上传")
    print("=" * 50)

    # 检查配置
    if ISSUER_ID == "YOUR_ISSUER_ID_HERE":
        print("\n❌ 错误: 请先设置您的 Issuer ID!")
        print("\n获取 Issuer ID 方法:")
        print("1. 登录 App Store Connect (appstoreconnect.apple.com)")
        print("2. 进入 Users and Access > Keys")
        print("3. 找到您的密钥，Issuer ID 在页面顶部")
        print("\n然后编辑本文件，修改 ISSUER_ID 的值")
        return

    # 获取 App 信息
    print("\n📱 获取 App 信息...")
    app_info = get_app_info()
    if not app_info:
        print("❌ 无法获取 App 信息，请检查 Bundle ID 和 API 权限")
        return

    app_id = app_info['id']
    print(f"✅ 找到 App: {app_info['attributes']['name']} (ID: {app_id})")

    # 更新中文元数据 (zh-Hans)
    print("\n🇨🇳 更新中文元数据 (zh-Hans)...")
    response = update_app_localization(app_id, "zh-Hans", CHINESE_METADATA)
    if response.status_code in [200, 201]:
        print("✅ 中文元数据更新成功!")
    else:
        print(f"❌ 中文元数据更新失败: {response.status_code}")
        print(response.text)

    # 更新英文元数据 (en)
    print("\n🇺🇸 更新英文元数据 (en)...")
    response = update_app_localization(app_id, "en", ENGLISH_METADATA)
    if response.status_code in [200, 201]:
        print("✅ 英文元数据更新成功!")
    else:
        print(f"❌ 英文元数据更新失败: {response.status_code}")
        print(response.text)

    print("\n" + "=" * 50)
    print("完成! 请登录 App Store Connect 检查元数据")
    print("=" * 50)


if __name__ == "__main__":
    main()
