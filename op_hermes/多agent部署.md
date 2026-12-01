# Hermes CLI 多 Agent（多 Profile）部署


## agent 信息表

|职位|profile|飞书应用名称|App ID|App Secret|home_ch_id|model|
|---|---|---|---|---|---|---|
|经理|default|ez390_hermes_main老策|cli_***|**|oc_***|deepseek-v4-flash|
|销售|market|ez390_hermes_market老销|cli_***|**|oc_***|deepseek-v4-flash|
|编剧|writer|ez390_hermes_writer老编|cli_***|**|oc_***|deepseek-v4-flash|
|视频|vedio|ez390_hermes_vedio老影|cli_***|**|oc_***|deepseek-v4-flash|
|运营|ops|ez390_hermes_ops运营|cli_***|**|oc_***|deepseek-v4-flash|
|软件|coder|ez390_hermes_coder大飞|cli_***|**|oc_***|deepseek-v4-flash|

> ⚠️ 此表包含飞书 App Secret 等敏感凭证，请勿提交到 Git、不上传公网、不随意转发。


## 1.在 `default` profile 的 `config.yaml` 中添加：gateway:multiplex_profiles: true

```bash
hermes config set gateway.multiplex_profiles true
```
## 2. **创建profile**

```bash
# 从default profile 克隆
hermes profile create market --clone-from default --description "Monitors competitors, market changes, and social signals. Writes cited digests."
hermes profile create writer --clone-from default --description "Screenwriter. Writes scripts, story outlines, dialogue, and narrative content."
hermes profile create coder  --clone-from default --description "Software engineer. Writes, reviews, and debugs code; builds tools and automations."
hermes profile create vedio  --clone-from default --description "Video producer. Handles video editing, subtitles, rendering, and publishing workflows."
hermes profile create ops    --clone-from default --description "Operations. Manages publishing schedules, community ops, data tracking, and daily workflows."

writer setup
coder setup
vedio setup
ops setup
```

## 3. **验证**

   ```bash
   hermes gateway list
   # 检查 served_profiles 是否包含所有目标 profile
   ```

[官方文档-多profiles部署:](https://hermes-agent.nousresearch.com/docs/user-guide/profiles)
