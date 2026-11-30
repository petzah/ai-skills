#!/usr/bin/env python3
"""caldav.py - operate a Nextcloud CalDAV calendar using only the Python standard library.

Same commands and output as caldav.sh. Credentials come from the environment:
  NC_URL       base URL of the Nextcloud server, e.g. https://cloud.example.com
  NC_USER      login name
  NC_PASS      app password (Settings > Security > Devices & sessions)
  NC_CAL_HOME  optional calendar home path; skips discovery, e.g. /remote.php/dav/calendars/alice/

Run `caldav.py help` for the command list. Requires Python 3.8+.
"""
import base64
import os
import re
import secrets
import sys
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
from urllib.parse import unquote

D = "{DAV:}"
C = "{urn:ietf:params:xml:ns:caldav}"
APPLE = "{http://apple.com/ns/ical/}"
OC = "{http://owncloud.org/ns}"
NC = "{http://nextcloud.com/ns}"

NS = 'xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav"'
XML_CT = "application/xml; charset=utf-8"
ICS_CT = "text/calendar; charset=utf-8"
USER_AGENT = "caldav-curl-skill/1.0 (python)"

# iCalendar properties worth showing in a listing; everything else stays in `get`.
SHOW = ("UID", "SUMMARY", "DTSTART", "DTEND", "DURATION", "DUE", "RRULE", "RDATE",
        "EXDATE", "RECURRENCE-ID", "LOCATION", "STATUS", "COMPLETED", "PERCENT-COMPLETE",
        "PRIORITY", "ORGANIZER", "ATTENDEE", "CATEGORIES", "CLASS", "TRANSP")
ITEM_COMPONENTS = ("VEVENT", "VTODO", "VJOURNAL", "VFREEBUSY")

HINTS = {
    400: "Nextcloud rejected the data. 'uid already exists' means another object in this calendar "
         "has that UID: use 'uid' to find it and update it instead.",
    401: "wrong NC_USER/NC_PASS, or the app password was revoked. Repeated failures trigger "
         "Nextcloud brute-force throttling.",
    403: "forbidden: either you lack permission (only a calendar's owner can share it or change its sharing) or the iCalendar data was rejected (one UID per object, no METHOD, component allowed in this calendar).",
    404: "the calendar or object does not exist; list calendars/events to get the right href. "
         "Writes to a calendar shared with you read-only (ACCESS ro) also return 404 on Nextcloud.",
    412: "ETag mismatch (someone changed it) or the target already exists. Re-fetch, re-apply, retry.",
    415: "check the iCalendar data (one UID per object, no METHOD, component allowed in this calendar).",
}


class Failure(Exception):
    """An error already explained to the user; exit with the given code."""

    def __init__(self, code=1):
        super().__init__(code)
        self.code = code


def die(msg):
    print(f"error: {msg}", file=sys.stderr)
    raise Failure(2)


# ------------------------------------------------------------------ output formatting

def ok_props(response):
    """Yield <prop> elements from propstats with a 200 status."""
    for ps in response.findall(D + "propstat"):
        if " 200 " in (ps.findtext(D + "status") or ""):
            prop = ps.find(D + "prop")
            if prop is not None:
                yield prop


def fmt_calendars(root):
    rows = []
    for resp in root.findall(D + "response"):
        href = resp.findtext(D + "href") or ""
        rtype, name, comps, color, privs, owner = None, "", [], "", set(), ""
        for prop in ok_props(resp):
            rt = prop.find(D + "resourcetype")
            if rt is not None:
                rtype = rt
            name = prop.findtext(D + "displayname") or name
            scs = prop.find(C + "supported-calendar-component-set")
            if scs is not None:
                comps = [c.get("name") for c in scs.findall(C + "comp")]
            color = prop.findtext(APPLE + "calendar-color") or color
            cups = prop.find(D + "current-user-privilege-set")
            if cups is not None:
                for p in cups.findall(D + "privilege"):
                    for child in p:
                        privs.add(child.tag.split("}")[-1])
            ow = prop.find(OC + "owner-principal")
            if ow is not None and ow.text:
                owner = ow.text
        if rtype is None or rtype.find(C + "calendar") is None:
            continue  # skip the home itself, inbox, outbox, trashbin, subscriptions
        slug = unquote(href.rstrip("/").rsplit("/", 1)[-1])
        access = "rw" if privs & {"write", "all", "write-content"} else "ro"
        # Shared calendars appear in the sharee's home; flag them with their owner.
        owner_note = ""
        owner_id = unquote(owner.rstrip("/").rsplit("/", 1)[-1]) if owner else ""
        parts = href.rstrip("/").split("/")
        home_user = unquote(parts[-2]) if len(parts) >= 2 else ""
        if owner_id and owner_id != home_user:
            owner_note = f"  (shared by {owner_id})"
        rows.append((slug, name, ",".join(comps) or "any", access, color, href, owner_note))
    if not rows:
        return '(no calendars - create one with: caldav.py mkcal personal "Personal")\n'
    out = ["SLUG\tNAME\tCOMPONENTS\tACCESS\tCOLOR\tHREF"]
    out += ["\t".join(r[:6]) + r[6] for r in rows]
    return "\n".join(out) + "\n"


