#!/bin/bash
# Opens the app on a test server on this machine and takes pictures.
mkdir -p shots; cd shots; S=$PWD
which cliclick || brew install -q cliclick
U=$(whoami); H=$HOME
mkdir -p $H/.ssh $H/app/public $H/app/src $H/app/assets $H/up/assets; chmod 700 $H/.ssh; chmod go-w $H
ssh-keygen -q -t ed25519 -N '' -f $H/.ssh/id_ed25519; cat $H/.ssh/id_ed25519.pub >> $H/.ssh/authorized_keys; chmod 600 $H/.ssh/authorized_keys
ssh-keygen -q -t ed25519 -N '' -f /tmp/hk
echo "127.0.0.1 web-1.example.com db-staging.example.com" | sudo tee -a /etc/hosts
printf 'Port 2222\nListenAddress 127.0.0.1\nHostKey /tmp/hk\nUsePAM no\nPidFile /tmp/sshd.pid\nSubsystem sftp internal-sftp\nMaxStartups 100\n' > /tmp/sshd.conf
sudo /usr/sbin/sshd -f /tmp/sshd.conf
for h in web-1 db-staging; do printf "Host $h\n HostName $h.example.com\n Port 2222\n User $U\n IdentityFile ~/.ssh/id_ed25519\n" >> $H/.ssh/config; echo "[$h.example.com]:2222 $(cut -d' ' -f1,2 /tmp/hk.pub)" >> $H/.ssh/known_hosts; done
cat > $H/.bash_profile <<'Z'
PS1='\[\e]7;file://web-1$PWD\a\]\[\e[1;32m\]deploy@web-1 \[\e[1;34m\]\w \[\e[0;2m\]\$ \[\e[0m\]'
cd ~/app; clear
Z
touch $H/.hushlogin
cd $H/app; z() { head -c $1 /dev/zero > $2; }
z 412 .env.example; z 1800 docker-compose.yml; z 6400 index.html; z 3200 nginx.conf; z 2100 package.json; z 5600 README.md
D=$(date +%Y%m%d); Y=$(date -v-1d +%Y%m%d)
touch -t ${D}0914 public; touch -t ${D}0031 src; touch -t 202612031200 .env.example; touch -t 202612190800 docker-compose.yml package.json; touch -t ${Y}1720 index.html; touch -t ${D}0002 nginx.conf; touch -t 202612021200 README.md; rmdir assets
cd $H/up; z 6900 index.html; z 3100 nginx.conf; touch -t 202612190800 nginx.conf; z 14000 logo.svg; rmdir assets; mkfile -n 3g $H/backup.tar.gz
cd $S
ssh -o BatchMode=yes web-1 'echo login works; pwd'
B=io.github.k4but0s4n.tunnels
defaults write $B sidebarHidden -bool true
defaults write com.apple.dock autohide -bool true; killall Dock
defaults write $B didOnboard -bool true
defaults write NSGlobalDomain AppleShowScrollBars -string WhenScrolling
osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to false'
open $OLDPWD/../build/Tunnels.app 2>/dev/null || open $S/../build/Tunnels.app
sleep 5; open $S/../build/Tunnels.app
for i in 1 2 3 4 5 6 7 8 9 10; do osascript -e 'tell application "System Events" to tell process "Tunnels" to count windows' | grep -q '^[1-9]' && break; sleep 1; done; sleep 1
p() { screencapture -x $S/$1.png; }
k() { osascript -e "tell application \"System Events\" to $1" 2>&1; }
w() { osascript -e "tell application \"System Events\" to tell process \"Tunnels\"
set frontmost to true
set position of window 1 to {5, 30}
set size of window 1 to {$1, $2}
end tell" 2>&1; sleep 1; }
c() { cliclick "$@"; }
w 1010 730; p 01-start
k 'keystroke "k" using command down'; sleep 1; k 'keystroke "web-1"'; sleep 1; p 02-find; k 'key code 36'; sleep 5; p 03-session
k 'keystroke "4" using command down'; sleep 3; p 04-files
c c:640,382; sleep 1; p 05-picked
# upload
c c:957,124; sleep 2; k 'keystroke "g" using {command down, shift down}'; sleep 1; k "keystroke \"$H/up/index.html\""; sleep 1; k 'key code 36'; sleep 1.5; k 'keystroke "a" using command down'; sleep .7; p 06-panel; k 'key code 36'; sleep 2.5; p 07-asks
k 'key code 36'; sleep 2.5; p 08-transfers
c c:957,124; sleep 2; k 'keystroke "g" using {command down, shift down}'; sleep 1; k "keystroke \"$H/up/nginx.conf\""; sleep 1; k 'key code 36'; sleep 1.5;  k 'key code 36'; sleep 2.5; p 09-one; k 'key code 53'; sleep 1
c c:640,350; sleep .5; k 'key code 51'; sleep 1; p 10-delete; k 'key code 53'; sleep 1
osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to true'; sleep 1.5
c rc:640,350; sleep 1; p 11-menu-dark; k 'key code 53'; sleep .5
c c:640,382; sleep .3; k 'key code 36'; sleep 3; k 'keystroke "x"'; k 'keystroke "s" using command down'; sleep 4; osascript -e 'tell application "TextEdit" to quit'; sleep 1; p 11b-edited
osascript -e 'tell application "System Events" to tell appearance preferences to set dark mode to false'; sleep 1
w 740 700; p 12-narrow; w 1010 730
k 'keystroke "d" using command down'; sleep 4; p 13-split; c c:640,200; sleep .5; p 14-after
w 1010 730
c c:957,124; sleep 2; k 'keystroke "g" using {command down, shift down}'; sleep 1; k "keystroke \"$H/backup.tar.gz\""; sleep 1; k 'key code 36'; sleep 1.5;  k 'key code 36'; sleep 1.5; p 15-running
sudo pkill -9 -f 'sshd' ; sleep 2.5; p 16-lost
osascript -e 'tell application "System Events" to tell process "Tunnels" to get entire contents of window 1' > ax.txt 2>&1
ls -la $H/app; ls ~/Library/Logs/DiagnosticReports | grep -i tunnels; cp ~/Library/Logs/DiagnosticReports/Tunnels* . 2>/dev/null

for f in [01]*.png; do sips -s format jpeg -s formatOptions 75 $f --out ${f%.png}.jpg >/dev/null 2>&1; echo "@@BEGIN $f $(sips -g pixelWidth -g pixelHeight $f | tail -2 | tr -d '\n')"; base64 -b 4000 -i ${f%.png}.jpg | sed 's/^/@@/'; echo "@@END"; done
head -c 3000 ax.txt; true
