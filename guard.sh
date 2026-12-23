# $1 process id, $2 app, $3 file that exists while Hush runs
s=$(date +%s)
while kill -0 "$1" 2>/dev/null; do sleep 3; done
sleep 1
[ -e "$3" ] && [ "$(cat "$3")" = "$1" ] || exit 0
[ $(($(date +%s) - s)) -ge "${HUSH_MIN:-60}" ] || exit 0
[ -d "$2" ] && "${HUSH_OPEN:-/usr/bin/open}" "$2"