def fmt_deleted_calendars(root):
    out = []
    for resp in root.findall(D + "response"):
        href = resp.findtext(D + "href") or ""
        for prop in ok_props(resp):
            rt = prop.find(D + "resourcetype")
            if rt is not None and rt.find(NC + "deleted-calendar") is not None:
                out.append(f"{href}  name={prop.findtext(D + 'displayname') or ''}"
                           f"  deleted-at={prop.findtext(NC + 'deleted-at') or ''}")
    return ("\n".join(out) if out else "(none)") + "\n"


def unfold(text):
    """Undo iCalendar line folding (RFC 5545 3.1)."""
    out = []
    for line in text.replace("\r\n", "\n").replace("\r", "\n").split("\n"):
        if line[:1] in (" ", "\t") and out:
            out[-1] += line[1:]
        elif line:
            out.append(line)
    return out


def fmt_objects(root):
    out, count = [], 0
    for resp in root.findall(D + "response"):
        href = resp.findtext(D + "href") or ""
        status = resp.findtext(D + "status")
        if status and " 200 " not in status:
            out.append(f"{href}  {status.strip()}")
            continue
        etag, data, extra = "", "", ""
        for prop in ok_props(resp):
            etag = prop.findtext(D + "getetag") or etag
            data = prop.findtext(C + "calendar-data") or data
            cal_uri = prop.findtext(NC + "calendar-uri")
            if cal_uri:  # trash bin entries say where they came from
                extra = f"  from={cal_uri}  deleted-at={prop.findtext(NC + 'deleted-at') or ''}"
        count += 1
        out.append(f"{href}  etag={etag}{extra}")
        stack = []
        for line in unfold(data):
            name = line.split(":", 1)[0].split(";", 1)[0].upper()
            if name == "BEGIN":
                comp = line.split(":", 1)[1].strip().upper()
                stack.append(comp)
                if comp in ITEM_COMPONENTS:
                    out.append(f"  {comp}")
            elif name == "END":
                if stack:
                    stack.pop()
            elif stack and stack[-1] in ITEM_COMPONENTS and name in SHOW:
                out.append(f"    {line}")
    out.append(f"({count} object{'s' if count != 1 else ''})")
    return "\n".join(out) + "\n"


def fmt_sharees(root):
    rows = []
    for user in root.iter(OC + "user"):
        href = user.findtext(D + "href") or ""
        kind = "group:" if "/groups/" in href else ""
        who = kind + unquote(href.rstrip("/").rsplit("/", 1)[-1])
        access = "rw" if user.find(f"{OC}access/{OC}read-write") is not None else "ro"
        rows.append(f"{who}\t{access}\t{user.findtext(OC + 'common-name') or ''}")
    if not rows:
        return "(not shared)\n"
    return "SHAREE\tACCESS\tNAME\n" + "\n".join(rows) + "\n"


FORMATTERS = {"calendars": fmt_calendars, "objects": fmt_objects,
              "deleted-calendars": fmt_deleted_calendars, "sharees": fmt_sharees}


def format_body(mode, body):
    """Format a multistatus body; fall back to the raw text if it is not XML."""
    try:
        root = ET.fromstring(body)
    except ET.ParseError:
        return body.decode("utf-8", "replace")
    return FORMATTERS[mode](root)


