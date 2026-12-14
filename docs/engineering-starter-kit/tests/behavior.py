#!/usr/bin/env python3
"""Behavioral tests for the starter kit (python3 + PyYAML, jq, bash; no network, no real gh).

Renders the templates, parses the YAML/JSON, then *executes*:
  * the workflow `if:` guard against mock events (owner/non-owner, wrong repo, PR vs issue, bot id),
  * the "Validate continuation target" and "Claim dispatch once" step scripts against a mock `gh`
    (wrong repo/PR, duplicate/rerun receipts, different command, API failure => fail closed),
  * speckit-bootstrap.sh modes against shim uv/specify (exact-version enforcement, nine skills, constitution).
Limit: GitHub's case-insensitive `==` and `if:` evaluator are approximated by a small Python translation.
"""
import json, os, re, stat, subprocess, sys, tempfile, shutil
from pathlib import Path
import yaml

KIT = Path(__file__).resolve().parent.parent
BOT_ID = 424242
OWNER, REPO = "owner-test", "repo-test"
FULL = f"{OWNER}/{REPO}"
VALUES = {
    "OWNER": OWNER, "REPO": REPO, "CLAUDE_BOT_USER_ID": str(BOT_ID),
    "ADAPTER_RUNTIME_VERSION": "24", "ADAPTER_PM": "npm", "ADAPTER_INSTALL_CMD": "npm ci",
    "ADAPTER_LINT_CMD": "npm run lint", "ADAPTER_TYPECHECK_CMD": "npm run typecheck",
    "ADAPTER_TEST_CMD": "npm test", "ADAPTER_BUILD_CMD": "npm run build",
    "ADAPTER_ALLOWED_TOOLS": "Bash(npm run check),Bash(git status*),Bash(git diff*),Bash(git log*)",
    "ADAPTER_SYSTEM_PROMPT": "project scope and shared rules",
    "ADAPTER_DB_VERSION": "17", "ADAPTER_CI_ONLY_DB_PASSWORD": "ci-throwaway",
}
PLACEHOLDER = re.compile(r"<([A-Z][A-Z0-9_]*)>")
failures, passed = [], 0


def check(name, cond, detail=""):
    global passed
    if cond:
        passed += 1
        print(f"ok: {name}")
    else:
        failures.append(name)
        print(f"FAIL: {name} {detail}", file=sys.stderr)


def render(path):
    text = (KIT / path).read_text()
    unknown = sorted({m for m in PLACEHOLDER.findall(text) if m not in VALUES})
    check(f"{path}: only documented placeholders", not unknown, f"unknown={unknown}")
    out = PLACEHOLDER.sub(lambda m: VALUES.get(m.group(1), m.group(0)), text)
    check(f"{path}: no unresolved placeholder after render", not PLACEHOLDER.search(out))
    return text, out


def sh(cmd, env=None, cwd=None, **kw):
    return subprocess.run(cmd, env=env, cwd=cwd, capture_output=True, text=True, **kw)


# ---------- parse rendered YAML / JSON ----------
raw_wf, wf_text = render("claude-cloud/claude.yml.template")
raw_ci, ci_text = render("ci/ci.yml.template")
wf, ci = yaml.safe_load(wf_text), yaml.safe_load(ci_text)
check("rendered claude.yml parses", isinstance(wf, dict))
check("rendered ci.yml parses", isinstance(ci, dict))
settings = json.loads((KIT / "plugins/settings.json.template").read_text())
check("settings.json parses", "extraKnownMarketplaces" in settings)
check("unrendered templates still contain placeholders", PLACEHOLDER.search(raw_wf) and PLACEHOLDER.search(raw_ci))

job = wf["jobs"]["claude"]
steps = job["steps"]
triggers = wf.get(True, wf.get("on"))  # PyYAML parses `on` as True
check("only issue_comment trigger", list(triggers) == ["issue_comment"])
check("serialised, no cancel", job["concurrency"]["cancel-in-progress"] is False)
check("least privilege permissions", job["permissions"] == {
    "contents": "write", "pull-requests": "write", "issues": "write", "id-token": "write", "actions": "read"})
