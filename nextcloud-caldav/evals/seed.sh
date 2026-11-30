#!/usr/bin/env bash
# Seed the shared "Team" calendar the eval cases expect.
# Usage: NC_URL=... ALICE_USER=... ALICE_PASS=... BOB_USER=... CAROL_USER=... evals/seed.sh
# Alice owns calendar "team" (VEVENT,VTODO) and shares it read-write with Bob and Carol.
set -euo pipefail
: "${NC_URL:?}" "${ALICE_USER:?}" "${ALICE_PASS:?}" "${BOB_USER:?}" "${CAROL_USER:?}"
CALDAV="python3 $(cd "$(dirname "$0")/.." && pwd)/scripts/caldav.py"
export NC_USER="$ALICE_USER" NC_PASS="$ALICE_PASS"
unset NC_CAL_HOME

$CALDAV mkcal team "Team" VEVENT,VTODO '#0082C9' >/dev/null
$CALDAV share team "$BOB_USER" rw >/dev/null
$CALDAV share team "$CAROL_USER" rw >/dev/null

put() { $CALDAV create team - >/dev/null; }

# Weekly team sync on Tuesdays 10:00 London; Dec 8 moved to 14:00, Dec 15 cancelled.
put <<'EOF'
BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//eval-seed//EN
BEGIN:VEVENT
UID:team-sync-2026@example.com
DTSTAMP:20261120T090000Z
DTSTART;TZID=Europe/London:20261201T100000
DTEND;TZID=Europe/London:20261201T110000
RRULE:FREQ=WEEKLY;COUNT=6
EXDATE;TZID=Europe/London:20261215T100000
SUMMARY:Team sync
LOCATION:Room 3
END:VEVENT
BEGIN:VEVENT
UID:team-sync-2026@example.com
DTSTAMP:20261120T090000Z
RECURRENCE-ID;TZID=Europe/London:20261208T100000
DTSTART;TZID=Europe/London:20261208T140000
DTEND;TZID=Europe/London:20261208T150000
SUMMARY:Team sync
LOCATION:Room 3
SEQUENCE:1
END:VEVENT
END:VCALENDAR
EOF

put <<'EOF'
BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//eval-seed//EN
BEGIN:VEVENT
UID:client-call-2026-12@example.com
DTSTAMP:20261120T090000Z
DTSTART;TZID=Europe/London:20261210T093000
DTEND;TZID=Europe/London:20261210T101500
SUMMARY:Client call - Acme
DESCRIPTION:Quarterly review with Acme. Dial-in in the invite.
LOCATION:Meeting room 1\, 2nd floor
X-CLIENT-REF:4471
END:VEVENT
END:VCALENDAR
EOF

put <<'EOF'
BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//eval-seed//EN
BEGIN:VEVENT
UID:office-closed-2026@example.com
DTSTAMP:20261120T090000Z
DTSTART;VALUE=DATE:20261219
DTEND;VALUE=DATE:20261222
SUMMARY:Office closed
TRANSP:TRANSPARENT
END:VEVENT
END:VCALENDAR
EOF

put <<'EOF'
BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//eval-seed//EN
BEGIN:VEVENT
UID:quarterly-planning-2026@example.com
DTSTAMP:20261101T090000Z
DTSTART;TZID=Europe/London:20261120T150000
DTEND;TZID=Europe/London:20261120T160000
SUMMARY:Quarterly planning
END:VEVENT
END:VCALENDAR
EOF

put <<'EOF'
BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//eval-seed//EN
BEGIN:VTODO
UID:task-expenses@example.com
DTSTAMP:20261120T090000Z
SUMMARY:Submit expense report
DUE;VALUE=DATE:20261204
STATUS:NEEDS-ACTION
END:VTODO
END:VCALENDAR
EOF

put <<'EOF'
BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//eval-seed//EN
BEGIN:VTODO
UID:task-ink@example.com
DTSTAMP:20261120T090000Z
SUMMARY:Buy printer ink
STATUS:NEEDS-ACTION
END:VTODO
END:VCALENDAR
EOF

echo "seeded team calendar of $ALICE_USER, shared rw with $BOB_USER and $CAROL_USER"
