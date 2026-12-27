#!/bin/zsh
set -u
umask 077
set -o pipefail

benchmark_mode=${1:-termatica}
font_name=${2:-Monaco}
font_size=${3:-11}
term_exec=${4:-}
active_config=${5:-}
result_path=${6:-}
repetitions=${TERMATICA_BENCHMARK_REPETITIONS:-1}
timeout_seconds=${TERMATICA_BENCHMARK_TIMEOUT:-180}
total_terminals=$([[ ${1:-termatica} == all ]] && print 6 || print 1)
cache_root=${TERMATICA_BENCHMARK_OUTPUT_ROOT:-"$HOME/Library/Caches/Termatica/Benchmarks"}
cache_root=${cache_root:a}
rotation=${TERMATICA_BENCHMARK_ROTATION:-0}
[[ $rotation == [0-5] ]] || exit 2
if [[ $benchmark_mode == full ]]; then
  export TERMATICA_BENCHMARK_REPETITIONS=${TERMATICA_BENCHMARK_REPETITIONS:-3}
  trap 'exit 130' INT TERM HUP
  for offset in {0..4}; do
    print "Round $((offset+1))/5"
    TERMATICA_BENCHMARK_ROTATION=$offset /bin/zsh "$0" all "$font_name" "$font_size" "$term_exec" "$active_config" || exit $?
  done
  exit 0
fi