# ------------------------------------------------------------------ HTTP

class Response:
    def __init__(self, status, headers, body):
        self.status, self.headers, self.body = status, headers, body

    def header(self, name):
        return self.headers.get(name, "") if self.headers else ""


class Client:
    def __init__(self, raw=False):
        url, user, pw = (os.environ.get(k, "") for k in ("NC_URL", "NC_USER", "NC_PASS"))
        if not url:
            die("NC_URL is not set (e.g. https://cloud.example.com)")
        if not user:
            die("NC_USER is not set")
        if not pw:
            die("NC_PASS is not set (use an app password)")
        self.url = url.rstrip("/")
        parsed = urllib.parse.urlsplit(self.url)
        if parsed.scheme not in ("http", "https") or not parsed.netloc:
            die(f"NC_URL must look like https://host, got {url!r}")
        self.origin = f"{parsed.scheme}://{parsed.netloc}"
        token = base64.b64encode(f"{user}:{pw}".encode("utf-8")).decode("ascii")
        # Send credentials up front: avoids an extra unauthenticated round trip per request.
        self._auth = f"Basic {token}"
        self.raw = raw
        self._home = os.environ.get("NC_CAL_HOME", "").rstrip("/") + "/" if os.environ.get("NC_CAL_HOME") else None

    def request(self, method, url, body=None, headers=None, expect_ok=True):
        hdrs = {"Authorization": self._auth, "User-Agent": USER_AGENT}
        hdrs.update(headers or {})
        if isinstance(body, str):
            body = body.encode("utf-8")
        req = urllib.request.Request(url, data=body, headers=hdrs, method=method)
        try:
            with urllib.request.urlopen(req, timeout=60) as r:
                resp = Response(r.status, r.headers, r.read())
        except urllib.error.HTTPError as e:
            resp = Response(e.code, e.headers, e.read())
        except urllib.error.URLError as e:
            die(f"cannot reach {url}: {e.reason}")
        if expect_ok and not 200 <= resp.status < 300:
            self.fail(resp)
        return resp

    @staticmethod
    def fail(resp):
        print(f"HTTP {resp.status}", file=sys.stderr)
        if resp.body:
            text = resp.body.decode("utf-8", "replace")
            lines = [ln for ln in text.replace("><", ">\n<").splitlines() if not ln.startswith("<?xml")]
            print("\n".join(lines[:20]), file=sys.stderr)
        if resp.status in HINTS:
            print(f"hint: {HINTS[resp.status]}", file=sys.stderr)
        raise Failure(1)

    def propfind(self, url, depth, body):
        return self.request("PROPFIND", url, body, {"Depth": str(depth), "Content-Type": XML_CT})

    def report(self, url, body):
        return self.request("REPORT", url, body, {"Depth": "1", "Content-Type": XML_CT})

    def show(self, mode, body):
        if self.raw:
            sys.stdout.write(body.decode("utf-8", "replace") + "\n")
        else:
            sys.stdout.write(format_body(mode, body))

    # -- locating things

    def cal_home(self):
        """Calendar home path. The principal's user id can differ from the login name."""
        if self._home:
            return self._home
        r = self.propfind(f"{self.url}/remote.php/dav/", 0,
                          '<d:propfind xmlns:d="DAV:"><d:prop><d:current-user-principal/></d:prop></d:propfind>')
        principal = ET.fromstring(r.body).findtext(f".//{D}current-user-principal/{D}href")
        if not principal:
            die("could not find current-user-principal")
        r = self.propfind(self.origin + principal, 0,
                          f'<d:propfind {NS}><d:prop><c:calendar-home-set/></d:prop></d:propfind>')
        home = ET.fromstring(r.body).findtext(f".//{C}calendar-home-set/{D}href")
        if not home:
            die("could not find calendar-home-set")
        self._home = home.rstrip("/") + "/"
        return self._home

    def cal_url(self, cal):
        """'personal', '/remote.php/.../personal/' or a full URL -> full collection URL."""
        if cal.startswith(("http://", "https://")):
            return cal.rstrip("/") + "/"
        if cal.startswith("/"):
            return self.origin + cal.rstrip("/") + "/"
        return self.origin + self.cal_home() + seg(cal.rstrip("/")) + "/"

    def obj_url(self, href):
        """Full URL, absolute path, or 'calendar/file.ics' -> full object URL."""
        if href.startswith(("http://", "https://")):
            return href
        if href.startswith("/"):
            return self.origin + href
        if "/" in href:
            cal, name = href.split("/", 1)
            return self.origin + self.cal_home() + seg(cal) + "/" + seg(name)
        die("object must be an href like /remote.php/dav/calendars/<user>/<cal>/<file>.ics or <cal>/<file>.ics")

    def path(self, url):
        return url[len(self.origin):] if url.startswith(self.origin) else url


