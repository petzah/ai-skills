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

### nextcloud-caldav in OpenClaw

The skill declares `NC_PASS` as its `primaryEnv`, so OpenClaw can supply the app password as the skill's `apiKey` from a SecretRef, keeping it out of `openclaw.json`. `NC_URL` and `NC_USER` aren't secret and go in `env`. In `~/.openclaw/openclaw.json`:

```json5
{
  secrets: {
    providers: {
      // a private file (chmod 600), e.g. {"nextcloud": {"app_password": "xxxxx-xxxxx-xxxxx-xxxxx-xxxxx"}}
      filemain: { source: "file", path: "~/.openclaw/secrets.json", mode: "json" }
    }
  },
  skills: {
    entries: {
      "nextcloud-caldav": {
        apiKey: { source: "file", provider: "filemain", id: "/nextcloud/app_password" },
        env: { NC_URL: "https://cloud.example.com", NC_USER: "alice" }
      }
    }
  }
}
```

An `exec` provider (a password manager or vault helper) works the same way. Then run `openclaw secrets audit --check` to confirm no plain-text copy is left behind.

- OpenClaw sets these variables only for host runs. In a Docker sandbox they have no effect; pass them with `agents.defaults.sandbox.docker.env` or a mounted secret file instead.
- Skill `env` doesn't override a variable that's already set in the gateway's environment.
- The agent can still read the password from its own process environment. Use a Nextcloud app password, which can be revoked on its own, ideally for a dedicated user that only has the calendars it needs shared with it.

## Evals

Skills that include an `evals/` folder use the `claude plugin eval` case layout: `prompt.md`, `case.yaml` and `graders/`. The nextcloud-caldav evals need a Nextcloud test server; `evals/seed.sh` creates the shared calendar the cases expect.

## Releasing

`nextcloud-caldav/VERSION` holds the skill's version. Both clients read it for the User-Agent and for the PRODID of objects they create. Bump it in the same commit that the `vX.Y.Z` tag points to.

## License

MIT. See [LICENSE](LICENSE).
