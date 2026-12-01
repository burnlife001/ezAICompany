# Fix WSL SSH Duplicate Welcome Messages

## Problem
When connecting to WSL Ubuntu via SSH, multiple welcome messages appear, causing clutter in the terminal.

## Solution
Run the fix script to suppress duplicate MOTD messages:

```bash
./fix_wsl_ssh_motd.sh
```

## What the script does:
1. Comments out `pam_motd` lines in `/etc/pam.d/sshd`
2. Sets `PrintMotd no` in SSH configuration
3. Sets `PrintLastLog no` in SSH configuration
4. Creates `.hushlogin` file in user's home directory
5. Restarts SSH service

## Manual steps if needed:
```bash
# Disable pam_motd for SSH
sudo sed -i '/pam_motd/s/^/#/' /etc/pam.d/sshd

# Disable PrintLastLog and PrintMotd
echo "PrintLastLog no" | sudo tee -a /etc/ssh/sshd_config
echo "PrintMotd no" | sudo tee -a /etc/ssh/sshd_config

# Create .hushlogin for your user
touch ~/.hushlogin

# Restart SSH
sudo systemctl restart ssh
```

## Testing
Connect via SSH and you should only see a clean prompt without duplicate welcome messages.