def seg(s):
    """Percent-encode one path segment (keeps unreserved characters and @)."""
    return urllib.parse.quote(s, safe="@")


def xml_escape(s):
    return (s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
             .replace('"', "&quot;"))


def utc(value):
    """Accept 20251201, 20251201T090000Z, 2025-12-01, 2025-12-01T09:00:00Z. Must be UTC."""
    t = re.sub(r"\.\d+Z$", "Z", value.replace("-", "").replace(":", ""))
    if re.fullmatch(r"\d{8}", t):
        return t + "T000000Z"
    if re.fullmatch(r"\d{8}T\d{6}Z", t):
        return t
    die(f"time '{value}' must be UTC: YYYYMMDD, YYYYMMDDTHHMMSSZ or YYYY-MM-DDTHH:MM:SSZ")


def read_ics(src):
    """Read iCalendar from a file or '-' (stdin), check basics, normalise to CRLF."""
    if src == "-":
        text = sys.stdin.buffer.read().decode("utf-8")
    else:
        if not os.path.isfile(src):
            die(f"no such file: {src}")
        with open(src, "rb") as f:
            text = f.read().decode("utf-8")
    lines = text.replace("\r\n", "\n").replace("\r", "\n").split("\n")
    if lines and lines[-1] == "":
        lines.pop()
    if not any(ln.startswith("BEGIN:VCALENDAR") for ln in lines):
        die("input is not iCalendar (missing BEGIN:VCALENDAR)")
    uid = next((ln[4:] for ln in lines if ln.startswith("UID:")), None)
    if uid is None:
        die("input has no UID property")
    if any(ln.startswith("METHOD:") for ln in lines):
        die("remove the METHOD property: calendar objects stored via CalDAV must not have one (RFC 4791 4.1)")
    return "\r\n".join(lines) + "\r\n", uid


def query_body(inner, data="<c:calendar-data/>"):
    return (f"<c:calendar-query {NS}><d:prop><d:getetag/>{data}</d:prop>"
            f'<c:filter><c:comp-filter name="VCALENDAR">{inner}</c:comp-filter></c:filter></c:calendar-query>')


# ------------------------------------------------------------------ commands

def cmd_discover(cl, args):
    print(f"server:  {cl.url}")
    home = cl.cal_home()
    r = cl.request("OPTIONS", cl.origin + home)
    print(f"DAV:     {r.header('DAV')}")
    print(f"home:    {home}")
    print(f"tip:     export NC_CAL_HOME={home}   # skips discovery on later calls")
    print()
    cmd_calendars(cl, args)


def cmd_calendars(cl, args):
    r = cl.propfind(cl.origin + cl.cal_home(), 1,
                    '<d:propfind xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" '
                    'xmlns:cs="http://calendarserver.org/ns/" xmlns:x="http://apple.com/ns/ical/" '
                    'xmlns:oc="http://owncloud.org/ns"><d:prop><d:resourcetype/><d:displayname/>'
                    '<c:supported-calendar-component-set/><x:calendar-color/><cs:getctag/>'
                    '<oc:owner-principal/><d:current-user-privilege-set/></d:prop></d:propfind>')
    cl.show("calendars", r.body)


def cmd_events(cl, args):
    need(args, 3, "events CAL START END [--expand]")
    url, start, end = cl.cal_url(args.pos[0]), utc(args.pos[1]), utc(args.pos[2])
    data = "<c:calendar-data/>"
    if args.flag("--expand"):
        data = f'<c:calendar-data><c:expand start="{start}" end="{end}"/></c:calendar-data>'
    r = cl.report(url, query_body(
        f'<c:comp-filter name="VEVENT"><c:time-range start="{start}" end="{end}"/></c:comp-filter>', data))
    cl.show("objects", r.body)