names = [s.get("name") for s in steps]
claim_i = names.index("Claim dispatch once")
check("validate runs before claim", names.index("Validate continuation target") < claim_i)
gated = all("steps.dispatch.outputs.proceed == 'true'" in str(s.get("if", "")) for s in steps[claim_i + 1:])
check("every step after claim is gated on proceed", gated)
uses = [s["uses"] for s in steps if "uses" in s]
check("all actions pinned to 40-hex SHA", all(re.search(r"@[0-9a-f]{40}$", u) for u in uses), str(uses))
checkout = next(s for s in steps if s.get("uses", "").startswith("actions/checkout"))
check("checkout: no persisted creds, trusted base", checkout["with"]["persist-credentials"] is False and checkout["with"]["ref"] == "main")
claude_step = steps[-1]
check("claude step uses OAuth secret only", claude_step["with"]["claude_code_oauth_token"] == "${{ secrets.CLAUDE_CODE_OAUTH_TOKEN }}"
      and re.findall(r"secrets\.(\w+)", wf_text) == ["CLAUDE_CODE_OAUTH_TOKEN"] and not re.search(r"ANTHROPIC_API_KEY|api_key", wf_text))
args = claude_step["with"]["claude_args"]
check("allowedTools is an explicit allowlist (no Bash(*), merge, deploy)",
      '--allowedTools "' in args and not re.search(r"Bash\(\*\)|--dangerously|gh pr merge|--auto|vercel|supabase db push", args))
check("ci.yml has read-only permissions and SHA pins", ci["permissions"] == {"contents": "read"}
      and all(re.search(r"@[0-9a-f]{40}$", s["uses"]) for s in ci["jobs"]["app"]["steps"] if "uses" in s))
check("marketplaces pinned to 40-hex", all(re.fullmatch(r"[0-9a-f]{40}", v["source"]["ref"]) for v in settings["extraKnownMarketplaces"].values()))
check("enabled plugins all have a marketplace", all(k.split("@")[1] in settings["extraKnownMarketplaces"] for k in settings["enabledPlugins"]))


# ---------- 1. `if:` guard against mock events ----------
def starts_with(a, b):
    return isinstance(a, str) and a.lower().startswith(b.lower())


def evaluate(expr, event):
    ctx = {"repository": event["repository"]["full_name"], "event": event}

    def G(path):
        cur = ctx
        for k in path.split(".")[1:]:
            cur = cur.get(k) if isinstance(cur, dict) else None
        return cur

    py = re.sub(r"\s+", " ", expr.strip())
    py = re.sub(r"\bgithub((?:\.[A-Za-z_]+)+)", lambda m: f'G("github{m.group(1)}")', py)
    py = py.replace("&&", " and ").replace("||", " or ")
    return bool(eval(py, {"G": G, "startsWith": starts_with}))


def event(**o):
    e = {"repository": {"full_name": FULL}, "sender": {"login": OWNER},
         "comment": {"id": 100, "body": "@claude do the task", "user": {"login": OWNER}, "author_association": "OWNER"},
         "issue": {"number": 5, "user": {"login": OWNER, "id": 1}}}
    for path, v in o.items():
        cur = e
        *ks, last = path.split("__")
        for k in ks:
            cur = cur.setdefault(k, {})
        cur[last] = v
    return e


pr = {"url": "https://example.invalid/pr"}
bot = {"login": "claude[bot]", "id": BOT_ID}
guard = job["if"]
cases = [
    ("owner on own issue", event(), True),
    ("non-owner commenter", event(comment__user={"login": "mallory"}, sender={"login": "mallory"}, comment__author_association="NONE"), False),
    ("owner comment but different sender", event(sender={"login": "mallory"}), False),
    ("author_association not OWNER", event(comment__author_association="MEMBER"), False),
    ("wrong repository", event(repository={"full_name": "other/repo"}), False),
    ("body lacks '@claude ' prefix", event(comment__body="please @claude do it"), False),
    ("'@claudeX' (no space)", event(comment__body="@claudeX run"), False),
    ("issue authored by someone else", event(issue__user={"login": "mallory", "id": 2}), False),
    ("PR authored by claude[bot] right id", event(issue={"number": 5, "user": bot, "pull_request": pr}), True),
    ("PR authored by claude[bot] wrong id", event(issue={"number": 5, "user": {**bot, "id": 1}, "pull_request": pr}), False),
    ("PR authored by other user", event(issue={"number": 5, "user": {"login": "mallory", "id": 2}, "pull_request": pr}), False),
    ("owner-authored PR", event(issue={"number": 5, "user": {"login": OWNER, "id": 1}, "pull_request": pr}), True),
]
for name, ev, want in cases:
    check(f"guard: {name} -> {'run' if want else 'skip'}", evaluate(guard, ev) is want)

