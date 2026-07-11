#!/bin/bash
# Xcode Cloud 构建后脚本
# 用于在构建完成后执行额外操作（如需要）

set -e

echo "=========================================="
echo "Xcode Cloud Build Post-Action"
echo "=========================================="
echo "Build completed at: $(date)"
echo "=========================================="