def cmd_todos(cl, args):
    need(args, 1, "todos CAL [--all]")
    inner = ('<c:comp-filter name="VTODO"><c:prop-filter name="COMPLETED"><c:is-not-defined/>'
             '</c:prop-filter></c:comp-filter>')
    if args.flag("--all"):
        inner = '<c:comp-filter name="VTODO"/>'
    cl.show("objects", cl.report(cl.cal_url(args.pos[0]), query_body(inner)).body)


def cmd_search(cl, args):
    need(args, 2, "search CAL TEXT [PROPERTY=SUMMARY] [COMPONENT=VEVENT]")
    prop = args.pos[2] if len(args.pos) > 2 else "SUMMARY"
    comp = args.pos[3] if len(args.pos) > 3 else "VEVENT"
    inner = (f'<c:comp-filter name="{xml_escape(comp)}"><c:prop-filter name="{xml_escape(prop)}">'
             f'<c:text-match collation="i;unicode-casemap">{xml_escape(args.pos[1])}</c:text-match>'
             f"</c:prop-filter></c:comp-filter>")
    cl.show("objects", cl.report(cl.cal_url(args.pos[0]), query_body(inner)).body)


def cmd_uid(cl, args):
    need(args, 2, "uid CAL UID [COMPONENT=VEVENT]")
    comp = args.pos[2] if len(args.pos) > 2 else "VEVENT"
    inner = (f'<c:comp-filter name="{xml_escape(comp)}"><c:prop-filter name="UID">'
             f'<c:text-match collation="i;octet">{xml_escape(args.pos[1])}</c:text-match>'
             f"</c:prop-filter></c:comp-filter>")
    cl.show("objects", cl.report(cl.cal_url(args.pos[0]), query_body(inner)).body)


def cmd_get(cl, args):
    need(args, 1, "get HREF")
    r = cl.request("GET", cl.obj_url(args.pos[0]))
    print(f"ETag: {r.header('ETag')}")
    print()
    sys.stdout.write(r.body.decode("utf-8", "replace").replace("\r\n", "\n"))


def cmd_create(cl, args):
    need(args, 2, "create CAL FILE|-   (iCalendar with exactly one UID)")
    ics, uid = read_ics(args.pos[1])
    # Resource name: the UID if it is filename-safe, otherwise random (never leak event data in URLs).
    name = f"{uid}.ics" if re.fullmatch(r"[A-Za-z0-9._@-]{1,200}", uid) else f"{secrets.token_hex(16)}.ics"
    url = cl.cal_url(args.pos[0]) + seg(name)
    r = cl.request("PUT", url, ics, {"If-None-Match": "*", "Content-Type": ICS_CT})
    print(f"created: {cl.path(url)}")
    print(f"ETag: {r.header('ETag')}")


def cmd_update(cl, args):
    if len(args.pos) < 3 and not (len(args.pos) == 2 and args.flag("--force")):
        die("usage: update HREF FILE|- ETAG   (or --force instead of ETAG to overwrite blindly)")
    ics, _ = read_ics(args.pos[1])
    url = cl.obj_url(args.pos[0])
    headers = {"Content-Type": ICS_CT}
    if len(args.pos) >= 3 and args.pos[2] != "--force":
        headers["If-Match"] = args.pos[2]
    r = cl.request("PUT", url, ics, headers)
    print(f"updated: {cl.path(url)}")
    print(f"ETag: {r.header('ETag')}")


def cmd_delete(cl, args):
    need(args, 1, "delete HREF [ETAG]")
    url = cl.obj_url(args.pos[0])
    cl.request("DELETE", url, headers={"If-Match": args.pos[1]} if len(args.pos) > 1 else None)
    print(f"deleted: {cl.path(url)}")


