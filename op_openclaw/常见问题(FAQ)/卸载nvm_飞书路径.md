## 卸载 nvm Node
```bash
nvm deactivate
nvm uninstall 24
sudo apt autoremove
rm -rf "$NVM_DIR"
source ~/.bashrc 
```

## 安装系统级 Node 及最佳实践
```bash
curl -fsSL https://deb.nodesource.com/setup_24.x | sudo -E bash -
sudo apt install -y nodejs
mkdir -p ~/.npm-global
npm config set prefix '~/.npm-global'
npm config get prefix
echo 'export PATH=~/.npm-global/bin:$PATH' >> ~/.profile
source ~/.profile 
npm install -g npm@latest
node -v
npm -v
```


## 安装openclaw
```bash
npm install -g openclaw@latest
openclaw gateway start
```



## 修改飞书插件的路径(.openclaw.json)
openclaw doctor --fix 如果提示feishu路径错误，请修改：
```bash
原路径：
"paths": [
"/home/yg/.nvm/versions/node/v24.14.0/lib/node_modules/openclaw/extensions/feishu"
]
2026.3.13之后改为：
"paths": [
"/home/yg/.npm-global/lib/node_modules/openclaw/extensions/feishu"
]
2026.3.22之后改为：
"paths": [
"/home/yg/.npm-global/lib/node_modules/openclaw/dist/plugin-sdk/extensions/feishu"
]
```
