# ai-skills

Agent skills in the open `SKILL.md` format. Each skill is a folder with a `SKILL.md` (instructions plus YAML front matter), and optional `scripts/`, `references/` and `evals/`. Any agent or harness that can read files and run shell commands can use them.

## Skills

| Skill | What it does |
|---|---|
| [`nextcloud-caldav`](nextcloud-caldav/) | Read and change Nextcloud calendars and tasks over CalDAV: agendas, create, reschedule, delete, recurring events, tasks (overdue lists, due dates, priorities, tags, subtasks, done/reopen), calendar sharing between users, and the trash bin. It comes with a client that uses only the Python standard library (`scripts/caldav.py`), plus a bash + curl fallback (`scripts/caldav.sh`). |

## Using a skill

- **Claude Code:** copy the folder to `~/.claude/skills/<skill>/` (personal) or `.claude/skills/<skill>/` (one project).
- **Other agents that support `SKILL.md` skills:** put the folder where that agent looks for skills.
- **Any other agent:** tell it to read `<skill>/SKILL.md` before working on the task. The scripts run on their own.

### nextcloud-caldav quick start

```bash
export NC_URL="https://cloud.example.com"
export NC_USER="alice"
export NC_PASS="app-password"     # Nextcloud > Settings > Security > Devices & sessions
python3 nextcloud-caldav/scripts/caldav.py discover
python3 nextcloud-caldav/scripts/caldav.py events personal 2026-12-01 2026-12-08 --expand
python3 nextcloud-caldav/scripts/caldav.py todos personal --overdue
python3 nextcloud-caldav/scripts/caldav.py task personal "Renew passport" --due 2027-01-15 --priority 1
```

Run `python3 nextcloud-caldav/scripts/caldav.py help` for all commands.

## Evals

Skills that include an `evals/` folder use the `claude plugin eval` case layout: `prompt.md`, `case.yaml` and `graders/`. The nextcloud-caldav evals need a Nextcloud test server; `evals/seed.sh` creates the shared calendar the cases expect.

## License

MIT. See [LICENSE](LICENSE).
