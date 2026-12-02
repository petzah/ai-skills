# Raw curl requests for Nextcloud CalDAV

These are the same operations `caldav.sh` performs, written out for harnesses that can only run single commands, or for operations the script doesn't wrap. All of them assume:

```bash
export NC_URL=https://cloud.example.com NC_USER=alice NC_PASS=app-password
DAV="$NC_URL/remote.php/dav"
CAL="$DAV/calendars/$NC_USER/personal"     # after discovery: use the real home + slug
```

**Curl flags used throughout:**

- `-sS` stays quiet but still shows errors.
- `-i` shows response headers, which you need to read ETags.
- `-w '%{http_code}\n'` prints the status when there is no body.
- `-u "$NC_USER:$NC_PASS"` puts the password in the process list. On shared machines, pass a curl config instead: `-K <(printf 'user = "%s:%s"\n' "$NC_USER" "$NC_PASS")`, or use a `~/.netrc` entry with `--netrc`.

Always send XML with `Content-Type: application/xml; charset=utf-8` and iCalendar with `Content-Type: text/calendar; charset=utf-8`. Use `--data-binary`, not `-d`, because `-d` strips newlines.

## Contents
- Discovery
- List calendars
- Query events / tasks
- Get one object
- Create, update, delete objects
- Create, rename, delete calendars
- Sharing
- Trash bin
- Reading responses

## Discovery

```bash
# 1. Who am I? -> <d:current-user-principal><d:href>/remote.php/dav/principals/users/alice/</d:href>
curl -sS -u "$NC_USER:$NC_PASS" -X PROPFIND -H 'Depth: 0' \
  -H 'Content-Type: application/xml; charset=utf-8' "$DAV/" \
  --data-binary '<d:propfind xmlns:d="DAV:"><d:prop><d:current-user-principal/></d:prop></d:propfind>'

# 2. Where are my calendars? -> <cal:calendar-home-set><d:href>/remote.php/dav/calendars/alice/</d:href>
curl -sS -u "$NC_USER:$NC_PASS" -X PROPFIND -H 'Depth: 0' \
  -H 'Content-Type: application/xml; charset=utf-8' "$NC_URL/remote.php/dav/principals/users/alice/" \
  --data-binary '<d:propfind xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"><d:prop><c:calendar-home-set/></d:prop></d:propfind>'

# 3. Capabilities (look for calendar-access, nc-calendar-trashbin in the DAV: header)
curl -sS -i -u "$NC_USER:$NC_PASS" -X OPTIONS "$DAV/calendars/$NC_USER/" | grep -i '^dav:'
```

## List calendars

```bash
curl -sS -u "$NC_USER:$NC_PASS" -X PROPFIND -H 'Depth: 1' \
  -H 'Content-Type: application/xml; charset=utf-8' "$DAV/calendars/$NC_USER/" --data-binary '
<d:propfind xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:x="http://apple.com/ns/ical/">
  <d:prop><d:resourcetype/><d:displayname/><c:supported-calendar-component-set/>
          <x:calendar-color/><d:current-user-privilege-set/></d:prop>
</d:propfind>'
```

Keep the responses whose `<d:resourcetype>` contains `<cal:calendar/>`. A calendar is read-only for you if its `current-user-privilege-set` lacks `<d:write/>` (or `<d:all/>`).

## Query events / tasks

```bash
curl -sS -u "$NC_USER:$NC_PASS" -X REPORT -H 'Depth: 1' \
  -H 'Content-Type: application/xml; charset=utf-8' "$CAL/" --data-binary '
<c:calendar-query xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
  <d:prop><d:getetag/><c:calendar-data/></d:prop>
  <c:filter><c:comp-filter name="VCALENDAR"><c:comp-filter name="VEVENT">
    <c:time-range start="20261201T000000Z" end="20261208T000000Z"/>
  </c:comp-filter></c:comp-filter></c:filter>
</c:calendar-query>'
```

`Depth: 1` is required, because without it the server only examines the collection itself and returns nothing. More filters are in queries.md.

## Get one object

```bash
curl -sS -i -u "$NC_USER:$NC_PASS" "$CAL/event-uid.ics"     # ETag is in the response headers
```

## Create, update, delete objects

