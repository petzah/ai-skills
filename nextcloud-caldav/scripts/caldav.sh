#!/usr/bin/env bash
# caldav.sh - operate a Nextcloud CalDAV calendar with curl.
#
# Requires: bash, curl. Optional: python3 (compact output; without it raw XML is printed).
# Credentials come from the environment, never from arguments:
#   NC_URL   base URL of the Nextcloud server, e.g. https://cloud.example.com
#   NC_USER  login name
#   NC_PASS  app password (Settings > Security > Devices & sessions)
#   NC_CAL_HOME (optional) calendar home path; skips discovery, e.g. /remote.php/dav/calendars/alice/
#
# Run `caldav.sh help` for the command list.

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VERSION="$(tr -d ' \r\n' 2>/dev/null <"$HERE/../VERSION")" || VERSION=""   # single source for both clients
VERSION="${VERSION:-unknown}"
PRODID="-//ai-skills//nextcloud-caldav $VERSION//EN"
FORMATTER="$HERE/caldav.py"   # its internal `_format` command turns XML into compact text
RAW=0

die() { echo "error: $*" >&2; exit 2; }

need_env() {
  [[ -n "${NC_URL:-}" ]]  || die "NC_URL is not set (e.g. https://cloud.example.com)"
  [[ -n "${NC_USER:-}" ]] || die "NC_USER is not set"
  [[ -n "${NC_PASS:-}" ]] || die "NC_PASS is not set (use an app password)"
  NC_URL="${NC_URL%/}"
  ORIGIN="$(printf '%s' "$NC_URL" | sed -E 's#^(https?://[^/]+).*#\1#')"
}

have_py() { [[ $RAW -eq 0 ]] && command -v python3 >/dev/null 2>&1; }

# curl config on a file descriptor keeps the password out of the process list.
curl_auth() {
  local p="${NC_PASS//\\/\\\\}"; p="${p//\"/\\\"}"
  local u="${NC_USER//\\/\\\\}"; u="${u//\"/\\\"}"
  printf 'user = "%s:%s"\n' "$u" "$p"
}

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
STATUS=""

# dav METHOD URL [curl args...]  -> body in $TMP/body, headers in $TMP/hdr, code in $STATUS
dav() {
  local method="$1" url="$2"; shift 2
  STATUS="$(curl -sS -K <(curl_auth) -X "$method" -A "nextcloud-caldav/$VERSION (curl)" \
    -D "$TMP/hdr" -o "$TMP/body" -w '%{http_code}' "$@" "$url")" || die "curl failed for $method $url"
}

header() { grep -i "^$1:" "$TMP/hdr" | tail -1 | cut -d: -f2- | sed 's/^ *//; s/\r$//'; }

# Print a readable error and exit when the status is not 2xx.
check() {
  if [[ ! "$STATUS" =~ ^2 ]]; then
    echo "HTTP $STATUS" >&2
    if [[ -s "$TMP/body" ]]; then
      # Sabre/Nextcloud put the reason in <s:message>; CalDAV preconditions are children of <d:error>.
      sed -e 's/></>\n</g' "$TMP/body" | grep -v '^<?xml' | head -20 >&2
    fi
    case "$STATUS" in
      400) echo "hint: Nextcloud rejected the data. 'uid already exists' means another object in this calendar has that UID: use 'uid' to find it and update it instead." >&2 ;;
      401) echo "hint: wrong NC_USER/NC_PASS, or the app password was revoked. Repeated failures trigger Nextcloud brute-force throttling." >&2 ;;
      404) echo "hint: the calendar or object does not exist; list calendars/events to get the right href. Writes to a calendar shared with you read-only (ACCESS ro) also return 404 on Nextcloud." >&2 ;;
      412) echo "hint: ETag mismatch (someone changed it) or the target already exists. Re-fetch, re-apply, retry." >&2 ;;
      403) echo "hint: forbidden: either you lack permission (only a calendar's owner can share it or change its sharing) or the iCalendar data was rejected (one UID per object, no METHOD, component allowed in this calendar)." >&2 ;;
      415) echo "hint: check the iCalendar data (one UID per object, no METHOD, component allowed in this calendar)." >&2 ;;
    esac
    exit 1
  fi
}

