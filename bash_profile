# Login bash reads this file instead of ~/.bashrc. Linked on macOS, where /etc/profile puts
# /usr/bin first in PATH. Debian and Ubuntu do the same with their own ~/.profile.
[ ! -r ~/.profile ] || . ~/.profile
. ~/.bashrc