```bash
# Create: If-None-Match: * fails with 412 instead of overwriting an existing name.
curl -sS -i -u "$NC_USER:$NC_PASS" -X PUT -H 'If-None-Match: *' \
  -H 'Content-Type: text/calendar; charset=utf-8' --data-binary @event.ics "$CAL/<uid>.ics"
# -> 201 Created, ETag: "..."

# Update: send the full new object; If-Match makes it fail (412) if someone changed it since you read it.
curl -sS -i -u "$NC_USER:$NC_PASS" -X PUT -H 'If-Match: "the-etag"' \
  -H 'Content-Type: text/calendar; charset=utf-8' --data-binary @event.ics "$CAL/<uid>.ics"
# -> 204 No Content, ETag: "..."

# Delete
curl -sS -u "$NC_USER:$NC_PASS" -X DELETE -H 'If-Match: "the-etag"' "$CAL/<uid>.ics" -w '%{http_code}\n'
# -> 204
```

Name new resources after the UID (`<uid>.ics`) or a random string. Never put event details like titles or names in the URL. Percent-encode characters other than letters, digits, `.`, `_`, `~`, `-` and `@`.

### Completing a task by hand

This is what `done` does. GET the object and note its ETag. In the VTODO that has no RECURRENCE-ID, remove the STATUS, COMPLETED, PERCENT-COMPLETE, DTSTAMP and LAST-MODIFIED lines. Then add the lines below before its first `BEGIN:VALARM` (or before `END:VTODO`), and PUT it back with `If-Match`:

```
STATUS:COMPLETED
COMPLETED:20261202T101500Z
PERCENT-COMPLETE:100
DTSTAMP:20261202T101500Z
LAST-MODIFIED:20261202T101500Z
```

To reopen, use `STATUS:NEEDS-ACTION` and `PERCENT-COMPLETE:0` without COMPLETED. Leave every other line as it was.

## Create, rename, delete calendars

```bash
# Create (201; on 207 nothing was created - one property was rejected)
curl -sS -u "$NC_USER:$NC_PASS" -X MKCALENDAR -H 'Content-Type: application/xml; charset=utf-8' \
  "$DAV/calendars/$NC_USER/team/" -w '%{http_code}\n' --data-binary '
<c:mkcalendar xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:x="http://apple.com/ns/ical/">
  <d:set><d:prop>
    <d:displayname>Team</d:displayname>
    <c:supported-calendar-component-set><c:comp name="VEVENT"/><c:comp name="VTODO"/></c:supported-calendar-component-set>
    <x:calendar-color>#0082C9</x:calendar-color>
  </d:prop></d:set>
</c:mkcalendar>'

# Rename / recolour (207 response: check each propstat says 200)
curl -sS -u "$NC_USER:$NC_PASS" -X PROPPATCH -H 'Content-Type: application/xml; charset=utf-8' \
  "$DAV/calendars/$NC_USER/team/" --data-binary '
<d:propertyupdate xmlns:d="DAV:" xmlns:x="http://apple.com/ns/ical/">
  <d:set><d:prop><d:displayname>Team events</d:displayname><x:calendar-color>#E9322D</x:calendar-color></d:prop></d:set>
</d:propertyupdate>'

# Delete (moves the calendar and all its events to the trash bin)
curl -sS -u "$NC_USER:$NC_PASS" -X DELETE "$DAV/calendars/$NC_USER/team/" -w '%{http_code}\n'
```

`supported-calendar-component-set` can only be set at creation time. A later PROPPATCH of it gets a 403 for that property, so create a new calendar if you need other component types. Keep VTODO in the set unless the calendar should never hold tasks; `caldav.py mkcal` uses `VEVENT,VTODO` by default.

## Sharing (Nextcloud-specific)

Only the owner can share. The sharee is identified as `principal:principals/users/<uid>` or `principal:principals/groups/<gid>`.