def cmd_mkcal(cl, args):
    need(args, 2, 'mkcal SLUG "Display name" [VEVENT,VTODO] [#RRGGBB]')
    slug, name = args.pos[0], args.pos[1]
    comps = args.pos[2] if len(args.pos) > 2 else "VEVENT,VTODO"
    color = args.pos[3] if len(args.pos) > 3 else ""
    if not re.fullmatch(r"[a-z0-9][a-z0-9_-]*", slug):
        die("SLUG must be lowercase letters, digits, - or _")
    compxml = "".join(f'<c:comp name="{xml_escape(c.strip())}"/>' for c in comps.split(",") if c.strip())
    colorxml = f"<x:calendar-color>{xml_escape(color)}</x:calendar-color>" if color else ""
    url = cl.cal_url(slug)
    cl.request("MKCALENDAR", url,
               f'<c:mkcalendar {NS} xmlns:x="http://apple.com/ns/ical/"><d:set><d:prop>'
               f"<d:displayname>{xml_escape(name)}</d:displayname>"
               f"<c:supported-calendar-component-set>{compxml}</c:supported-calendar-component-set>"
               f"{colorxml}</d:prop></d:set></c:mkcalendar>",
               {"Content-Type": XML_CT})
    print(f"created calendar: {cl.path(url)}")


def cmd_rename(cl, args):
    need(args, 2, 'rename CAL "New display name"')
    r = cl.request("PROPPATCH", cl.cal_url(args.pos[0]),
                   '<d:propertyupdate xmlns:d="DAV:"><d:set><d:prop>'
                   f"<d:displayname>{xml_escape(args.pos[1])}</d:displayname>"
                   "</d:prop></d:set></d:propertyupdate>",
                   {"Content-Type": XML_CT})
    if b"HTTP/1.1 200" not in r.body:  # PROPPATCH reports per-property status inside a 207
        print(r.body.decode("utf-8", "replace").replace("><", ">\n<"), file=sys.stderr)
        raise Failure(1)
    print("renamed")


def cmd_rmcal(cl, args):
    if len(args.pos) < 1 or not args.flag("--yes"):
        die("usage: rmcal CAL --yes   (deletes the whole calendar; Nextcloud keeps it in the trash bin for a while)")
    url = cl.cal_url(args.pos[0])
    cl.request("DELETE", url)
    print(f"deleted calendar: {cl.path(url)}")


def cmd_trash(cl, args):
    home = cl.cal_home()
    r = cl.propfind(cl.origin + home, 1,
                    '<d:propfind xmlns:d="DAV:" xmlns:nc="http://nextcloud.com/ns"><d:prop>'
                    "<d:resourcetype/><d:displayname/><nc:deleted-at/></d:prop></d:propfind>")
    print("# deleted calendars")
    cl.show("deleted-calendars", r.body)
    r = cl.report(f"{cl.origin}{home}trashbin/objects/",
                  '<c:calendar-query xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav" '
                  'xmlns:nc="http://nextcloud.com/ns"><d:prop><d:getetag/><nc:calendar-uri/>'
                  "<nc:deleted-at/><c:calendar-data/></d:prop>"
                  '<c:filter><c:comp-filter name="VCALENDAR"/></c:filter></c:calendar-query>')
    print("# deleted objects")
    cl.show("objects", r.body)


def cmd_restore(cl, args):
    need(args, 1, "restore HREF   (a deleted calendar or trashbin/objects/... href from 'trash')")
    home = cl.cal_home()
    url = cl.obj_url(args.pos[0]).rstrip("/")
    name = url.rsplit("/", 1)[-1]
    cl.request("MOVE", url, headers={"Destination": f"{cl.origin}{home}trashbin/restore/{name}"})
    print(f"restored: {name}")


def sharee_href(who):
    """'bob' -> principal:principals/users/bob ; 'group:team' -> principal:principals/groups/team."""
    if who.startswith("group:"):
        return "principal:principals/groups/" + seg(who[6:])
    return "principal:principals/users/" + seg(who)


def share_request(cl, cal, inner):
    cl.request("POST", cl.cal_url(cal),
               f'<o:share xmlns:d="DAV:" xmlns:o="http://owncloud.org/ns">{inner}</o:share>',
               {"Content-Type": XML_CT})


def cmd_share(cl, args):
    need(args, 2, "share CAL USER|group:NAME [rw|ro]   (only the calendar's owner can share)")
    access = args.pos[2] if len(args.pos) > 2 else "rw"
    if access not in ("rw", "ro"):
        die("access must be rw or ro")
    rw = "<o:read-write/>" if access == "rw" else ""
    share_request(cl, args.pos[0], f"<o:set><d:href>{xml_escape(sharee_href(args.pos[1]))}</d:href>{rw}</o:set>")
    print(f"shared {args.pos[0]} with {args.pos[1]} ({access})")


