ssh yg@192.168.1.6 "sudo chmod 777 /etc/timeshift/timeshift.json"
cat "E:\__workTable\__ezAICompany\ubuntu\ubuntu_op\timeshift_cfg\timeshift.json" | ssh yg@192.168.1.6 "sudo tee /etc/timeshift/timeshift.json > /dev/null"
ssh yg@192.168.1.6 "sudo chmod 644 /etc/timeshift/timeshift.json && sudo chown root:root /etc/timeshift/timeshift.json"

Write-Host "由于重装后backup_device_uuid不同，覆盖后运行UI程序，设定中的位置会改变，重新设置一下保存并下载timeshift.json到本地..."
Pause