# ---------- mock gh ----------
MOCK_GH = r'''#!/usr/bin/env bash
d="$MOCK_DIR"; args="$*"; echo "$args" >> "$d/calls"
case "$args" in
  *"--method POST"*) [ -f "$d/fail_post" ] && exit 1; echo "$args" >> "$d/posts"; cat "$d/post_response.json" ;;
  *"/pulls/"*) [ -f "$d/fail_pr" ] && exit 1; cat "$d/pr.json" ;;
  *"/reactions"*) [ -f "$d/fail_reactions" ] && exit 1
    id=$(sed -E 's#.*comments/([0-9]+)/reactions.*#\1#' <<<"$args"); cat "$d/reactions_$id.json" 2>/dev/null || echo '[]' ;;
  *"/comments?"*) [ -f "$d/fail_comments" ] && exit 1; cat "$d/comments.json" ;;
  *) exit 1 ;;
esac
'''


def step_script(name):
    return next(s["run"] for s in steps if s.get("name") == name)


def mock_env(tmp):
    bindir = tmp / "bin"
    bindir.mkdir()
    g = bindir / "gh"
    g.write_text(MOCK_GH)
    g.chmod(g.stat().st_mode | stat.S_IEXEC)
    return {"PATH": f"{bindir}:/usr/bin:/bin", "MOCK_DIR": str(tmp), "GH_TOKEN": "x"}


# ---------- 2. Validate continuation target ----------
def pr_json(**o):
    p = {"state": "open", "head": {"repo": {"full_name": FULL}, "ref": "feature/x"},
         "base": {"repo": {"full_name": FULL}, "ref": "main"}, "user": {"login": OWNER, "id": 1}}
    for path, v in o.items():
        cur = p
        *ks, last = path.split("__")
        for k in ks:
            cur = cur[k]
        cur[last] = v
    return p


def run_validate(pr, fail_api=False, number="7", repo=FULL):
    with tempfile.TemporaryDirectory() as t:
        tmp = Path(t)
        env = mock_env(tmp) | {"PR_NUMBER": number, "EXPECTED_REPO": repo}
        (tmp / "pr.json").write_text(json.dumps(pr))
        if fail_api:
            (tmp / "fail_pr").write_text("")
        return sh(["bash", "-c", step_script("Validate continuation target")], env=env).returncode


botpr = {"login": "claude[bot]", "id": BOT_ID}
vcases = [
    ("owner PR on feature branch", pr_json(), {}, 0),
    ("claude[bot] PR right id + claude/ branch", pr_json(user=botpr, head__ref="claude/issue-1"), {}, 0),
    ("claude[bot] PR wrong id", pr_json(user={**botpr, "id": 9}, head__ref="claude/issue-1"), {}, 1),
    ("claude[bot] PR non-claude/ branch", pr_json(user=botpr), {}, 1),
    ("PR by another user", pr_json(user={"login": "mallory", "id": 2}), {}, 1),
    ("fork head repo", pr_json(head__repo={"full_name": "fork/x"}), {}, 1),
    ("wrong base repo", pr_json(base__repo={"full_name": "other/x"}), {}, 1),
    ("wrong repo vs EXPECTED_REPO", pr_json(), {"repo": "other/x"}, 1),
    ("base is not main", pr_json(base__ref="develop"), {}, 1),
    ("head is main", pr_json(head__ref="main"), {}, 1),
    ("closed PR", pr_json(state="closed"), {}, 1),
    ("non-numeric PR number", pr_json(), {"number": "7; echo pwn"}, 1),
    ("API failure (fail closed)", pr_json(), {"fail_api": True}, 1),
]
for name, p, kw, want_rc in vcases:
    rc = run_validate(p, **kw)
    check(f"validate: {name} -> {'pass' if want_rc == 0 else 'fail closed'}", (rc == 0) == (want_rc == 0), f"rc={rc}")

# ---------- 3. Claim dispatch (receipt / dedup / rerun / API failure) ----------
RECEIPT = [{"content": "rocket", "user": {"login": "github-actions[bot]", "id": 41898282}}]
POST_OK = {"content": "rocket", "user": {"login": "github-actions[bot]", "id": 41898282}}


def c(id_, body="@claude do the task", login=OWNER, assoc="OWNER"):
    return {"id": id_, "body": body, "user": {"login": login}, "author_association": assoc}


