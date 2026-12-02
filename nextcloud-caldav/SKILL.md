---
name: nextcloud-caldav
description: Read and change a Nextcloud calendar over CalDAV using a bundled Python (standard library only) or curl client - list calendars, find events in a date range, search, create, reschedule, cancel or delete events, manage tasks/to-dos (open or overdue lists, due dates, priorities, tags, subtasks, done/reopen), create, rename, delete or share calendars (read-write or read-only, with users or groups), work in calendars other people shared with you, and restore deleted items from the trash bin. Use this whenever the user wants anything done in their Nextcloud calendar or tasks ("what's on my calendar next week", "book a meeting Tuesday at 3", "move my dentist appointment", "mark the report task done", "what's overdue?", "add a subtask under the party task", "share the team calendar with Bob and Carol"), or mentions CalDAV, remote.php/dav, .ics objects on a Nextcloud server, or automating a Nextcloud calendar from a script, even if they don't say "CalDAV" or "curl".
compatibility: Needs network access to the Nextcloud server and Python 3.8+ (standard library only, scripts/caldav.py). Falls back to bash + curl (scripts/caldav.sh) where Python is missing. Works in any agent harness that can run shell commands.
metadata: {
  "openclaw": {
    "emoji": "📅",
    "homepage": "https://github.com/petzah/ai-skills/tree/main/nextcloud-caldav",
    "primaryEnv": "NC_PASS",
    "requires": {"env": ["NC_URL", "NC_USER", "NC_PASS"], "anyBins": ["python3", "curl"]},
    "envVars": [
      {"name": "NC_URL", "required": true, "description": "Nextcloud server root, e.g. https://cloud.example.com (no /remote.php path)"},
      {"name": "NC_USER", "required": true, "description": "Nextcloud login name"},
      {"name": "NC_PASS", "required": true, "description": "Nextcloud app password (Settings > Security > Devices & sessions), not the login password"},
      {"name": "NC_CAL_HOME", "required": false, "description": "Calendar home path printed by discover; optional, saves two discovery requests per call"}
    ]
  }
}
---

# Nextcloud calendar via CalDAV

Nextcloud serves calendars over CalDAV (RFC 4791): a calendar is a WebDAV collection, and each event or task is one `.ics` file inside it. Everything below is plain HTTP.

**Pick the tool once, at the start:**

1. **`python3 scripts/caldav.py`** is the preferred tool. Use it whenever `python3 --version` reports 3.8 or newer (on Windows, try `python` or `py -3`). It needs only the standard library and gives the most robust XML handling.
2. **`scripts/caldav.sh`** is the fallback when Python isn't available. It needs bash + curl, takes exactly the same commands and prints the same output.
3. **Raw curl** from `references/raw-curl.md` is for when neither script can run, or for a request the scripts don't cover.

The examples below use `python3 scripts/caldav.py`. With the fallback, replace that with `scripts/caldav.sh` and everything else stays the same.

## 1. Connect

Both scripts read credentials from the environment so they never appear in arguments or logs:

```bash
export NC_URL="https://cloud.example.com"   # server root, no /remote.php path
export NC_USER="alice"                      # login name
export NC_PASS="xxxxx-xxxxx-xxxxx-xxxxx-xxxxx"  # app password
```

- Ask the user for an **app password** (Nextcloud → Settings → Security → Devices & sessions → "Create new app password"). Their normal password fails once two-factor login is enabled, and an app password can be revoked on its own.
- If the variables are already set (for example by the harness: OpenClaw injects them from its skill config), use them as they are and don't ask for credentials.
- Never print or echo `NC_PASS`. Don't write it into files you create, and don't repeat it back in chat.
- Several 401s in a row make Nextcloud throttle the client's IP for a while. After one 401, stop and check the credentials with the user before trying again.

Then run discovery once:

```bash
python3 scripts/caldav.py discover
```

This prints the server's capabilities, the calendar home and the calendars. It also prints an `export NC_CAL_HOME=...` line. Set it, because every later call then skips two discovery requests. The calendar home is derived from the user's **principal**. On LDAP or email logins the user ID in the path can differ from the login name, which is why the script discovers it rather than guessing.

**No calendars listed?** Nextcloud only creates the default `personal` calendar the first time someone logs in to the web UI. A user who has only used CalDAV may have none. Create one with `python3 scripts/caldav.py mkcal personal "Personal"` (ask the user first).

## 2. URL layout

| What | Path |
|---|---|
| DAV root | `/remote.php/dav/` (`/.well-known/caldav` redirects here) |
| Principal | `/remote.php/dav/principals/users/<uid>/` |
| Calendar home | `/remote.php/dav/calendars/<uid>/` |
| A calendar | `/remote.php/dav/calendars/<uid>/<slug>/` |
| An event/task | `/remote.php/dav/calendars/<uid>/<slug>/<name>.ics` |
| Trash bin | `/remote.php/dav/calendars/<uid>/trashbin/` |