urlenc() { # percent-encode one path segment
  local s="$1" out="" c i
  for (( i=0; i<${#s}; i++ )); do
    c="${s:i:1}"
    case "$c" in [a-zA-Z0-9._~@-]) out+="$c" ;; *) out+="$(printf '%%%02X' "'$c")" ;; esac
  done
  printf '%s' "$out"
}

xml_escape() { sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g' -e 's/"/\&quot;/g' <<<"$1"; }

# Find the calendar home (the principal's user id can differ from the login name).
cal_home() {
  if [[ -n "${NC_CAL_HOME:-}" ]]; then printf '%s' "${NC_CAL_HOME%/}/"; return; fi
  dav PROPFIND "$NC_URL/remote.php/dav/" -H 'Depth: 0' -H 'Content-Type: application/xml; charset=utf-8' \
    --data '<d:propfind xmlns:d="DAV:"><d:prop><d:current-user-principal/></d:prop></d:propfind>'
  check
  local principal
  principal="$(tr -d '\n' <"$TMP/body" | sed -nE 's#.*<d:current-user-principal><d:href>([^<]*)</d:href>.*#\1#p')"
  [[ -n "$principal" ]] || die "could not find current-user-principal"
  dav PROPFIND "$ORIGIN$principal" -H 'Depth: 0' -H 'Content-Type: application/xml; charset=utf-8' \
    --data '<d:propfind xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:prop><c:calendar-home-set/></d:prop></d:propfind>'
  check
  local home
  home="$(tr -d '\n' <"$TMP/body" | sed -nE 's#.*<cal:calendar-home-set><d:href>([^<]*)</d:href>.*#\1#p')"
  [[ -n "$home" ]] || die "could not find calendar-home-set"
  printf '%s' "$home"
}

# Turn "personal", "/remote.php/.../personal/" or a full URL into a full collection URL.
cal_url() {
  local c="$1" home
  case "$c" in
    http://*|https://*) printf '%s/' "${c%/}" ;;
    /*) printf '%s%s/' "$ORIGIN" "${c%/}" ;;
    *) home="$(cal_home)" || exit 1; printf '%s%s%s/' "$ORIGIN" "$home" "$(urlenc "${c%/}")" ;;
  esac
}

# Turn an object href (full URL, absolute path, or "calendar/file.ics") into a full URL.
obj_url() {
  local h="$1"
  case "$h" in
    http://*|https://*) printf '%s' "$h" ;;
    /*) printf '%s%s' "$ORIGIN" "$h" ;;
    */*) local home; home="$(cal_home)" || exit 1
         printf '%s%s%s/%s' "$ORIGIN" "$home" "$(urlenc "${h%%/*}")" "$(urlenc "${h#*/}")" ;;
    *) die "object must be an href like /remote.php/dav/calendars/<user>/<cal>/<file>.ics or <cal>/<file>.ics" ;;
  esac
}

# Accept 20251201, 20251201T090000Z, 2025-12-01, 2025-12-01T09:00:00Z. Must be UTC.
utc() {
  local t="${1//-/}"; t="${t//:/}"
  t="$(sed -E 's/\.[0-9]+Z$/Z/' <<<"$t")"
  if [[ "$t" =~ ^[0-9]{8}$ ]]; then printf '%sT000000Z' "$t"
  elif [[ "$t" =~ ^[0-9]{8}T[0-9]{6}Z$ ]]; then printf '%s' "$t"
  else die "time '$1' must be UTC: YYYYMMDD, YYYYMMDDTHHMMSSZ or YYYY-MM-DDTHH:MM:SSZ"; fi
}

# Read iCalendar from a file or "-" (stdin), normalise line endings to CRLF.
read_ics() {
  local src="$1"
  if [[ "$src" == "-" ]]; then cat >"$TMP/in.ics"; else [[ -f "$src" ]] || die "no such file: $src"; cat "$src" >"$TMP/in.ics"; fi
  sed -e 's/\r$//' -e 's/$/\r/' "$TMP/in.ics" >"$TMP/put.ics"
  grep -q '^BEGIN:VCALENDAR' "$TMP/put.ics" || die "input is not iCalendar (missing BEGIN:VCALENDAR)"
  grep -q '^UID:' "$TMP/put.ics" || die "input has no UID property"
  if grep -q '^METHOD:' "$TMP/put.ics"; then die "remove the METHOD property: calendar objects stored via CalDAV must not have one (RFC 4791 4.1)"; fi
}

summarize() { # mode [TAG]
  if have_py && [[ -f "$FORMATTER" ]]; then python3 -I "$FORMATTER" _format "$@" <"$TMP/body"; else cat "$TMP/body"; echo; fi
}

report() { # url xmlbody
  dav REPORT "$1" -H 'Depth: 1' -H 'Content-Type: application/xml; charset=utf-8' --data-binary "$2"
  check
}

NS='xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"'

now_utc() { date -u +%Y%m%dT%H%M%SZ; }

# RFC 5545 TEXT escaping: \ ; , and newlines.
ical_escape() {
  local v="${1//$'\r'/}"
  v="${v//\\/\\\\}"; v="${v//;/\\;}"; v="${v//,/\\,}"; v="${v//$'\n'/\\n}"
  printf '%s' "$v"
}

