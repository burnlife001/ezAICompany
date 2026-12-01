# timeshift 常用命令：
```bash
## 创建名为"ORG"的快照
sudo timeshift --create --comments "ORG"
## 创建名为"ORG"的快照，并指定备份位置为 sda4磁盘
sudo timeshift --create --comments "ORG" --snapshot-device sda4
## 列出所有快照
sudo timeshift --list
sudo timeshift --list --verbose

## 恢复到最后一次快照
sudo timeshift --restore
## 恢复到名为"ORG"的快照
sudo timeshift --restore --snapshot ORG
## 强制恢复到名为"ORG"的快照
sudo timeshift --restore --snapshot ORG --yes

## 删除名为"ORG"的快照
sudo timeshift --delete --snapshot ORG
## 删除所有快照，并保留最新的1个快照
sudo timeshift --delete-all --keep 1
## 删除所有快照
sudo timeshift --delete-all
## 强制删除 timeShift 目录（里面是快照遗留文件，删除所有快照后执行）
cd /dataBak
sudo rm -rf timeShift
# sudo rm -rf lost+found
```

# 修改备份盘的ext4默认系统空间为 0 以使用全部空间
```bash
sudo tune2fs -m 0 /dev/sda4
df -h /dataBak
```
