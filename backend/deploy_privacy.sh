#!/bin/bash
# 隐私政策发布脚本
# 用于将 privacy-policy 目录发布到独立的 GitHub 仓库

set -e

echo "=========================================="
echo "PaperReader 隐私政策 - GitHub 发布脚本"
echo "=========================================="

# 检查是否在正确的目录
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
PRIVACY_DIR="$(dirname "$SCRIPT_DIR")/privacy-policy"

echo ""
echo "隐私政策目录: $PRIVACY_DIR"
echo ""

# 检查 GitHub CLI
if ! command -v gh &> /dev/null; then
    echo "❌ GitHub CLI (gh) 未安装"
    echo ""
    echo "安装方法:"
    echo "  macOS: brew install gh"
    echo "  其他: https://github.com/cli/cli#installation"
    exit 1
fi

# 检查登录状态
echo "🔐 检查 GitHub 登录状态..."
if ! gh auth status &> /dev/null; then
    echo "请先登录 GitHub:"
    gh auth login
fi

echo ""
echo "GitHub 用户信息:"
gh api user --jq '.login + " (" + .name + ")"' 2>/dev/null || echo "无法获取用户信息"

echo ""
echo "=========================================="
echo "下一步操作:"
echo "=========================================="
echo ""
echo "1. 在 GitHub 上创建一个新的仓库，名称例如:"
echo "   - paperreader-privacy"
echo "   - privacy-policy"
echo ""
echo "2. 初始化并推送隐私政策页面:"
echo ""
read -p "请输入您的 GitHub 用户名: " GITHUB_USER
read -p "请输入新仓库名称 (例如 paperreader-privacy): " REPO_NAME

echo ""
echo "创建本地 Git 仓库..."
cd "$PRIVACY_DIR"
git init -b main
git add .
git commit -m "Initial commit: PaperReader Privacy Policy"

echo ""
echo "推送到 GitHub..."
git remote add origin "https://github.com/$GITHUB_USER/$REPO_NAME.git"
git push -u origin main

echo ""
echo "=========================================="
echo "✅ 推送成功!"
echo "=========================================="
echo ""
echo "接下来请在 GitHub 仓库设置中启用 GitHub Pages:"
echo "1. 进入仓库 Settings → Pages"
echo "2. Source: Deploy from a branch"
echo "3. Branch: main, / (root)"
echo "4. 点击 Save"
echo ""
echo "等待几分钟后，您的隐私政策将发布到:"
echo "https://$GITHUB_USER.github.io/$REPO_NAME/"
echo ""
echo "发布后，记得更新 API 脚本中的 URL!"
echo "=========================================="