new_uuid() {
  if [[ -r /proc/sys/kernel/random/uuid ]]; then cat /proc/sys/kernel/random/uuid
  elif command -v uuidgen >/dev/null 2>&1; then uuidgen | tr 'A-Z' 'a-z'
  else od -An -N16 -tx1 /dev/urandom | tr -d ' \n' | sed -E 's/^(.{8})(.{4}).(.{3}).(.{3})(.{12})$/\1-\2-4\3-a\4-\5/'; fi
}

# Fold long content lines at 75 octets without splitting UTF-8 characters (RFC 5545 3.1); LF in, CRLF out.
fold_ics() {
  LC_ALL=C awk '{
    s = $0; lim = 75; out = ""
    while (length(s) > lim) {
      cut = lim
      while (cut > 1) { c = substr(s, cut + 1, 1); if (c < "\200" || c > "\277") break; cut-- }
      out = out substr(s, 1, cut) "\r\n "; s = substr(s, cut + 1); lim = 74
    }
    printf "%s%s\r\n", out, s
  }'
}

# --due value -> DUE content line (date, UTC time, or local time with --tz).
due_prop() { # VALUE [TZ]
  local t="${1//-/}" tz="${2:-}"; t="${t//:/}"
  if [[ "$t" =~ ^[0-9]{8}$ ]]; then
    [[ -z "$tz" ]] || die "--tz needs a time, not just a date"
    printf 'DUE;VALUE=DATE:%s' "$t"
  elif [[ -n "$tz" ]]; then
    [[ "$t" =~ ^([0-9]{8}T[0-9]{4})([0-9]{2})?$ ]] || die "--due '$1' with --tz must be a local time like 2026-12-05T17:00"
    local hm="${BASH_REMATCH[1]}" sec="${BASH_REMATCH[2]:-00}"
    [[ "$tz" =~ ^[A-Za-z0-9_+/-]+$ ]] || die "--tz '$tz' must be an IANA zone like Europe/Paris"
    printf 'DUE;TZID=%s:%s%s' "$tz" "$hm" "$sec"
  else
    [[ "$t" =~ ^[0-9]{8}T[0-9]{4}Z$ ]] && t="${t%Z}00Z"
    local u; u="$(utc "$t")" || exit 2
    printf 'DUE:%s' "$u"
  fi
}

