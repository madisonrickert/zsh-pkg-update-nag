# run_cmd.zsh <status-file> <pid-file> <argv…> — run one upgrade command and
# exit with its status, or 130 if Ctrl-C arrived meanwhile. Run in a fresh zsh,
# or sourced in a subshell when the command is a user's function.
# See _zpun_run_cmd for what the two files are for.
integer hit=0 continued=0 rc=0
status_file=$1
zmodload zsh/system 2>/dev/null && { print -r -- $sysparams[pid] > "$2" } 2>/dev/null
shift 2
trap 'hit=1' INT
trap 'continued=1' CONT
"$@"
rc=$?
(( hit )) && rc=130
(( continued )) && { print -r -- $rc > "$status_file" } 2>/dev/null
exit $rc