```bash
# Share read-write with bob and read-only with the group "planners" (omit <o:read-write/> for read-only) -> 200
curl -sS -u "$NC_USER:$NC_PASS" -X POST -H 'Content-Type: application/xml; charset=utf-8' \
  "$DAV/calendars/$NC_USER/team/" -w '%{http_code}\n' --data-binary '
<o:share xmlns:d="DAV:" xmlns:o="http://owncloud.org/ns">
  <o:set><d:href>principal:principals/users/bob</d:href><o:read-write/></o:set>
  <o:set><d:href>principal:principals/groups/planners</d:href></o:set>
</o:share>'

# Stop sharing
curl -sS -u "$NC_USER:$NC_PASS" -X POST -H 'Content-Type: application/xml; charset=utf-8' \
  "$DAV/calendars/$NC_USER/team/" -w '%{http_code}\n' --data-binary \
  '<o:share xmlns:d="DAV:" xmlns:o="http://owncloud.org/ns"><o:remove><d:href>principal:principals/users/bob</d:href></o:remove></o:share>'

# Who has access: <oc:user> entries with <d:href>, <oc:common-name>, <oc:access><oc:read-write/> (absent = read-only)
curl -sS -u "$NC_USER:$NC_PASS" -X PROPFIND -H 'Depth: 0' "$DAV/calendars/$NC_USER/team/" --data-binary \
  '<d:propfind xmlns:d="DAV:" xmlns:o="http://owncloud.org/ns"><d:prop><o:invite/></d:prop></d:propfind>'
```

The sharee sees the calendar at `$DAV/calendars/<sharee>/team_shared_by_<owner>/`, and its objects keep their file names. A sharee's `DELETE` on that collection removes only their own access. A write to a read-only share returns **404**, not 403.

## Trash bin (Nextcloud-specific)

```bash
# Deleted calendars stay in the home with resourcetype <nc:deleted-calendar/> (xmlns:nc="http://nextcloud.com/ns")
curl -sS -u "$NC_USER:$NC_PASS" -X PROPFIND -H 'Depth: 1' "$DAV/calendars/$NC_USER/" --data-binary \
  '<d:propfind xmlns:d="DAV:" xmlns:nc="http://nextcloud.com/ns"><d:prop><d:resourcetype/><d:displayname/><nc:deleted-at/></d:prop></d:propfind>'

# Deleted objects: PROPFIND is not implemented here, use a REPORT
curl -sS -u "$NC_USER:$NC_PASS" -X REPORT -H 'Depth: 1' -H 'Content-Type: application/xml; charset=utf-8' \
  "$DAV/calendars/$NC_USER/trashbin/objects/" --data-binary '
<c:calendar-query xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" xmlns:nc="http://nextcloud.com/ns">
  <d:prop><nc:calendar-uri/><nc:deleted-at/><c:calendar-data/></d:prop>
  <c:filter><c:comp-filter name="VCALENDAR"/></c:filter>
</c:calendar-query>'

# Restore either kind by MOVE-ing it into trashbin/restore/<last path segment>
curl -sS -u "$NC_USER:$NC_PASS" -X MOVE -w '%{http_code}\n' \
  -H "Destination: $DAV/calendars/$NC_USER/trashbin/restore/team" "$DAV/calendars/$NC_USER/team/"
curl -sS -u "$NC_USER:$NC_PASS" -X MOVE -w '%{http_code}\n' \
  -H "Destination: $DAV/calendars/$NC_USER/trashbin/restore/4.ics" "$DAV/calendars/$NC_USER/trashbin/objects/4.ics"

# Purge permanently: DELETE the trashbin/objects/<n>.ics href or the deleted calendar's href
```

Objects belonging to a deleted calendar only show up again after the calendar is restored.

## Reading responses

- **Multistatus (207):** one `<d:response>` per resource. Each has a `<d:href>` and one or more `<d:propstat>` blocks, each with its own `<d:status>`. Properties the server doesn't have arrive in a separate propstat marked `404`. That's normal, not an error.
- **Element prefixes vary.** Nextcloud uses `d:` and `cal:`, other servers differ, so match on the namespace and local name, not the prefix.
- **Calendar data** inside `<cal:calendar-data>` is XML-escaped iCalendar (`&amp;` and so on). XML parsers unescape it for you. With grep/sed you have to unescape it yourself.
- **Errors** are a `<d:error>` body. Nextcloud adds `<s:exception>` and a human-readable `<s:message>`. CalDAV precondition names, like `<cal:supported-calendar-component/>`, appear as child elements.