The home also contains `inbox/`, `outbox/` and `trashbin/`. These aren't calendars, and `calendars` hides them. Calendars shared with the user appear in the user's own home with a slug like `team_shared_by_bob`. Their ACCESS column says `ro` when the user can't write to them.

## 3. Commands

These work the same with `scripts/caldav.sh`.

```
python3 scripts/caldav.py calendars                         # SLUG NAME COMPONENTS ACCESS COLOR HREF
python3 scripts/caldav.py events CAL START END [--expand]   # events overlapping [START, END)
python3 scripts/caldav.py todos CAL [--all] [--overdue | --before TIME] [--tag TAG]   # task table
python3 scripts/caldav.py task CAL "Summary" [--due D] [--tz ZONE] [--priority 1-9] [--parent UID] [--tag a,b] [--note TEXT]
python3 scripts/caldav.py done HREF | reopen HREF         # complete / reopen a task safely
python3 scripts/caldav.py search CAL TEXT [PROP] [COMP]     # substring match, case-insensitive
python3 scripts/caldav.py uid CAL UID [COMP]                # find the object holding a UID
python3 scripts/caldav.py get HREF                          # ETag + full iCalendar
python3 scripts/caldav.py create CAL FILE|-                 # new object
python3 scripts/caldav.py update HREF FILE|- ETAG           # replace object if unchanged since ETAG
python3 scripts/caldav.py delete HREF [ETAG]
python3 scripts/caldav.py mkcal SLUG "Name" [VEVENT,VTODO] [#RRGGBB]
python3 scripts/caldav.py rename CAL "Name"
python3 scripts/caldav.py rmcal CAL --yes
python3 scripts/caldav.py trash | restore HREF
python3 scripts/caldav.py share CAL USER|group:NAME [rw|ro]   # owner only; default rw
python3 scripts/caldav.py unshare CAL USER|group:NAME
python3 scripts/caldav.py sharees CAL                       # SHAREE ACCESS NAME
python3 scripts/caldav.py version                           # skill version; needs no credentials
python3 scripts/caldav.py freebusy CAL START END
python3 scripts/caldav.py report CAL FILE|-                 # custom REPORT XML (see references/queries.md)
```

- `CAL` is a slug (`personal`), a path or a URL.
- `HREF` is the path that listings print, or `<slug>/<file>.ics`.
- `--raw` before the command prints the server's XML instead of the summary.
- A non-zero exit means the request failed. The HTTP status, the server's message and a hint go to stderr.

**Times are UTC.** Query times use `YYYYMMDD`, `YYYYMMDDTHHMMSSZ` or `YYYY-MM-DDTHH:MM:SSZ`. When the user says "tomorrow afternoon", work out their timezone (ask if unknown) and convert. The end of a range is exclusive, so a whole day is `20261201` to `20261202`.

## 4. Reading

- **Agenda for a period:** `events personal 2026-12-01 2026-12-08`. A recurring event is returned once, as its master with RRULE, if *any* occurrence overlaps the range. Add `--expand` to get one VEVENT per occurrence, in UTC, with a `RECURRENCE-ID`. Use that when you need to say what happens on which day.
- **Which calendar?** If the user doesn't name one, run `calendars` first. Query every calendar that holds VEVENTs; don't assume `personal`.
- **Tasks:** see §7.
- **Finding a specific event:** `search CAL "dentist"` matches SUMMARY by default. Pass another property as the third argument (`LOCATION`, `DESCRIPTION`) and `VTODO` as the fourth to search tasks.
- Listings show the key properties. Use `get HREF` for the full object, including description, alarms and attendees.

When you report back, convert times to the user's timezone and say which calendar each item came from.

## 5. Creating

Write a complete iCalendar object and send it with `create`. A heredoc works well:

```bash
python3 scripts/caldav.py create personal - <<'EOF'
BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//ai-skills//nextcloud-caldav//EN
BEGIN:VEVENT
UID:4f1c2a9e-8d1b-4c55-9a7e-2b8f6e0d3c11
DTSTAMP:20261130T120000Z
DTSTART;TZID=Europe/London:20261208T150000
DTEND;TZID=Europe/London:20261208T160000
SUMMARY:Project review
LOCATION:Room 2
END:VEVENT
END:VCALENDAR
EOF
```

The server enforces these rules, so follow them up front:

- **One object = one UID.** Put one event or task per object (a recurring series plus its overrides counts as one). Every UID must be unique within the calendar. Generate a fresh UUID; `uuidgen`, `cat /proc/sys/kernel/random/uuid` or `python3 -c 'import uuid;print(uuid.uuid4())'` will do.
- **Always include** `UID`, `DTSTAMP` (now, in UTC) and `DTSTART`. Use DTEND *or* DURATION, never both.
- **No `METHOD:` line.** That belongs to email invitations, and the script refuses it.
- **Use real timezones.** `TZID=Europe/Berlin` with an IANA name keeps an event at the same local time across daylight-saving changes, and Nextcloud resolves IANA names without a VTIMEZONE block. Use `...Z` UTC times only for things that really are fixed to UTC. A time with neither a TZID nor a Z is "floating" and drifts with the viewer's timezone.
- **All-day events** use `DTSTART;VALUE=DATE:20261224` and an exclusive `DTEND;VALUE=DATE:20261225`. A 3-day holiday from the 24th ends on the 27th.
- **Escape text.** In SUMMARY, DESCRIPTION and LOCATION, write `,` → `\,`, `;` → `\;`, `\` → `\\` and newline → `\n`.
- **Attendees mean invitations.** Nextcloud sends invitation emails automatically when an object has an ORGANIZER that is the user plus ATTENDEE lines. Only add attendees when the user asked to invite people.

The script derives the file name from the UID, sends `If-None-Match: *` so nothing existing is overwritten, and prints the new href and ETag. More templates (recurrence, reminders, tasks, exceptions) are in `references/icalendar.md`.

## 6. Changing and deleting

CalDAV has no partial update; you replace the whole object. ETags make that safe:

1. `get HREF`. Note the `ETag:` line and keep the full text.
2. Edit that text. Change only what the user asked for, and keep every other line: alarms, X- properties, attendees, overrides. Regenerating the object from scratch silently destroys data other apps put there.
3. Set `DTSTAMP` to now. When you change the time or date, add or increment `SEQUENCE`.
4. Run `update HREF FILE ETAG` with the file holding the edited object minus the `ETag:` header line. Use the ETag exactly as printed, quotes included (`'"abc123"'`).
5. On **412**, someone changed the object in the meantime (on shared calendars this is common, see §8). Fetch it again, re-apply the edit and retry. Don't fall back to `--force` unless the user explicitly accepts overwriting the other change.

**Recurring events:**

- To change the whole series, edit the master (the VEVENT without RECURRENCE-ID).
- To change one occurrence, add a second VEVENT with the same UID and `RECURRENCE-ID` set to that occurrence's original start (same TZID form as DTSTART), holding the new values.
- To cancel one occurrence, add an `EXDATE` (same form as DTSTART) to the master.

Both edits go in the same object; see `references/icalendar.md`.

**Deleting:** `delete HREF ETAG`. Confirm with the user before deleting anything they didn't name precisely, and before `rmcal` every time. A calendar deletion removes all its events. Deletions go to Nextcloud's trash bin, which is kept for 30 days by default. `trash` lists what's there and `restore HREF` brings items back. Mention this when you delete something, so the user knows it can be undone.

## 7. Tasks

Tasks are VTODO objects. They follow the same CalDAV rules as events and live in any calendar whose COMPONENTS include VTODO (the Nextcloud Tasks app shows them). The task commands cover the common requests without hand-written iCalendar:

```
python3 scripts/caldav.py todos team                    # open tasks
python3 scripts/caldav.py todos team --overdue          # open and due before today
python3 scripts/caldav.py todos team --before 2026-12-10 --tag party
python3 scripts/caldav.py todos team --all              # include completed ones
```

The output is a table: `DUE PRI STATUS SUMMARY TAGS HREF UID`. It's sorted by due date (undated last), and subtasks are indented under their parent with `- `. `STATUS` can say `IN-PROCESS 40%` or `(repeats)`. `--tag` matches one whole category, case-insensitively. Use the HREF for `done`/`reopen`/`get` and the UID for `--parent`.

**Creating:**

```bash
python3 scripts/caldav.py task team "Book venue" --due 2026-12-11 --priority 1 --tag party \
  --parent task-party@example.com --note "Capacity 40"
