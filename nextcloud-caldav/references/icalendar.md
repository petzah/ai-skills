# iCalendar templates for CalDAV (RFC 5545)

Copy a template, give it a fresh UID and the current DTSTAMP, and send it with `caldav.sh create`. The script converts line endings to CRLF.

## Contents
1. Timed event in a timezone
2. All-day and multi-day events
3. Recurring events (RRULE)
4. Changing or cancelling one occurrence
5. Reminders (VALARM)
6. Tasks (VTODO)
7. Syntax rules: escaping, folding, value forms

## 1. Timed event in a timezone

```
BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//ai-skills//nextcloud-caldav 1.1//EN
BEGIN:VEVENT
UID:0c6f3f8e-2b1d-4c1e-9d0f-6a1b2c3d4e5f
DTSTAMP:20261130T120000Z
DTSTART;TZID=America/New_York:20261210T090000
DTEND;TZID=America/New_York:20261210T093000
SUMMARY:Standup
DESCRIPTION:Agenda:\n- blockers\n- plan
LOCATION:Zoom
STATUS:CONFIRMED
END:VEVENT
END:VCALENDAR
```

- Use DURATION instead of DTEND if you prefer (`DURATION:PT30M`, `PT1H30M`, `P1D`), but never both.
- Nextcloud accepts IANA TZIDs without a VTIMEZONE block and computes the offsets correctly, including across daylight-saving changes. Other servers may require the VTIMEZONE. When you edit an existing object, keep any VTIMEZONE blocks it already has.
- `TRANSP:TRANSPARENT` makes the event not count as busy time. The default is OPAQUE.

## 2. All-day and multi-day events

```
BEGIN:VEVENT
UID:...
DTSTAMP:20261130T120000Z
DTSTART;VALUE=DATE:20261224
DTEND;VALUE=DATE:20261227
SUMMARY:Holidays
TRANSP:TRANSPARENT
END:VEVENT
```

DTEND is exclusive: this covers the 24th, 25th and 26th. A single all-day event on the 24th has `DTEND;VALUE=DATE:20261225`.

## 3. Recurring events

Add one RRULE to the VEVENT (DTSTART is the first occurrence):

| Meaning | RRULE |
|---|---|
| Every weekday | `FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR` |
| Every 2 weeks on Tuesday | `FREQ=WEEKLY;INTERVAL=2;BYDAY=TU` |
| Monthly on the 15th, 6 times | `FREQ=MONTHLY;BYMONTHDAY=15;COUNT=6` |
| Last Friday of each month | `FREQ=MONTHLY;BYDAY=-1FR` |
| Yearly (birthday) | `FREQ=YEARLY` with an all-day DTSTART |
| Daily until a date | `FREQ=DAILY;UNTIL=20270131T235959Z` |

- COUNT and UNTIL are mutually exclusive.
- If DTSTART has a TZID, UNTIL must be in UTC (ending in `Z`).
- To end an existing series, add an UNTIL just before the first occurrence you want to drop. Don't delete the object, because that removes past occurrences too.

## 4. Changing or cancelling one occurrence

All of these go in the *same* object as the master: same UID, same `.ics` file. Fetch it, edit it, `update` it with the ETag.

**Move one occurrence.** Add an override component after the master:

```
BEGIN:VEVENT
UID:<same UID as master>
DTSTAMP:20261130T120000Z
RECURRENCE-ID;TZID=Europe/London:20261215T100000
DTSTART;TZID=Europe/London:20261215T140000
DTEND;TZID=Europe/London:20261215T150000
SUMMARY:Team sync (afternoon this week)
SEQUENCE:1
END:VEVENT
```

RECURRENCE-ID is the occurrence's *original* start, written in the same form (TZID, UTC or DATE) as the master's DTSTART. Copy the other properties from the master that should stay the same, because an override stands alone.

**Cancel one occurrence.** Add to the master VEVENT:

```
EXDATE;TZID=Europe/London:20261222T100000
```

Write several dates comma-separated, or use several EXDATE lines. If an override exists for that date, remove its VEVENT too.

## 5. Reminders

Put this inside the VEVENT or VTODO, just before its END line:

```
BEGIN:VALARM
ACTION:DISPLAY
DESCRIPTION:Reminder
TRIGGER:-PT15M
END:VALARM
```

`TRIGGER:-PT15M` fires 15 minutes before the start, `-P1D` a day before, and `TRIGGER;VALUE=DATE-TIME:20261208T080000Z` at an absolute time. For VTODOs, `TRIGGER;RELATED=END:-PT1H` fires relative to DUE.

## 6. Tasks

```
BEGIN:VCALENDAR
VERSION:2.0
PRODID:-//ai-skills//nextcloud-caldav 1.1//EN
BEGIN:VTODO
UID:...
DTSTAMP:20261130T120000Z
SUMMARY:Send the quarterly report
DUE;TZID=Europe/Paris:20261205T170000
PRIORITY:1
STATUS:NEEDS-ACTION
END:VTODO
END:VCALENDAR
```

`scripts/caldav.py task` writes this form for you. Write it by hand when you need more than it offers.

- **Due date:** `DUE;VALUE=DATE:20261205` is a date only. A VTODO may have `DTSTART` (when work starts) plus either `DUE` or `DURATION`, but never both. When DTSTART and DUE are both present, they must be the same value type (both dates or both date-times).
- **Priority:** runs from 1 (highest) to 9 (lowest); 0 or absent means undefined. The Nextcloud Tasks app treats 1-4 as high, 5 as medium and 6-9 as low.
- **Subtask:** `RELATED-TO:<parent UID>` in the child. RELTYPE defaults to PARENT, which is how the Nextcloud Tasks app nests tasks. Put the parent and child in the same calendar. Deleting a parent doesn't delete its children on the server.
- **Tags:** `CATEGORIES:work,urgent`. It's one property with comma-separated values, and the Tasks app shows them as tags. Escape a comma inside a tag as `\,`.
- **Reminder:** a VALARM with `TRIGGER;RELATED=END:-PT1H` fires an hour before DUE (see §5).
- **Repeating task:** `RRULE` needs `DTSTART`. Completing one occurrence means adding an override VTODO with `RECURRENCE-ID` (the occurrence's DTSTART) and `STATUS:COMPLETED`, as for events in §4. Setting COMPLETED on the master ends the series, which is why `done` refuses repeating tasks.

**Status values:**

| State | Lines |
|---|---|
| Open | `STATUS:NEEDS-ACTION` (PERCENT-COMPLETE absent or 0) |
| In progress | `STATUS:IN-PROCESS` and `PERCENT-COMPLETE:40` |
| Done | `STATUS:COMPLETED`, `COMPLETED:20261204T163000Z` (UTC, required to be UTC) and `PERCENT-COMPLETE:100` |
| Cancelled | `STATUS:CANCELLED` |

`done`/`reopen` switch between the first and third rows. Listings treat a task as open while it has no COMPLETED property.

## 7. Syntax rules

- **Lines:** each property is `NAME;PARAM=value:VALUE`. Names are case-insensitive, but write them in upper case.
- **Escaping in TEXT values** (SUMMARY, DESCRIPTION, LOCATION, COMMENT): `\\` for a backslash, `\,` for a comma, `\;` for a semicolon, and `\n` for a line break. Don't escape colons.
- **Parameter values** containing `:`, `;` or `,` go in double quotes: `ATTENDEE;CN="Doe, Jane":mailto:jane@example.com`.
- **Folding:** lines longer than 75 octets should be folded as CRLF plus one space. Servers accept unfolded long lines too, and reading code must unfold before parsing.
- **Date-time forms:**
  - `20261201T100000Z` is UTC.
  - `DTSTART;TZID=Europe/Rome:20261201T100000` is local time in that zone.
  - `20261201T100000` with no Z and no TZID is floating time. Avoid it unless that behaviour is intended.
  - Offsets like `+0100` are never valid.
- **Required:** UID and DTSTAMP in every VEVENT and VTODO; DTSTART in every VEVENT. VERSION:2.0 and PRODID in the VCALENDAR.
- **Forbidden in CalDAV storage:** the `METHOD` property, and more than one UID per object.
- **UIDs** must be globally unique and must never change for the life of the event. Generate a UUID.
