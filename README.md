# PR Builds

An Omarchy bar widget showing the build status of your open Bitbucket Cloud
pull requests, and — when one fails — the single line that explains why.

## Why it is shaped this way

Jenkins is usually behind a VPN; Bitbucket Cloud is not. So **Bitbucket is the
source of truth for status** and Jenkins is contacted only on demand, when you
expand a failed pull request. The widget stays useful off-VPN.

Bitbucket carries the build status at the pull-request level and includes the
Jenkins build URL in it, so a poll costs `1 + N` requests (one for the PR list,
one status call per PR) and the "open in Jenkins" link is free.

## Setup

```bash
prbuilds-auth setup      # Bitbucket: account, workspace, Atlassian API token
prbuilds-auth jenkins    # optional, needed only for failure detail
prbuilds-auth status     # never prints a secret
```

Create the token at <https://id.atlassian.com/manage-profile/security/api-tokens>
using **"Create API token with scopes"** — the plain "Create API token" button
makes an unscoped token and Bitbucket rejects those with a 401. Choose Bitbucket
as the app and select:

- `read:user:bitbucket` — identifies you
- `read:pullrequest:bitbucket` — the pull requests and their build statuses

These are independent scopes: `read:pullrequest:bitbucket` does not imply
`read:repository:bitbucket`, and the repository scope alone grants no pull
request access. Only the two above are needed.

Bitbucket app passwords were retired on 28 July 2026 and no longer work.

Tokens live in the system keyring via `secret-tool`. They never enter QML, never
reach a file, and never appear in `argv` — credentials reach curl through a
config file on a pipe.

## Configuration

Site-specific values are settings, not source. Set them with `omarchy bar set`:

```bash
omarchy bar set vhr.prbuilds jiraSite      "https://example.atlassian.net"
omarchy bar set vhr.prbuilds vpnConnection "MyVPN"
```

Everything else is in the Plugin Control Center. Note that it renders every
field as raw JSON regardless of declared type.

## Behaviour

- **Bar face** — a glyph and count when settled; while a build runs it expands to
  the Jira key and a live elapsed timer. A running build takes the label, but a
  failure still takes the colour.
- **Empty** — the widget hides only after a *successful* fetch that found nothing.
  Unconfigured or broken stays visible; those must never look like a quiet day.
- **`STOPPED`** is neutral, not a failure — an abort is usually a superseded commit.
- **A running build reports where it is.** Expanding it shows `Step 3/9 · <stage>`, and
  for the stage that builds container images, `18/42 containers · 43%` with a bar. The
  denominator in `Step 3/9` comes from the last **successful** build, because
  `wfapi/describe` only lists stages that have already started and only a green build is
  guaranteed to have run the whole Jenkinsfile; a PR that has never passed degrades to
  `Step 3` rather than lying. Container detection is pattern-driven, not keyed to the
  stage name. This polls every `progressPollSeconds` (3 by default) but **only while the
  panel is open with that row expanded**, single-flight, and is never cached — a stale
  container count reads exactly like a fresh one.
- **Three or fewer left, and it names them**, each with its own elapsed time and how long
  that container usually takes:

  ```
  waiting on
  report-service                         22m07s   avg 18m02s
  search-indexer                         22m06s   avg 22m40s
  task-runner                            22m05s
  ```

  The names appear only when the block accounted for *every* container still outstanding;
  a clipped block leaves the counts trustworthy and the names not, and naming a subset
  would read as the full list.
- **`N failed` sits next to the percentage.** The pipeline's own bar counts a failed
  container as completed, so a build with five dead containers otherwise reads as a
  healthy 98%.
- **Average build times cost nothing to collect.** Every poll reads a block in which the
  finished containers already carry the duration they took, so the history is harvested
  from data already on screen — no extra request. Kept as a rolling window of the last
  10 builds per container in `~/.cache/prbuilds/durations.json`, namespaced by repo, so
  the average tracks a machine upgrade instead of averaging over all time. Under two
  samples shows nothing rather than calling one build an average, and a failed container
  is never sampled — it did not take that long to build, it took that long to break.
- **Drafts** are included and marked.
- **Every row shows its PR number** (`CSW-4549 #1452`), Bitbucket's own `#` form, so a
  title saying "supersedes #1448" can be matched against the list.
- **Search by ticket or PR number.** `/` opens a search line; a digit or `#` opens it
  already holding that character. `1452` or `45` matches a PR number *or* a ticket
  number that starts with it, `#1452` / `PR-1452` only PR numbers, `csw-45` ticket keys.
  Prefix, not substring, because a number is typed left to right. Matches are listed
  flat under their group (a parent may be filtered out). Enter leaves the search on the
  highlighted match with its row unfolded, ready for `g`/`b`/`t`; Esc leaves it with the
  cursor where it was; Esc again closes the panel.
- **Vim keys.** `j`/`k` (or the arrows) move a cursor through the rows, scrolling it into
  view; Enter or Space expands the row under it. While
  searching, `j`/`k` are letters of the query, so the cursor moves on the arrows or
  Ctrl+j/k, starting on the first match. The cursor holds a PR id, so a poll that
  reorders the list leaves it on the same pull request.
- **Open things from the keyboard.** On the highlighted row, `g` opens the pull request in
  Bitbucket and `t` the Jira ticket — the letters this desktop opens those apps with
  (SUPER+SHIFT+G / SUPER+SHIFT+T), without the modifiers. Jenkins has no desktop binding
  and takes `b` (build). `l` unfolds the row and then steps through its buttons, `h`
  steps back and then folds it; Enter presses the picked button, so Rebuild still takes
  two presses. Opening a page closes the panel, as a launcher does. Search, Enter, then
  a letter opens the PR the search found.
- **Polling** is adaptive: fast while building, slow when settled, paused when the
  session is idle. Conditional requests mean an unchanged poll costs a 304.
- **A failed refresh never discards good data.** You get stale-but-true with an
  honest "as of" time, never an empty panel.

## Icons

The three jump-out buttons wear their service's brand mark rather than a glyph,
because at a glance the colour says where the click lands. `icons/*.svg` are the
original full-colour marks from [devicon](https://github.com/devicons/devicon)
(MIT); the marks themselves remain trademarks of Atlassian and the Jenkins
project. `LogoButton.qml` mirrors `qs.Ui.Button`'s surface tokens so themes still
own the button — only the icon is off the palette — and falls back to the old
nerd-font glyph if an SVG will not load.

## Development

```bash
make test       # pure JS: the distiller, the progress parser, the duration store,
                #          the grouping and the bar-face rule
make validate
make log        # the only real gate for QML
make status     # live service state over IPC
```

Saving a file here hot-reloads the shell. Do not symlink anything into this
folder: the validator rejects symlinks and the watcher does not follow them.