```

- `--due 2026-12-11` is a date (due that day). `--due 2026-12-11T17:00 --tz Europe/London` is a local time. `--due 2026-12-11T17:00:00Z` is UTC.
- `--priority` runs from 1 (highest) to 9 (lowest). If the user says "high", use 1; "medium" is 5 and "low" is 9.
- `--parent UID` makes it a subtask (RELATED-TO). The parent must be in the same calendar, and the script checks that it exists.
- The script escapes the text, generates the UID and prints the href, ETag and UID.

For anything else (reminders, start dates, recurrence), write the VTODO yourself with `create`. See `references/icalendar.md` §6.

**Completing and reopening:** `done HREF` sets STATUS:COMPLETED, COMPLETED and PERCENT-COMPLETE:100. `reopen HREF` removes COMPLETED and sets STATUS:NEEDS-ACTION and PERCENT-COMPLETE:0. Both fetch the task, change only those lines (plus DTSTAMP/LAST-MODIFIED), keep everything else, and save with `If-Match`. On a 412, run the command again.

- `done` lists the task's subtasks that are still open, and leaves them alone. Tell the user and ask whether those should be closed too.
- `done` refuses a **repeating** task (RRULE), because completing the master would end the whole series. To finish one occurrence, add an override as for events (§6) with `STATUS:COMPLETED`, or ask the user what they intend.
- Deleting a parent task leaves its subtasks in place, so they show up as top-level tasks. Ask whether they should go too.
- To find a task by name, use `todos` (or `search CAL "text" SUMMARY VTODO`) and match the SUMMARY. If several tasks match, ask which one.

## 8. Shared calendars

A calendar can be shared with other users or groups, read-write (`rw`) or read-only (`ro`). Everyone then works on the *same* events. Owner and sharees use the same commands; only the paths differ.

**Sharing (owner only):**

- `share team bob` gives bob read-write access.
- `share team group:planners ro` gives a whole group read-only access.
- `sharees team` shows who has access.
- `unshare team bob` takes it away.

A sharee who tries to share further gets 403.

**Finding it as a sharee:** the calendar appears in the sharee's own home as `<slug>_shared_by_<owner>`, e.g. `team_shared_by_alice`. Its NAME gets the owner's display name appended, and `calendars` marks it `(shared by alice)`. Use that slug. The object file names are the same for everyone, but each user's href starts with their own home: `/calendars/bob/team_shared_by_alice/x.ics` and `/calendars/alice/team/x.ics` are the same event.

**Check ACCESS before writing.** On an `ro` calendar every PUT or DELETE fails, and Nextcloud reports it as **404 "Calendar … could not be found"**, not 403, even though reading works. If you get that 404 on a calendar you just read, it's a permissions problem. Tell the user rather than retrying.

**Concurrent edits are normal here.** Another user may change an event between your `get` and `update`. ETags are the same in every user's view, so the update/412 cycle in §6 protects you across users. On a 412, fetch again, re-apply only your change on top of theirs, and retry. Never overwrite another person's edit with `--force`.

**What changes for whom:**

| Action by a sharee | Effect |
|---|---|
| create / update / delete an event (rw) | Visible to the owner and all sharees immediately |
| delete an event | It goes to the **owner's** trash bin. Only the owner can `restore` it |
| `rename` | Changes only that sharee's own label for the calendar |
| `rmcal` | Only **leaves the share**: the sharee loses access, while the calendar, its events and the other sharees are untouched. The owner can share it again. |

When the owner runs `rmcal`, the calendar is deleted for everyone and goes to the owner's trash. Confirm that with the user explicitly when the calendar has sharees (`sharees CAL`).

When acting for several users (e.g. "Bob adds X, Carol moves Y"), run each step with that user's own `NC_USER`/`NC_PASS` and their own slug. Unset `NC_CAL_HOME` between users, or set it to that user's home. Otherwise requests go to the wrong user's paths.

## 9. Errors

| Status | Meaning on Nextcloud | What to do |
|---|---|---|
| 401 | Bad user or app password | Stop and check credentials (repeated failures cause throttling) |
| 403 + `supported-calendar-component` | Wrong type for this calendar, e.g. a VEVENT in a tasks-only calendar | Pick a calendar whose COMPONENTS include it |
| 400 "uid already exists" | Another object in this calendar has that UID | `uid CAL UID` to find it and update that object instead |
| 404 | Wrong href or calendar slug, **or** a write to a read-only shared calendar | List again and use the printed href; check ACCESS (§8) |
| 403 on `share`/`unshare` | You aren't the calendar's owner | Ask the owner to change the sharing |
| 412 | ETag no longer matches, or `create` hit an existing name | Fetch again and retry (see §6). For `done`/`reopen`, run the command again |
| 415 / 400 on PUT | Malformed iCalendar | Check BEGIN/END pairs, required properties and escaping |
| 207 on `mkcal` | One property was rejected, so nothing was created | Read the per-property status in `--raw` output |

## 10. Without the scripts

If the harness can't run either script, or you need something they don't cover, use curl directly. `references/raw-curl.md` has every request with headers and bodies. The core pattern is:

```bash
curl -sS -u "$NC_USER:$NC_PASS" -X REPORT -H 'Depth: 1' \
  -H 'Content-Type: application/xml; charset=utf-8' \
  "$NC_URL/remote.php/dav/calendars/$NC_USER/personal/" --data-binary @query.xml
```

`references/queries.md` has the calendar-query filters: time ranges, text, UID, tasks, alarms and expansion.
