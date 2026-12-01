#!/bin/bash
email="burnlife@qq.com"
git config --global user.email "$email"

# 全自动生成密钥：自动覆盖、无密码、无交互
ssh-keygen -t ed25519 -C "$email" -q -N "" -f ~/.ssh/id_ed25519

# 显示公钥（始终显示，防止剪贴板工具不可用）
echo -e "\n---------公钥-start---------"
cat ~/.ssh/id_ed25519.pub
echo -e "---------公钥-end-----------\n"

# 复制公钥到剪贴板
if command -v xclip &> /dev/null; then
    xclip -sel clip < ~/.ssh/id_ed25519.pub && echo "已复制到剪贴板"
elif command -v wl-copy &> /dev/null; then
    wl-copy < ~/.ssh/id_ed25519.pub && echo "已复制到剪贴板"
elif command -v pbcopy &> /dev/null; then
    pbcopy < ~/.ssh/id_ed25519.pub && echo "已复制到剪贴板"
fi

echo "公钥已生成完成！"
echo "1. 打开GitHub添加密钥：https://github.com/settings/ssh"
echo "2. 打开Gitee添加密钥：https://gitee.com/profile/sshkeys"

read -p "按 Enter 测试 GitHub 连接..."
ssh -T git@github.com

read -p "按 Enter 测试 Gitee 连接..."
ssh -T git@gitee.com