def cmd_unshare(cl, args):
    need(args, 2, "unshare CAL USER|group:NAME")
    share_request(cl, args.pos[0], f"<o:remove><d:href>{xml_escape(sharee_href(args.pos[1]))}</d:href></o:remove>")
    print(f"unshared {args.pos[0]} from {args.pos[1]}")


def cmd_sharees(cl, args):
    need(args, 1, "sharees CAL")
    r = cl.propfind(cl.cal_url(args.pos[0]), 0,
                    '<d:propfind xmlns:d="DAV:" xmlns:o="http://owncloud.org/ns"><d:prop><o:invite/></d:prop></d:propfind>')
    cl.show("sharees", r.body)


def cmd_freebusy(cl, args):
    need(args, 3, "freebusy CAL START END")
    start, end = utc(args.pos[1]), utc(args.pos[2])
    r = cl.report(cl.cal_url(args.pos[0]),
                  f'<c:free-busy-query {NS}><c:time-range start="{start}" end="{end}"/></c:free-busy-query>')
    sys.stdout.write(r.body.decode("utf-8", "replace").replace("\r\n", "\n"))


def cmd_report(cl, args):
    need(args, 2, "report CAL FILE|-   (XML REPORT body)")
    src = args.pos[1]
    if src == "-":
        body = sys.stdin.buffer.read()
    else:
        with open(src, "rb") as f:
            body = f.read()
    r = cl.report(cl.cal_url(args.pos[0]), body)
    if b"calendar-data" in r.body:
        cl.show("objects", r.body)
    else:
        sys.stdout.write(r.body.decode("utf-8", "replace") + "\n")


COMMANDS = {name[4:]: fn for name, fn in globals().items() if name.startswith("cmd_")}

USAGE = """caldav.py [--raw] COMMAND [ARGS]       (env: NC_URL, NC_USER, NC_PASS, optional NC_CAL_HOME)

  discover                          server capabilities, calendar home, calendar list
  calendars                         list calendars (slug, name, components, access)
  events CAL START END [--expand]   events overlapping [START, END) in UTC; --expand splits recurrences
  todos CAL [--all]                 open tasks (no COMPLETED); --all for every task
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

CAL is a slug ("personal"), a path, or a URL. HREF is the path printed by events/todos/search.
Times: 20251201, 20251201T090000Z or 2025-12-01T09:00:00Z (UTC). --raw prints server XML.
"""

FLAGS = ("--expand", "--all", "--yes", "--force")


class Args:
    """Positional arguments plus the few boolean flags; mirrors caldav.sh's calling convention."""

    def __init__(self, argv):
        self.flags = {a for a in argv if a in FLAGS}
        # "--force" stays positional too, so `update HREF FILE --force` works like the shell version.
        self.pos = [a for a in argv if a not in FLAGS or a == "--force"]

    def flag(self, name):
        return name in self.flags


def need(args, n, usage):
    if len(args.pos) < n:
        die(f"usage: {usage}")


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    raw = False
    if argv and argv[0] == "--raw":
        raw, argv = True, argv[1:]
    cmd = argv[0] if argv else "help"
    rest = argv[1:]
    if cmd in ("help", "-h", "--help"):
        sys.stdout.write(USAGE)
        return 0
    if cmd == "_format":  # internal: caldav.sh pipes XML here for formatting
        if not rest or rest[0] not in FORMATTERS:
            die("usage: _format calendars|objects|deleted-calendars|sharees < multistatus.xml")
        sys.stdout.write(format_body(rest[0], sys.stdin.buffer.read()))
        return 0
    if cmd not in COMMANDS:
        sys.stderr.write(USAGE)
        return 2
    try:
        COMMANDS[cmd](Client(raw), Args(rest))
    except Failure as f:
        return f.code
    except BrokenPipeError:
        return 0
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Failure as f:  # raised before a command started (e.g. bad _format usage)
        sys.exit(f.code)
    except KeyboardInterrupt:
        sys.exit(130)