def run_claim(comments, reactions=None, fail=(), post=POST_OK, comment_id="100", body="@claude do the task"):
    with tempfile.TemporaryDirectory() as t:
        tmp = Path(t)
        out, ev = tmp / "out", tmp / "event.json"
        ev.write_text(json.dumps({"comment": {"id": int(comment_id) if comment_id.isdigit() else 0, "body": body}}))
        out.write_text("")
        (tmp / "comments.json").write_text(json.dumps(comments))
        (tmp / "post_response.json").write_text(json.dumps(post))
        for k, v in (reactions or {}).items():
            (tmp / f"reactions_{k}.json").write_text(json.dumps(v))
        for f in fail:
            (tmp / f"fail_{f}").write_text("")
        env = mock_env(tmp) | {"REPO": FULL, "COMMENT_ID": comment_id, "ISSUE_NUMBER": "5",
                               "GITHUB_OUTPUT": str(out), "GITHUB_EVENT_PATH": str(ev)}
        r = sh(["bash", "-c", step_script("Claim dispatch once")], env=env)
        posts = (tmp / "posts").read_text().count("\n") if (tmp / "posts").exists() else 0
        return r.returncode, out.read_text().strip(), posts


rc, o, p = run_claim([c(100)])
check("claim: first owner command -> proceed=true, exactly one receipt posted", (rc, o, p) == (0, "proceed=true", 1), f"{(rc, o, p)}")
rc, o, p = run_claim([c(100)], reactions={"100": RECEIPT})
check("claim: rerun of claimed event -> proceed=false, no new receipt", (rc, o, p) == (0, "proceed=false", 0), f"{(rc, o, p)}")
rc, o, p = run_claim([c(90), c(100)], reactions={"90": RECEIPT})
check("claim: identical earlier owner command already claimed -> duplicate", (rc, o, p) == (0, "proceed=false", 0), f"{(rc, o, p)}")
rc, o, p = run_claim([c(90, body="@claude another task"), c(100)], reactions={"90": RECEIPT})
check("claim: a different owner command is not discarded", (rc, o, p) == (0, "proceed=true", 1), f"{(rc, o, p)}")
rc, o, p = run_claim([c(100)], reactions={"100": [{"content": "rocket", "user": {"login": "mallory", "id": 7}}]})
check("claim: rocket from a non-Actions user is not a receipt", (rc, o, p) == (0, "proceed=true", 1), f"{(rc, o, p)}")
rc, o, p = run_claim([c(100)], reactions={"100": [{"content": "+1", "user": RECEIPT[0]["user"]}]})
check("claim: non-rocket reaction is not a receipt", (rc, o, p) == (0, "proceed=true", 1), f"{(rc, o, p)}")
rc, o, p = run_claim([c(80, login="mallory", assoc="NONE"), c(100)], reactions={"80": RECEIPT})
check("claim: receipt on a non-owner comment does not block the owner", (rc, o, p) == (0, "proceed=true", 1), f"{(rc, o, p)}")
for label, kw in [("comment list API failure", {"fail": ("comments",)}), ("reactions API failure", {"fail": ("reactions",)}),
                  ("receipt POST failure", {"fail": ("post",)}),
                  ("receipt POST returns wrong user", {"post": {"content": "rocket", "user": {"login": "mallory", "id": 7}}}),
                  ("non-numeric comment id", {"comment_id": "1; echo pwn"})]:
    rc, o, p = run_claim([c(100)], **kw)
    check(f"claim: {label} -> fail closed (non-zero, never proceed=true)", rc != 0 and "proceed=true" not in o, f"{(rc, o, p)}")

# ---------- 4. bootstrap modes against shim uv/specify ----------
UV_SHIM = '''#!/usr/bin/env bash
echo "uv $(cat "$SHIM/uv_v") (shim)"
if [ "$1 $2" = "tool install" ]; then echo "$*" >> "$SHIM/tool_install"; [ -f "$SHIM/install_fixes" ] && cp "$SHIM/specify_target" "$SHIM/specify_v"; fi
exit 0
'''
SPECIFY_SHIM = '''#!/usr/bin/env bash
if [ "$1" = version ]; then echo "│     CLI Version    $(cat "$SHIM/specify_v")     │"; exit 0; fi
if [ "$1" = init ]; then echo "$*" >> "$SHIM/init_calls"; mkdir -p .specify/memory
  : > .specify/memory/constitution.md; for s in analyze checklist clarify constitution converge implement plan specify tasks; do
  mkdir -p ".claude/skills/speckit-$s"; : > ".claude/skills/speckit-$s/SKILL.md"; done; exit 0; fi
'''
FAIL_SHIM = "#!/usr/bin/env bash\nexit 1\n"
SKILLS = "analyze checklist clarify constitution converge implement plan specify tasks".split()
boot = (KIT / "spec-kit/speckit-bootstrap.sh.template")
check("bootstrap pins unchanged", all(x in boot.read_text() for x in
      ['SPECKIT_VERSION="1.5.0"', 'SPECKIT_COMMIT="5e688358d1b016b4ea9ff0c06d463e0a526bdecf"', 'UV_VERSION="0.13.15"']))