if [[ $benchmark_mode == history || $benchmark_mode == compare || $benchmark_mode == export ]]; then
  # Use only complete, fresh comparisons. Saved peers can be arbitrarily old.
  typeset -a matrices
  matrices=()
  for manifest in "$cache_root"/[0-9]*-*/manifest.tsv(NOn); do
    matrix="${manifest:h}/matrix.tsv"
    [[ -f $matrix ]] || continue
    awk -F '\t' '$2=="OK" && $3=="FRESH"{n++} END{exit n!=6}' "$manifest" || continue
    awk -F '\t' 'NF!=8{exit 1} NR>1{for(i=3;i<=8;i++)if($i!~/^[0-9]+([.][0-9]+)?$/ || $i<=0)exit 1} END{if(NR!=14 || $1!="summary")exit 1}' "$matrix" || continue
    matrices+=("$matrix")
    (( ${#matrices} >= 20 )) && break
  done
  (( ${#matrices} )) || { print -u2 "No complete six-terminal runs. Run t b all first."; exit 1; }
  case $benchmark_mode in
    history)
      printf '%-18s %10s %10s %8s\n' 'UTC' 'Version' 'MB/s' 'Wins'
      for matrix in "$matrices[@]"; do
        version=$(awk -F '\t' '$1=="termatica"{print $5}' "${matrix:h}/manifest.tsv")
        awk -F '\t' -v stamp="${matrix:h:t}" -v version="${version#Termatica }" '
          NR>=2 && NR<=13 {win=1; for(i=4;i<=8;i++)if($i>=$3)win=0; wins+=win}
          END{printf "%-18s %10s %10.1f %5d/12\n",substr(stamp,1,16),version,$3,wins}' "$matrix"
      done ;;
    compare)
      (( ${#matrices} >= 2 )) || { print -u2 "Two fresh runs required."; exit 1; }
      printf '%-23s %9s %9s %9s\n' 'Termatica MB/s' Previous Latest Change
      awk -F '\t' 'NR==FNR{old[FNR]=$3;next}
        FNR>1{printf "%-23s %9.1f %9.1f %+8.1f%%\n",$1" "$2,old[FNR],$3,100*($3/old[FNR]-1)}' "$matrices[2]" "$matrices[1]" ;;
    export)
      case ${6:-json} in
        csv) tr '\t' ',' < "$matrices[1]" ;;
        md|markdown) awk -F '\t' '{gsub(/\t/," | ");print "| "$0" |"} NR==1{print "|---|---|---:|---:|---:|---:|---:|---:|"}' "$matrices[1]" ;;
        json) awk -F '\t' 'NR==1{for(i=1;i<=NF;i++)key[i]=$i;print "[";next}
          {
            if (NR>2) printf ",\n"
            printf "  {"
            for(i=1;i<=NF;i++){
              if(i>1)printf ","
              printf "\"%s\":",key[i]
              if(i<=2)printf "\"%s\"",$i
              else printf "%s",$i
            }
            printf "}"
          }
          END{print "\n]"}' "$matrices[1]" ;;
        *) print -u2 "Expected json, csv or md"; exit 2 ;;
      esac ;;
  esac
  exit $?
fi

run_stamp=$(date -u +%Y%m%dT%H%M%SZ)
output="$cache_root/$run_stamp-$$"
latest="$cache_root/latest"
work=$(mktemp -d "${TMPDIR:-/tmp}/termatica-live-benchmark.XXXXXX") || exit 1

kitty_app=/Applications/Kitty.app
[[ -d $kitty_app ]] || kitty_app=/Applications/kitty.app
kitten="$kitty_app/Contents/MacOS/kitten"
kitty="$kitty_app/Contents/MacOS/kitty"
ghostty_app=/Applications/Ghostty.app
ghostty="$ghostty_app/Contents/MacOS/ghostty"
alacritty_app=/Applications/Alacritty.app
alacritty="$alacritty_app/Contents/MacOS/alacritty"
wezterm_app=/Applications/WezTerm.app
wezterm="$wezterm_app/Contents/MacOS/wezterm"
rio_app=/Applications/Rio.app
rio="$rio_app/Contents/MacOS/rio"

typeset -a launched_pids
typeset -A parser_files render_files states versions
typeset -A source_kinds source_times
stop_pid() {
  local pid=${1:-}
  [[ $pid == <-> ]] || return 0
  kill "$pid" 2>/dev/null || return 0
  local index
  for index in {1..40}; do
    kill -0 "$pid" 2>/dev/null || { wait "$pid" 2>/dev/null || true; return 0; }
    sleep 0.05
  done
  kill -KILL "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
}

cleanup() {
  if (( interactive && !finished )); then printf "\r\033[2K"; fi
  local pid
  for pid in $launched_pids; do stop_pid "$pid"; done
  rm -rf -- "$work"
}
interactive=0
finished=0
if [[ -t 1 && ${TERM:-} != dumb ]]; then interactive=1; fi
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
if [[ $repetitions != <1-100> || $timeout_seconds != <1-3600> ]]; then
  print -u2 "Invalid repetitions (1-100) or timeout (1-3600)"
  exit 2
fi
cols=${COLUMNS:-80}
if (( interactive )); then
  dimensions=$(stty size < /dev/tty 2>/dev/null) && cols=${dimensions##* }
fi
[[ $cols == <1-> ]] || cols=80
progress() {
  (( interactive )) || return 0
  local completed=$1 label=${2/Wezterm/WezTerm}
  local size=20 bar='' i
  (( cols < 55 )) && size=10
  for ((i=0;i<size;i++)); do
    if (( i < size*completed/(2*total_terminals) )); then bar+='━'; else bar+='─'; fi
  done
  printf '\r\033[2K[%s] %3d%%' "$bar" "$((100*completed/(2*total_terminals)))"
  if (( cols >= 40 )); then printf '  %s' "$label"; fi
}

mkdir -p "$output" || exit 1
# Isolated benchmark terminals never need the caller's working directory. This
# also prevents a run started in Desktop, Documents, or Downloads from causing
# an unrelated macOS protected-folder access request.
cd "$work" || exit 1

if [[ $benchmark_mode != termatica && $benchmark_mode != all ]]; then
  print -u2 "termatica benchmark: expected mode 'termatica' or 'all'"
  exit 2
fi

if [[ ! -x $kitten ]]; then
  print -u2 "termatica benchmark: Kitty's kitten benchmark driver is not installed."
  print -u2 "Install Kitty to run the fresh cross-terminal matrix. No saved values were used."
  exit 2
fi

cases=(ascii unicode unique_unicode csi long_escape_codes images)

write_runner() {
  local runner=$1 parser=$2 render=$3 started_file=$4 done_file=$5 status_file=$6
  {
    print '#!/bin/zsh'
    print 'set +e'
    printf ': > %q\n' "$started_file"
    printf '%q __benchmark__ --repetitions %q' "$kitten" "$repetitions"
    printf ' %q' $cases
    printf ' > %q 2>&1\n' "$parser"
    print 'parser_status=$?'
    printf ': > %q\n' "$runner.parsed"
    printf '%q __benchmark__ --render --repetitions %q' "$kitten" "$repetitions"
    printf ' %q' $cases
    printf ' > %q 2>&1\n' "$render"
    print 'render_status=$?'
    printf "printf '%%s %%s\\n' \"\$parser_status\" \"\$render_status\" > %q\n" "$status_file"
    printf ': > %q\n' "$done_file"
    print 'exit 0'
  } > "$runner"
  chmod 700 "$runner"
}

find_ghostty_process() {
  local marker=$1
  ps -axo pid=,command= | awk -v marker="$marker" \
    'index($0, marker) && index($0, "Ghostty.app/Contents/MacOS/ghostty") && !index($0, "awk -v marker=") && !found {print $1; found=1}'
}

wait_for_ghostty_process() {
  local marker=$1 pid index
  for index in {1..100}; do
    pid=$(find_ghostty_process "$marker")
    [[ -n $pid ]] && { print "$pid"; return 0; }
    sleep 0.1
  done
  return 1
}

wait_for_done() {
  local done_file=$1 pid=${2:-} ticks=$((timeout_seconds * 4)) index rendered=0
  for ((index=0; index<ticks; index++)); do
    if [[ -e $runner.parsed && $rendered == 0 ]]; then
      progress $((number*2-1)) "${(C)name} render"
      rendered=1
    fi
    [[ -e $done_file ]] && return 0
    if [[ $pid == <-> ]] && ! kill -0 "$pid" 2>/dev/null; then [[ -e $done_file ]]; return; fi
    sleep 0.25
  done
  return 1
}

wait_for_started() {
  local started_file=$1 ticks=60 index
  for ((index=0; index<ticks; index++)); do
    [[ -e $started_file ]] && return 0
    sleep 0.25
  done
  return 1
}

run_external() {
  local name=$1 number=$2 executable=$3 app=$4
  local parser="$output/$name-parser.txt" render="$output/$name-render.txt"
  local runner="$work/$name-runner.zsh" started_file="$work/$name.started" done_file="$work/$name.done" status_file="$work/$name.status"
  local pid= launch_log="$output/$name-app.log"
  parser_files[$name]=$parser
  render_files[$name]=$render
  progress $((number*2-2)) "${(C)name} parse"
  if [[ ! -x $executable ]]; then
    states[$name]=MISSING
    return 0
  fi
  write_runner "$runner" "$parser" "$render" "$started_file" "$done_file" "$status_file"
  case $name in
    termatica)
      if [[ ! -f $active_config ]]; then
        states[$name]=FAILED
        return 0
      fi
      mkdir -p "$work/termatica-config"
      cp "$active_config" "$work/termatica-config/config.json" || { states[$name]=FAILED; return; }
      TERMATICA_CONFIG_DIR="$work/termatica-config" "$term_exec" config set shell '"/bin/zsh"' >/dev/null || { states[$name]=FAILED; return; }
      TERMATICA_CONFIG_DIR="$work/termatica-config" "$term_exec" config set shellArguments "[\"$runner\"]" >/dev/null || { states[$name]=FAILED; return; }
      TERMATICA_CONFIG_DIR="$work/termatica-config" TERMATICA_NO_BLUR=1 "$term_exec" >"$launch_log" 2>&1 &
      pid=$!
      ;;
    kitty)
      "$executable" --config NONE -o "font_family=$font_name" -o "font_size=$font_size" /bin/zsh "$runner" >"$launch_log" 2>&1 &
      pid=$!
      ;;
    ghostty)
      open -na "$app" --args --config-default-files=false --font-family="$font_name" --font-size="$font_size" "--initial-command=/bin/zsh $runner" >"$launch_log" 2>&1
      pid=$(wait_for_ghostty_process "$runner")
      ;;
    alacritty)
      "$executable" --config-file /dev/null -o "font.normal.family=\"$font_name\"" -o "font.size=$font_size" -e /bin/zsh "$runner" >"$launch_log" 2>&1 &
      pid=$!
      ;;
    wezterm)
      print "local wezterm = require 'wezterm'\nreturn { font = wezterm.font('$font_name'), font_size = $font_size, enable_tab_bar = false, window_close_confirmation = 'NeverPrompt' }" > "$work/wezterm.lua"
      "$executable" --config-file "$work/wezterm.lua" start --always-new-process -- /bin/zsh "$runner" >"$launch_log" 2>&1 &
      pid=$!
      ;;
    rio)
      mkdir -p "$work/rio/rio"
      print "[fonts]\nfamily = \"$font_name\"\nsize = $font_size" > "$work/rio/rio/config.toml"
      XDG_CONFIG_HOME="$work/rio" "$executable" -e /bin/zsh "$runner" >"$launch_log" 2>&1 &
      pid=$!
      ;;
  esac
  if [[ $pid == <-> ]]; then launched_pids+=($pid); fi
  if ! wait_for_started "$started_file"; then
    stop_pid "$pid"
    launched_pids=(${launched_pids:#$pid})
    if [[ $name == ghostty ]]; then
      open -Fna "$app" --args --config-default-files=false --font-family="$font_name" --font-size="$font_size" "--initial-command=/bin/zsh $runner" >>"$launch_log" 2>&1
      pid=$(wait_for_ghostty_process "$runner")
      [[ $pid == <-> ]] && launched_pids+=($pid)
    else
      states[$name]=LAUNCH-FAILED
      return 0
    fi
  fi
  if ! wait_for_started "$started_file"; then
    states[$name]=LAUNCH-FAILED
    stop_pid "$pid"
    launched_pids=(${launched_pids:#$pid})
    return 0
  fi
  if wait_for_done "$done_file" "$pid"; then
    local pair
    pair=$(<"$status_file")
    [[ $pair == '0 0' ]] && states[$name]=OK || states[$name]=FAILED
  else
    states[$name]=TIMEOUT
  fi
  stop_pid "$pid"
  launched_pids=(${launched_pids:#$pid})
}

extract_rate() {
  local file=$1 label=$2
  [[ -s $file ]] || { print n/a; return; }
  awk -v label="$label" '
    index($0,label) {
      line=$0
      gsub(sprintf("%c\\[[0-9;]*m",27),"",line)
      sub(/^.*@[[:space:]]*/,"",line)
      sub(/[[:space:]]*MB\/s.*$/,"",line)
      print (line ~ /^[0-9]+([.][0-9]+)?[[:space:]]*$/ && line+0>0) ? line+0 : "n/a"
      found=1
      exit
    }
    END {if(!found) print "n/a"}
  ' "$file"
}

geometric_mean() {
  awk 'BEGIN {for(i=1;i<ARGC;i++){if(ARGV[i]!="n/a"&&ARGV[i]+0>0){sum+=log(ARGV[i]);count++}}if(count==ARGC-1&&count)printf "%.1f",exp(sum/count);else printf "n/a"}' "$@"
}

load_saved() {
  local name=$1 directory="$latest/$1"
  if [[ -s "$directory/parser.txt" && -s "$directory/render.txt" && -s "$directory/meta.tsv" ]]; then
    parser_files[$name]="$directory/parser.txt"
    render_files[$name]="$directory/render.txt"
    states[$name]=OK
    source_kinds[$name]=SAVED
    source_times[$name]=$(awk -F '\t' '$1=="timestamp_utc"{print $2;exit}' "$directory/meta.tsv")
    versions[$name]=$(awk -F '\t' '$1=="version"{print $2;exit}' "$directory/meta.tsv")
  else
    states[$name]=NO-CACHE
    source_kinds[$name]=NONE
  fi
}

save_successful_result() {
  local name=$1 directory="$latest/$1"
  [[ ${states[$name]:-} == OK && ${source_kinds[$name]:-} == FRESH ]] || return 0
  mkdir -p "$directory"
  cp "${parser_files[$name]}" "$directory/parser.txt"
  cp "${render_files[$name]}" "$directory/render.txt"
  {
    printf 'timestamp_utc\t%s\n' "$run_stamp"
    printf 'version\t%s\n' "${versions[$name]:-unavailable}"
    printf 'font\t%s %s\n' "$font_name" "$font_size"
    printf 'repetitions\t%s\n' "$repetitions"
  } > "$directory/meta.tsv"
}

if [[ $benchmark_mode == all ]]; then
  print 'Termatica  /  Terminal comparison'
else
  print 'Termatica  /  Saved comparison'
fi
printf 'Repetitions: %s per workload.\n' "$repetitions"
print 'Uses temporary terminal windows.'
print
source_kinds[termatica]=FRESH
source_times[termatica]=$run_stamp
if [[ $benchmark_mode == all ]]; then
  order=(termatica kitty ghostty alacritty wezterm rio)
  for number in {1..6}; do
    name=$order[$(( (number-1+rotation)%6+1 ))]
    case $name in
      termatica) run_external termatica "$number" "$term_exec" "${term_exec:h:h:h}" ;;
      kitty) run_external kitty "$number" "$kitty" "$kitty_app" ;;
      ghostty) run_external ghostty "$number" "$ghostty" "$ghostty_app" ;;
      alacritty) run_external alacritty "$number" "$alacritty" "$alacritty_app" ;;
      wezterm) run_external wezterm "$number" "$wezterm" "$wezterm_app" ;;
      rio) run_external rio "$number" "$rio" "$rio_app" ;;
    esac
  done
  for name in kitty ghostty alacritty wezterm rio; do source_kinds[$name]=FRESH; source_times[$name]=$run_stamp; done