# 20261202T000000Z -> 20261201T235959Z (plain arithmetic: GNU and BSD date differ).
one_second_before() {
  local y=$((10#${1:0:4})) mo=$((10#${1:4:2})) d=$((10#${1:6:2})) secs dim
  secs=$(( 10#${1:9:2} * 3600 + 10#${1:11:2} * 60 + 10#${1:13:2} - 1 ))
  if (( secs < 0 )); then
    secs=86399; d=$((d - 1))
    if (( d == 0 )); then
      mo=$((mo - 1)); (( mo == 0 )) && { mo=12; y=$((y - 1)); }
      case $mo in 4|6|9|11) dim=30 ;; 2) dim=28; (( (y % 4 == 0 && y % 100 != 0) || y % 400 == 0 )) && dim=29 ;; *) dim=31 ;; esac
      d=$dim
    fi
  fi
  printf '%04d%02d%02dT%02d%02d%02dZ' "$y" "$mo" "$d" $((secs / 3600)) $((secs % 3600 / 60)) $((secs % 60))
}

uid_filter() { # UID COMPONENT
  printf '<c:comp-filter name="%s"><c:prop-filter name="UID"><c:text-match collation="i;octet">%s</c:text-match></c:prop-filter></c:comp-filter>' \
    "$2" "$(xml_escape "$1")"
}

query() { # INNER-COMP-FILTER [DATA]
  printf '<c:calendar-query %s><d:prop><d:getetag/>%s</d:prop><c:filter><c:comp-filter name="VCALENDAR">%s</c:comp-filter></c:filter></c:calendar-query>' \
    "$NS" "${2-<c:calendar-data/>}" "$1"
}

# Option values, set by main (plain variables: macOS still ships bash 3.2, which has no associative arrays).
O_DUE="" O_TZ="" O_PRIORITY="" O_PARENT="" O_TAG="" O_NOTE="" O_BEFORE=""

# ---------------------------------------------------------------- commands

cmd_discover() {
  echo "server:  $NC_URL"
  local home; home="$(cal_home)" || exit 1
  dav OPTIONS "$ORIGIN$home"; check
  echo "DAV:     $(header DAV)"
  echo "home:    $home"
  echo "tip:     export NC_CAL_HOME=$home   # skips discovery on later calls"
  echo
  NC_CAL_HOME="$home" cmd_calendars
}

cmd_calendars() {
  local home; home="$(cal_home)"
  dav PROPFIND "$ORIGIN$home" -H 'Depth: 1' -H 'Content-Type: application/xml; charset=utf-8' --data \
'<d:propfind xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:cs="http://calendarserver.org/ns/" xmlns:x="http://apple.com/ns/ical/" xmlns:oc="http://owncloud.org/ns">
 <d:prop><d:resourcetype/><d:displayname/><c:supported-calendar-component-set/><x:calendar-color/><cs:getctag/><oc:owner-principal/><d:current-user-privilege-set/></d:prop></d:propfind>'
  check
  summarize calendars
}

cmd_events() { # CAL START END [--expand]
  [[ $# -ge 3 ]] || die "usage: events CAL START END [--expand]"
  local url start end data='<c:calendar-data/>'
  url="$(cal_url "$1")"; start="$(utc "$2")"; end="$(utc "$3")"
  [[ "${4:-}" == "--expand" ]] && data="<c:calendar-data><c:expand start=\"$start\" end=\"$end\"/></c:calendar-data>"
  report "$url" "<c:calendar-query $NS><d:prop><d:getetag/>$data</d:prop>
 <c:filter><c:comp-filter name=\"VCALENDAR\"><c:comp-filter name=\"VEVENT\"><c:time-range start=\"$start\" end=\"$end\"/></c:comp-filter></c:comp-filter></c:filter></c:calendar-query>"
  summarize objects
}

cmd_todos() { # CAL [--all] [--overdue] [--before TIME] [--tag TAG]
  [[ $# -ge 1 ]] || die "usage: todos CAL [--all] [--overdue | --before TIME] [--tag TAG]"
  local url inner="" all=0 overdue=0 a end="" before="$O_BEFORE" tag="$O_TAG"
  for a in "${@:2}"; do case "$a" in --all) all=1 ;; --overdue) overdue=1 ;; esac; done
  url="$(cal_url "$1")"
  [[ $all -eq 1 ]] || inner+='<c:prop-filter name="COMPLETED"><c:is-not-defined/></c:prop-filter>'
  [[ -n "$before" && $overdue -eq 1 ]] && die "use either --overdue or --before, not both"
  if [[ -n "$before" ]]; then end="$(utc "$before")" || exit 2
  elif [[ $overdue -eq 1 ]]; then end="$(date +%Y%m%d)T000000Z"; fi
  # Nextcloud treats a prop-filter time-range end as inclusive, so "due before X" asks for X minus 1 s.
  [[ -n "$end" ]] && end="$(one_second_before "$end")"
  [[ -n "$end" ]] && inner+="<c:prop-filter name=\"DUE\"><c:time-range end=\"$end\"/></c:prop-filter>"
  [[ -n "$tag" ]] && inner+="<c:prop-filter name=\"CATEGORIES\"><c:text-match collation=\"i;unicode-casemap\">$(xml_escape "$tag")</c:text-match></c:prop-filter>"
  report "$url" "$(query "<c:comp-filter name=\"VTODO\">$inner</c:comp-filter>")"
  summarize tasks "$tag"
}

cmd_task() { # CAL "Summary" [--due ..] [--tz ..] [--priority ..] [--parent ..] [--tag ..] [--note ..]
  [[ $# -ge 2 ]] || die 'usage: task CAL "Summary" [--due DATE|TIME [--tz ZONE]] [--priority 1-9] [--parent UID] [--tag a,b] [--note TEXT]'
  local cal="$1" summary="$2" uid stamp due="" tags="" t parent="$O_PARENT" prio="$O_PRIORITY"
  [[ -n "${summary//[[:space:]]/}" ]] || die "the summary must not be empty"
  uid="$(new_uuid)"; stamp="$(now_utc)"
  if [[ -n "$O_DUE" ]]; then due="$(due_prop "$O_DUE" "$O_TZ")" || exit 2
  elif [[ -n "$O_TZ" ]]; then die "--tz only applies to --due"; fi
  [[ -z "$prio" || "$prio" =~ ^[1-9]$ ]] || die "--priority must be 1 (highest) to 9 (lowest)"
  if [[ -n "$O_TAG" ]]; then
    IFS=',' read -ra arr <<<"$O_TAG"
    for t in "${arr[@]}"; do t="$(sed -E 's/^[[:space:]]+|[[:space:]]+$//g' <<<"$t")"; [[ -n "$t" ]] && tags+="${tags:+,}$(ical_escape "$t")"; done
  fi
  if [[ -n "$parent" ]]; then
    report "$(cal_url "$cal")" "$(query "$(uid_filter "$parent" VTODO)" "")"
    grep -q 'response>' "$TMP/body" || die "no task with UID $parent in $cal; the parent must be in the same calendar"
  fi
  {
    printf '%s\n' BEGIN:VCALENDAR VERSION:2.0 "PRODID:$PRODID" BEGIN:VTODO \
      "UID:$uid" "DTSTAMP:$stamp" "CREATED:$stamp" "LAST-MODIFIED:$stamp" "SUMMARY:$(ical_escape "$summary")"
    [[ -n "$due" ]] && printf '%s\n' "$due"
    [[ -n "$prio" ]] && printf 'PRIORITY:%s\n' "$prio"
    [[ -n "$tags" ]] && printf 'CATEGORIES:%s\n' "$tags"
    [[ -n "$O_NOTE" ]] && printf 'DESCRIPTION:%s\n' "$(ical_escape "$O_NOTE")"
    [[ -n "$parent" ]] && printf 'RELATED-TO:%s\n' "$parent"
    printf '%s\n' STATUS:NEEDS-ACTION END:VTODO END:VCALENDAR
  } | fold_ics >"$TMP/task.ics"
  cmd_create "$cal" "$TMP/task.ics"
  echo "UID: $uid"
}

# Mark the master VTODO (no RECURRENCE-ID) done or open again. Only its STATUS, COMPLETED, PERCENT-COMPLETE,
# DTSTAMP and LAST-MODIFIED lines change; new ones go before the first nested component (VALARM).
# Exit codes: 3 = no VTODO, 4 = repeating task.
edit_task() { # MODE STAMP UIDFILE < ics > ics
  tr -d '\r' | awk -v mode="$1" -v stamp="$2" -v uidfile="$3" '
    { raw[++n] = $0 }
    END {
      k = 0
      for (i = 1; i <= n; i++) {
        c = substr(raw[i], 1, 1)
        if ((c == " " || c == "\t") && k > 0) { last[k] = i; val[k] = val[k] substr(raw[i], 2); continue }
        k++; first[k] = i; last[k] = i
        line = raw[i]; p = index(line, ":"); head = (p ? substr(line, 1, p - 1) : line)
        val[k] = (p ? substr(line, p + 1) : ""); q = index(head, ";"); nm[k] = toupper(q ? substr(head, 1, q - 1) : head)
      }
      depth = 0; nb = 0
      for (j = 1; j <= k; j++) {
        if (nm[j] == "BEGIN") { depth++; if (depth == 2 && toupper(val[j]) == "VTODO") bs = j }
        else if (nm[j] == "END") { if (depth == 2 && bs && toupper(val[j]) == "VTODO") { nb++; s[nb] = bs; e[nb] = j; bs = 0 } depth-- }
      }
      ms = 0
      for (b = 1; b <= nb && !ms; b++) {
        d = 0; rid = 0
        for (j = s[b] + 1; j < e[b]; j++) {
          if (nm[j] == "BEGIN") d++; else if (nm[j] == "END") d--; else if (d == 0 && nm[j] == "RECURRENCE-ID") rid = 1
        }
        if (!rid) { ms = s[b]; me = e[b] }
      }
      if (!ms) exit 3
      d = 0; ins = me
      for (j = ms + 1; j < me; j++) {
        if (nm[j] == "BEGIN") { if (d == 0 && ins == me) ins = j; d++ }
        else if (nm[j] == "END") d--
        else if (d == 0) {
          own[j] = 1
          if (nm[j] == "RRULE" || nm[j] == "RDATE") exit 4
          if (nm[j] == "UID") uid = val[j]
        }
      }
      print uid > uidfile
      if (mode == "done") add = "STATUS:COMPLETED\nCOMPLETED:" stamp "\nPERCENT-COMPLETE:100\n"
      else add = "STATUS:NEEDS-ACTION\nPERCENT-COMPLETE:0\n"
      add = add "DTSTAMP:" stamp "\nLAST-MODIFIED:" stamp "\n"
      for (j = 1; j <= k; j++) {
        if (j == ins) printf "%s", add
        if (own[j] && (nm[j] == "STATUS" || nm[j] == "COMPLETED" || nm[j] == "PERCENT-COMPLETE" || nm[j] == "DTSTAMP" || nm[j] == "LAST-MODIFIED")) continue
        for (i = first[j]; i <= last[j]; i++) print raw[i]
      }
    }' | sed 's/$/\r/'
}

set_task_state() { # MODE HREF
  local mode="$1" url etag uid rc=0
  [[ $# -ge 2 ]] || die "usage: $mode HREF"
  url="$(obj_url "$2")" || exit 2
  dav GET "$url"; check
  etag="$(header ETag)"
  edit_task "$mode" "$(now_utc)" "$TMP/uid" <"$TMP/body" >"$TMP/put.ics" || rc=$?
  [[ $rc -eq 3 ]] && die "this object has no VTODO master; it is not a task"
  [[ $rc -eq 4 ]] && die "this task repeats; completing its master would end the whole series. Edit it by hand (get/update) as described in references/icalendar.md"
  [[ $rc -eq 0 ]] || die "could not edit the task (awk exit $rc)"
  dav PUT "$url" -H "If-Match: $etag" -H 'Content-Type: text/calendar; charset=utf-8' --data-binary @"$TMP/put.ics"
  check
  if [[ "$mode" == done ]]; then echo "completed: ${url#"$ORIGIN"}"; else echo "reopened: ${url#"$ORIGIN"}"; fi
  echo "ETag: $(header ETag)"
  uid="$(cat "$TMP/uid")"
  if [[ "$mode" == done && -n "$uid" ]]; then
    report "${url%/*}/" "$(query "<c:comp-filter name=\"VTODO\"><c:prop-filter name=\"COMPLETED\"><c:is-not-defined/></c:prop-filter><c:prop-filter name=\"RELATED-TO\"><c:text-match collation=\"i;octet\">$(xml_escape "$uid")</c:text-match></c:prop-filter></c:comp-filter>")"
    if grep -q 'VTODO' "$TMP/body"; then echo "open subtasks (not changed):"; summarize tasks; fi
  fi
}

cmd_done() { set_task_state done "$@"; }
cmd_reopen() { set_task_state reopen "$@"; }

cmd_search() { # CAL TEXT [PROPERTY] [COMPONENT]
  [[ $# -ge 2 ]] || die "usage: search CAL TEXT [PROPERTY=SUMMARY] [COMPONENT=VEVENT]"
  local url text prop="${3:-SUMMARY}" comp="${4:-VEVENT}"
  url="$(cal_url "$1")"; text="$(xml_escape "$2")"
  report "$url" "<c:calendar-query $NS><d:prop><d:getetag/><c:calendar-data/></d:prop>
 <c:filter><c:comp-filter name=\"VCALENDAR\"><c:comp-filter name=\"$comp\"><c:prop-filter name=\"$prop\">
 <c:text-match collation=\"i;unicode-casemap\">$text</c:text-match></c:prop-filter></c:comp-filter></c:comp-filter></c:filter></c:calendar-query>"
  summarize objects
}

cmd_uid() { # CAL UID [COMPONENT]
  [[ $# -ge 2 ]] || die "usage: uid CAL UID [COMPONENT=VEVENT]"
  local url comp="${3:-VEVENT}"
  url="$(cal_url "$1")"
  report "$url" "$(query "$(uid_filter "$2" "$comp")")"
  summarize objects
}

cmd_get() { # HREF
  [[ $# -ge 1 ]] || die "usage: get HREF"
  dav GET "$(obj_url "$1")"; check
  echo "ETag: $(header ETag)"
  echo
  tr -d '\r' <"$TMP/body"
}

cmd_create() { # CAL FILE|-
  [[ $# -ge 2 ]] || die "usage: create CAL FILE|-   (iCalendar with exactly one UID)"
  read_ics "$2"
  local uid name url
  uid="$(grep -m1 '^UID:' "$TMP/put.ics" | cut -d: -f2- | tr -d '\r')"
  # Resource name: the UID if it is filename-safe, otherwise a random name (never leak event data in URLs).
  if [[ "$uid" =~ ^[A-Za-z0-9._@-]{1,200}$ ]]; then name="$uid.ics"
  else name="$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n').ics"; fi
  url="$(cal_url "$1")$(urlenc "$name")"
  dav PUT "$url" -H 'If-None-Match: *' -H 'Content-Type: text/calendar; charset=utf-8' --data-binary @"$TMP/put.ics"
  check
  echo "created: ${url#"$ORIGIN"}"
  echo "ETag: $(header ETag)"
}

cmd_update() { # HREF FILE|- ETAG|--force
  [[ $# -ge 3 ]] || die "usage: update HREF FILE|- ETAG   (or --force instead of ETAG to overwrite blindly)"
  read_ics "$2"
  local url cond=()
  url="$(obj_url "$1")"
  if [[ "$3" == "--force" ]]; then cond=(); else cond=(-H "If-Match: $3"); fi
  dav PUT "$url" "${cond[@]}" -H 'Content-Type: text/calendar; charset=utf-8' --data-binary @"$TMP/put.ics"
  check
  echo "updated: ${url#"$ORIGIN"}"
  echo "ETag: $(header ETag)"
}

cmd_delete() { # HREF [ETAG]
  [[ $# -ge 1 ]] || die "usage: delete HREF [ETAG]"
  local url cond=()
  url="$(obj_url "$1")"
  [[ -n "${2:-}" ]] && cond=(-H "If-Match: $2")
  dav DELETE "$url" "${cond[@]}"; check
  echo "deleted: ${url#"$ORIGIN"}"
}

cmd_mkcal() { # SLUG "Display name" [COMPONENTS] [COLOR]
  [[ $# -ge 2 ]] || die "usage: mkcal SLUG \"Display name\" [VEVENT,VTODO] [#RRGGBB]"
  local url comps="${3:-VEVENT,VTODO}" color="${4:-}" compxml="" c colorxml=""
  [[ "$1" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || die "SLUG must be lowercase letters, digits, - or _"
  url="$(cal_url "$1")"
  IFS=',' read -ra arr <<<"$comps"
  for c in "${arr[@]}"; do compxml+="<c:comp name=\"$c\"/>"; done
  [[ -n "$color" ]] && colorxml="<x:calendar-color>$(xml_escape "$color")</x:calendar-color>"
  dav MKCALENDAR "$url" -H 'Content-Type: application/xml; charset=utf-8' --data-binary \
"<c:mkcalendar $NS xmlns:x=\"http://apple.com/ns/ical/\"><d:set><d:prop>
 <d:displayname>$(xml_escape "$2")</d:displayname>
 <c:supported-calendar-component-set>$compxml</c:supported-calendar-component-set>$colorxml
 </d:prop></d:set></c:mkcalendar>"
  check
  echo "created calendar: ${url#"$ORIGIN"}"
}

cmd_rename() { # CAL "New name"
  [[ $# -ge 2 ]] || die "usage: rename CAL \"New display name\""
  dav PROPPATCH "$(cal_url "$1")" -H 'Content-Type: application/xml; charset=utf-8' --data-binary \
"<d:propertyupdate xmlns:d=\"DAV:\"><d:set><d:prop><d:displayname>$(xml_escape "$2")</d:displayname></d:prop></d:set></d:propertyupdate>"
  check
  grep -q 'HTTP/1.1 200' "$TMP/body" || { sed 's/></>\n</g' "$TMP/body" >&2; exit 1; }
  echo "renamed"
}

cmd_rmcal() { # CAL --yes
  [[ $# -ge 2 && "$2" == "--yes" ]] || die "usage: rmcal CAL --yes   (deletes the whole calendar; Nextcloud keeps it in the trash bin for a while)"
  local url; url="$(cal_url "$1")"
  dav DELETE "$url"; check
  echo "deleted calendar: ${url#"$ORIGIN"}"
}

cmd_trash() { # list deleted calendars and objects (Nextcloud trash bin)
  local home; home="$(cal_home)" || exit 1
  dav PROPFIND "$ORIGIN$home" -H 'Depth: 1' -H 'Content-Type: application/xml; charset=utf-8' --data \
'<d:propfind xmlns:d="DAV:" xmlns:nc="http://nextcloud.com/ns"><d:prop><d:resourcetype/><d:displayname/><nc:deleted-at/></d:prop></d:propfind>'
  check
  echo "# deleted calendars"
  summarize deleted-calendars
  report "$ORIGIN${home}trashbin/objects/" \
'<c:calendar-query xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:nc="http://nextcloud.com/ns">
 <d:prop><d:getetag/><nc:calendar-uri/><nc:deleted-at/><c:calendar-data/></d:prop>
 <c:filter><c:comp-filter name="VCALENDAR"/></c:filter></c:calendar-query>'
  echo "# deleted objects"
  summarize objects
}

cmd_restore() { # HREF from `trash`
  [[ $# -ge 1 ]] || die "usage: restore HREF   (a deleted calendar or trashbin/objects/... href from 'trash')"
  local home url name
  home="$(cal_home)" || exit 1
  url="$(obj_url "$1")"; url="${url%/}"; name="${url##*/}"
  dav MOVE "$url" -H "Destination: $ORIGIN${home}trashbin/restore/$name"; check
  echo "restored: $name"
}

sharee_href() { # bob -> principal:principals/users/bob ; group:team -> principal:principals/groups/team
  case "$1" in
    group:*) printf 'principal:principals/groups/%s' "$(urlenc "${1#group:}")" ;;
    *) printf 'principal:principals/users/%s' "$(urlenc "$1")" ;;
  esac
}

share_request() { # CAL INNER-XML
  local url; url="$(cal_url "$1")" || exit 1
  dav POST "$url" -H 'Content-Type: application/xml; charset=utf-8' --data-binary \
    "<o:share xmlns:d=\"DAV:\" xmlns:o=\"http://owncloud.org/ns\">$2</o:share>"
  check
}

cmd_share() { # CAL USER [rw|ro]
  [[ $# -ge 2 ]] || die "usage: share CAL USER|group:NAME [rw|ro]   (only the calendar's owner can share)"
  local access="${3:-rw}" rw=""
  [[ "$access" == rw || "$access" == ro ]] || die "access must be rw or ro"
  [[ "$access" == rw ]] && rw="<o:read-write/>"
  share_request "$1" "<o:set><d:href>$(xml_escape "$(sharee_href "$2")")</d:href>$rw</o:set>"
  echo "shared $1 with $2 ($access)"
}

cmd_unshare() { # CAL USER
  [[ $# -ge 2 ]] || die "usage: unshare CAL USER|group:NAME"
  share_request "$1" "<o:remove><d:href>$(xml_escape "$(sharee_href "$2")")</d:href></o:remove>"
  echo "unshared $1 from $2"
}

cmd_sharees() { # CAL
  [[ $# -ge 1 ]] || die "usage: sharees CAL"
  local url; url="$(cal_url "$1")" || exit 1
  dav PROPFIND "$url" -H 'Depth: 0' -H 'Content-Type: application/xml; charset=utf-8' --data \
    '<d:propfind xmlns:d="DAV:" xmlns:o="http://owncloud.org/ns"><d:prop><o:invite/></d:prop></d:propfind>'
  check
  summarize sharees
}

cmd_freebusy() { # CAL START END
  [[ $# -ge 3 ]] || die "usage: freebusy CAL START END"
  local url start end
  url="$(cal_url "$1")"; start="$(utc "$2")"; end="$(utc "$3")"
  report "$url" "<c:free-busy-query $NS><c:time-range start=\"$start\" end=\"$end\"/></c:free-busy-query>"
  tr -d '\r' <"$TMP/body"
}

cmd_report() { # CAL FILE|-  raw REPORT body (calendar-query, calendar-multiget, ...)
  [[ $# -ge 2 ]] || die "usage: report CAL FILE|-   (XML REPORT body)"
  local body
  if [[ "$2" == "-" ]]; then body="$(cat)"; else body="$(cat "$2")"; fi
  report "$(cal_url "$1")" "$body"
  if grep -q 'calendar-data' "$TMP/body"; then summarize objects; else cat "$TMP/body"; echo; fi
}

usage() {
  cat <<'EOF'
caldav.sh [--raw] COMMAND [ARGS]       (env: NC_URL, NC_USER, NC_PASS, optional NC_CAL_HOME)

  discover                          server capabilities, calendar home, calendar list
  calendars                         list calendars (slug, name, components, access)
  events CAL START END [--expand]   events overlapping [START, END) in UTC; --expand splits recurrences
  todos CAL [OPTIONS]               open tasks as a table, subtasks nested under parents
                                      --all (include completed) --overdue (due before today)
                                      --before TIME (due before) --tag TAG (exact category)
  task CAL "Summary" [OPTIONS]      create a task: --due DATE|TIME [--tz ZONE] --priority 1-9
                                      --parent UID --tag a,b --note TEXT
  done HREF                         mark a task completed (keeps everything else; If-Match)
  reopen HREF                       mark a completed task as open again
  search CAL TEXT [PROP] [COMP]     substring match, default PROP=SUMMARY COMP=VEVENT
  uid CAL UID [COMP]                find the object holding a UID
  get HREF                          print ETag and iCalendar of one object
  create CAL FILE|-                 store a new object (If-None-Match: *)
  update HREF FILE|- ETAG|--force   replace an object (If-Match: ETAG)
  delete HREF [ETAG]                delete an object
  mkcal SLUG "Name" [COMPS] [COLOR] create a calendar, COMPS like VEVENT,VTODO
  rename CAL "Name"                 change a calendar's display name
  rmcal CAL --yes                   delete your calendar (to trash); on a shared one, leave the share
  trash                             list deleted calendars and objects
  restore HREF                      restore a calendar or object listed by 'trash'
  share CAL USER|group:NAME [rw|ro] share your calendar (default rw)
  unshare CAL USER|group:NAME       stop sharing it
  sharees CAL                       who it is shared with
  freebusy CAL START END            busy periods (VFREEBUSY) for a calendar
  report CAL FILE|-                 send a custom REPORT XML body (Depth: 1)
  version                           print the skill version (no credentials needed)

CAL is a slug ("personal"), a path, or a URL. HREF is the path printed by events/todos/search.
Times: 20251201, 20251201T090000Z or 2025-12-01T09:00:00Z (UTC). --raw prints server XML.
task --due also takes a date (2025-12-05 = all day) or a local time with --tz Europe/Paris.
EOF
}

main() {
  if [[ "${1:-}" == "--raw" ]]; then RAW=1; shift; fi
  local cmd="${1:-help}"; shift || true
  case "$cmd" in
    help|-h|--help) usage; exit 0 ;;
    version|--version) printf 'nextcloud-caldav %s (curl)\n' "$VERSION"; exit 0 ;;
  esac
  need_env
  local pos=()
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --due|--tz|--priority|--parent|--tag|--note|--before)
        [[ $# -ge 2 ]] || die "$1 needs a value"
        case "$1" in
          --due) O_DUE="$2" ;; --tz) O_TZ="$2" ;; --priority) O_PRIORITY="$2" ;; --parent) O_PARENT="$2" ;;
          --tag) O_TAG="$2" ;; --note) O_NOTE="$2" ;; --before) O_BEFORE="$2" ;;
        esac
        shift 2 ;;
      *) pos+=("$1"); shift ;;
    esac
  done
  set -- ${pos[@]+"${pos[@]}"}
  case "$cmd" in
    discover|calendars|events|todos|task|done|reopen|search|uid|get|create|update|delete|mkcal|rename|rmcal|trash|restore|share|unshare|sharees|freebusy|report)
      "cmd_$cmd" "$@" ;;
    *) usage >&2; exit 2 ;;
  esac
}

main "$@"