def run_boot(mode, uv_v="0.13.15", spec_v="1.5.0", specify=True, assets=True, skip=None, no_pip=False, installer_fixes=False):
    with tempfile.TemporaryDirectory() as t:
        tmp = Path(t)
        shim, repo, home = tmp / "shim", tmp / "repo", tmp / "home"
        for d in (shim, repo, home):
            d.mkdir()

        def put(name, body):
            f = shim / name
            f.write_text(body)
            f.chmod(0o755)
        put("uv", UV_SHIM)
        if specify:
            put("specify", SPECIFY_SHIM)
        if no_pip:
            put("python3", FAIL_SHIM)
            put("pipx", FAIL_SHIM)
        for n, v in (("uv_v", uv_v), ("specify_v", spec_v), ("specify_target", "1.5.0")):
            (shim / n).write_text(v)
        if installer_fixes:
            (shim / "install_fixes").write_text("")
        if assets:
            (repo / ".specify/memory").mkdir(parents=True)
            (repo / ".specify/memory/constitution.md").write_text("")
            for s in SKILLS:
                if s != skip:
                    (repo / f".claude/skills/speckit-{s}").mkdir(parents=True)
                    (repo / f".claude/skills/speckit-{s}/SKILL.md").write_text("")
        env = {"PATH": f"{shim}:/usr/bin:/bin", "HOME": str(home), "SHIM": str(shim)}
        r = sh(["bash", str(boot)] + ([mode] if mode else []), env=env, cwd=repo)
        rd = lambda n: (shim / n).read_text() if (shim / n).exists() else ""
        return r.returncode, rd("tool_install"), rd("init_calls"), r.stderr


rc, *_ = run_boot("verify")
check("bootstrap verify: exact uv/specify + constitution + 9 skills -> ok", rc == 0)
rc, *_ = run_boot("--check")
check("bootstrap --check alias works", rc == 0)
check("bootstrap verify: wrong preinstalled uv -> fail", run_boot("verify", uv_v="0.13.14")[0] != 0)
check("bootstrap verify: wrong preinstalled specify -> fail", run_boot("verify", spec_v="1.4.0")[0] != 0)
check("bootstrap verify: specify missing -> fail", run_boot("verify", specify=False)[0] != 0)
check("bootstrap verify: empty repo (no constitution/skills) -> fail", run_boot("verify", assets=False)[0] != 0)
for s in SKILLS:
    check(f"bootstrap verify: missing skill speckit-{s} -> fail", run_boot("verify", skip=s)[0] != 0)
check("bootstrap: no mode -> usage exit 2", run_boot(None)[0] == 2)
check("bootstrap: unknown mode -> exit 2", run_boot("bogus")[0] == 2)
rc, ti, _, err = run_boot("install", uv_v="0.9.0", no_pip=True)
check("bootstrap install: wrong preinstalled uv that cannot be fixed -> fail before installing specify", rc != 0 and ti == "", err)
rc, ti, _, err = run_boot("install", spec_v="1.4.0")
check("bootstrap install: wrong preinstalled specify not replaced -> fail", rc != 0 and "--force" in ti and "@5e688358d1b016b4ea9ff0c06d463e0a526bdecf" in ti, err)
rc, ti, _, err = run_boot("install", spec_v="1.4.0", installer_fixes=True)
check("bootstrap install: replaces wrong specify with --force from the pinned commit", rc == 0 and "--force" in ti and "5e688358d1b016b4ea9ff0c06d463e0a526bdecf" in ti, err)
rc, _, ic, err = run_boot("init", assets=False)
check("bootstrap init: empty repo scaffolds with claude integration", rc == 0 and "init --here --force --integration claude --ignore-agent-tools" in ic, err)
rc, _, ic, _ = run_boot("init", spec_v="1.4.0", assets=False)
check("bootstrap init: refuses without the exact specify", rc != 0 and ic == "")
rc, _, ic, err = run_boot("all", assets=False, spec_v="1.4.0", installer_fixes=True)
check("bootstrap all: empty repo -> install, init, verify", rc == 0 and ic != "", err)
rc, _, ic, _ = run_boot("all")
check("bootstrap all: assets present -> no re-init", rc == 0 and ic == "")

print(f"\n{passed} passed, {len(failures)} failed")
if failures:
    print("FAILED: " + "; ".join(failures), file=sys.stderr)
    sys.exit(1)
