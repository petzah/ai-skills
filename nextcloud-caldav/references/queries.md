# calendar-query cookbook (RFC 4791 §7.8, §9.7)

Send any of these with `caldav.sh report CAL FILE|-`, or with raw curl as `REPORT` plus `Depth: 1` (see raw-curl.md). The responses are DAV:multistatus documents with one `<d:response>` per matching object.

Every body has this skeleton:

```xml
<c:calendar-query xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
  <d:prop>
    <d:getetag/>
    <c:calendar-data/>          <!-- omit to get only hrefs + etags -->
  </d:prop>
  <c:filter>
    <c:comp-filter name="VCALENDAR">
      ... one inner comp-filter ...
    </c:comp-filter>
  </c:filter>
</c:calendar-query>
```

**Filter semantics:**

- Sibling `prop-filter`s are ANDed.
- There is no OR. Run two queries and merge the results.
- `time-range` start is inclusive and end is exclusive. Both are UTC `YYYYMMDDTHHMMSSZ`, and either may be omitted for an open-ended range.
- The server expands recurrences when it tests time ranges, so a recurring event matches if any occurrence overlaps.

## Inner filters

**Events in a range:**
```xml
<c:comp-filter name="VEVENT">
  <c:time-range start="20261201T000000Z" end="20261208T000000Z"/>
</c:comp-filter>
```

**All events** (beware: on large calendars this downloads everything):
```xml
<c:comp-filter name="VEVENT"/>
```

**Text in a property:** substring match. Default collation is case-insensitive ASCII; use `i;unicode-casemap` for accented text, or `i;octet` for exact case.
```xml
<c:comp-filter name="VEVENT">
  <c:prop-filter name="LOCATION">
    <c:text-match collation="i;unicode-casemap">berlin</c:text-match>
  </c:prop-filter>
</c:comp-filter>
```

**Exclude a value** (e.g. cancelled events). Note that objects *without* the property don't match a text-match at all:
```xml
<c:prop-filter name="STATUS">
  <c:text-match negate-condition="yes">CANCELLED</c:text-match>
</c:prop-filter>
```

**By UID:**
```xml
<c:comp-filter name="VEVENT">
  <c:prop-filter name="UID"><c:text-match collation="i;octet">THE-UID</c:text-match></c:prop-filter>
</c:comp-filter>
```

**Open tasks** (no COMPLETED property):
```xml
<c:comp-filter name="VTODO">
  <c:prop-filter name="COMPLETED"><c:is-not-defined/></c:prop-filter>
</c:comp-filter>
```

**Tasks due in a range:**
```xml
<c:comp-filter name="VTODO">
  <c:prop-filter name="DUE"><c:time-range start="20261201T000000Z" end="20261207T235959Z"/></c:prop-filter>
</c:comp-filter>
```

Nextcloud treats the `end` of a time-range inside a **prop-filter** as inclusive (a date-only `DUE;VALUE=DATE:20261208` matches `end="20261208T000000Z"`). To mean "due before X", send X minus one second, as `todos --before/--overdue` does. Either attribute can be left out: `end` alone means "due before". Tasks without DUE never match. A repeating task matches if any occurrence's due date is in the range.

**Open tasks with a tag** (prop-filters in one comp-filter are ANDed). `text-match` is a substring test, so `party` also matches `partyplanning`. Check the exact tag in the result:
```xml
<c:comp-filter name="VTODO">
  <c:prop-filter name="COMPLETED"><c:is-not-defined/></c:prop-filter>
  <c:prop-filter name="CATEGORIES"><c:text-match collation="i;unicode-casemap">party</c:text-match></c:prop-filter>
</c:comp-filter>
```

**Subtasks of a task:**
```xml
<c:comp-filter name="VTODO">
  <c:prop-filter name="RELATED-TO"><c:text-match collation="i;octet">PARENT-UID</c:text-match></c:prop-filter>
</c:comp-filter>
```

**Events with a reminder firing in a range:**
```xml
<c:comp-filter name="VEVENT">
  <c:comp-filter name="VALARM"><c:time-range start="20261201T000000Z" end="20261202T000000Z"/></c:comp-filter>
</c:comp-filter>
```

**Events where a given attendee hasn't replied:**
```xml
<c:comp-filter name="VEVENT">
  <c:prop-filter name="ATTENDEE">
    <c:text-match>mailto:bob@example.com</c:text-match>
    <c:param-filter name="PARTSTAT"><c:text-match>NEEDS-ACTION</c:text-match></c:param-filter>
  </c:prop-filter>
</c:comp-filter>
```

## Shaping the returned data

These go inside `<c:calendar-data>` in `<d:prop>`.

**Expand recurrences** into single instances, converted to UTC:
```xml
<c:calendar-data><c:expand start="20261201T000000Z" end="20261208T000000Z"/></c:calendar-data>
```

**Only some properties.** Smaller responses, but the result isn't a complete object, so never PUT it back:
```xml
<c:calendar-data>
  <c:comp name="VCALENDAR">
    <c:prop name="VERSION"/>
    <c:comp name="VEVENT">
      <c:prop name="UID"/><c:prop name="SUMMARY"/><c:prop name="DTSTART"/><c:prop name="DTEND"/>
    </c:comp>
  </c:comp>
</c:calendar-data>
```

## Fetch known objects: calendar-multiget

Use this when you already have hrefs, for example from an ETag-only query. It ignores Depth.

```xml
<c:calendar-multiget xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">
  <d:prop><d:getetag/><c:calendar-data/></d:prop>
  <d:href>/remote.php/dav/calendars/alice/personal/a.ics</d:href>
  <d:href>/remote.php/dav/calendars/alice/personal/b.ics</d:href>
</c:calendar-multiget>
```

RFC 4791 says a missing href should come back as its own `<d:response>` with a 404. Nextcloud instead leaves it out of the response, so compare the returned hrefs with the ones you asked for: anything absent was deleted.

## Busy time: free-busy-query

```xml
<c:free-busy-query xmlns:c="urn:ietf:params:xml:ns:caldav">
  <c:time-range start="20261201T000000Z" end="20261208T000000Z"/>
</c:free-busy-query>
```

The response is `text/calendar` (a VFREEBUSY with FREEBUSY periods), not XML. Events with TRANSP:TRANSPARENT or STATUS:CANCELLED don't count as busy.