else
  run_external termatica 1 "$term_exec" "${term_exec:h:h:h}"
  for name in kitty ghostty alacritty wezterm rio; do load_saved "$name"; done
fi

terminals=(termatica kitty ghostty alacritty wezterm rio)
labels=('ASCII' 'Unicode' 'Unique graphemes' 'CSI-heavy' 'Long escapes' 'Image stream')
source_labels=('Only ASCII chars' 'Unicode chars' 'Unique multi-codepoint Unicode cells' 'CSI codes with few chars' 'Long escape codes' 'Images')

versions[termatica]=$($term_exec version 2>/dev/null | head -1)
if [[ $benchmark_mode == all ]]; then
  versions[kitty]=$($kitty --version 2>/dev/null | head -1)
  versions[ghostty]=$($ghostty +version 2>/dev/null | head -1)
  versions[alacritty]=$($alacritty --version 2>/dev/null | head -1)
  versions[wezterm]=$($wezterm --version 2>/dev/null | head -1)
  versions[rio]=$($rio --version 2>/dev/null | head -1)
fi


typeset -A all_rates
: > "$output/matrix.tsv"
print -r -- $'mode\tworkload\ttermatica\tkitty\tghostty\talacritty\twezterm\trio' >> "$output/matrix.tsv"
for mode in parser render; do
  for index in {1..6}; do
    row="$mode ${labels[$index]}"
    typeset -a values
    values=()
    for name in $terminals; do
      if [[ $mode == parser ]]; then file=${parser_files[$name]:-}; else file=${render_files[$name]:-}; fi
      value=$(extract_rate "$file" "${source_labels[$index]}")
      [[ ${states[$name]:-FAILED} == OK || ${states[$name]:-FAILED} == SAVED ]] || value=n/a
      values+=($value)
      all_rates["$name-$mode-$index"]=$value
    done
    { printf '%s\t%s' "$mode" "${labels[$index]}"; printf '\t%s' $values; printf '\n'; } >> "$output/matrix.tsv"
  done
done

typeset -a means
means=()
for name in $terminals; do
  typeset -a values
  values=()
  for mode in parser render; do
    for index in {1..6}; do values+=("${all_rates["$name-$mode-$index"]}"); done
  done
  mean=$(geometric_mean $values)
  means+=("$mean")
  if [[ $mean == n/a && ${states[$name]:-} == OK ]]; then states[$name]=INCOMPLETE; fi
  save_successful_result "$name"
done
{ printf 'summary\t12-workload geo mean'; printf '\t%s' $means; printf '\n'; } >> "$output/matrix.tsv"

{
  print "timestamp_utc\t$run_stamp"
  print "repetitions\t$repetitions"
  print "font\t$font_name $font_size"
  print "mode\t$benchmark_mode"
  print "rotation\t$rotation"
  for name in $terminals; do print "$name\t${states[$name]:-FAILED}\t${source_kinds[$name]:-NONE}\t${source_times[$name]:--}\t${versions[$name]:-unavailable}"; done
} > "$output/manifest.tsv"

progress $((total_terminals*2)) 'Finished'
if (( interactive )); then print; fi
print
finished=1
print 'Throughput  /  MB/s'
awk -F '\t' -v cols="$cols" -v color="$((interactive && ! ${+NO_COLOR}))" '
  FNR==NR {
    if(FNR==1){for(i=3;i<=8;i++)key[i]=$i; next}
    for(i=3;i<=8;i++){
      if($1=="summary"){score[i]=$i}
      else if($i+0>0){sum[$1,i]+=log($i);count[$1,i]++}
    }
    next
  }
  {state[$1]=$2; source[$1]=$3}
  function mean(mode,i){return count[mode,i]==6?sprintf("%.1f",exp(sum[mode,i]/6)):"-"}
  END {
    split("Termatica Kitty Ghostty Alacritty WezTerm Rio",names," ")
    wide=(cols>=43)
    if(wide){
      printf "%-10s%10s%10s%10s\n","Terminal","Parse","Render","Overall"
      print "----------  --------  --------  --------"
    }else{
      printf "%-10s%12s\n","Terminal","Overall"
      print "----------  ----------"
    }
    for(rank=1;rank<=6;rank++){
      best=0
      for(j=3;j<=8;j++)if(!used[j]&&(!best||score[j]+0>score[best]+0))best=j
      i=best; used[i]=1
      if(rank==1)top=score[i]+0
      if(state[key[i]]!="OK"){
        printf "%-10s  %s\n",names[i-2],state[key[i]]
        continue
      }
      if(color&&score[i]+0==top)printf "\033[1;36m"
      printf "%-10s",names[i-2]
      if(wide)printf "%10s%10s%10s",mean("parser",i),mean("render",i),score[i]
      else printf "%12s",score[i]
      if(source[key[i]]=="SAVED")printf " *"
      if(color)printf "\033[0m"
      print ""
    }
  }
' "$output/matrix.tsv" "$output/manifest.tsv" || exit 1
print
print 'Overall = geometric mean of 12 rates.'
print 'Render measures accepted output, not FPS.'
[[ $benchmark_mode != all ]] && print '* Saved result'
print "Raw data: ${output/#$HOME/\~}"
if [[ -n $result_path ]]; then print -r -- "$output" > "$result_path"; fi
for name in $terminals; do
  [[ $benchmark_mode == all || $name == termatica ]] || continue
  [[ ${states[$name]:-FAILED} == OK || ${states[$name]:-} == MISSING ]] || exit 1
done
exit 0
