#!/usr/bin/env python3
import os, shlex, subprocess, sys, time

EMPTY_TREE = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"


def git(prefix, *args):
    try:
        return subprocess.run(["git"] + prefix + list(args), capture_output=True, text=True)
    except OSError:
        return None


def git_input(prefix, args, text):
    try:
        return subprocess.run(["git"] + prefix + list(args), input=text, capture_output=True, text=True)
    except OSError:
        return None


ANSI_SIMPLE = {
    "a": "\a", "b": "\b", "e": "\x1b", "E": "\x1b", "f": "\f", "n": "\n",
    "r": "\r", "t": "\t", "v": "\v", "\\": "\\", "'": "'", '"': '"', "?": "?",
}


def decode_ansi(body):
    out, k = [], 0
    while k < len(body):
        c = body[k]
        if c != "\\":
            out.append(c)
            k += 1
            continue
        k += 1
        if k >= len(body):
            break
        e = body[k]
        k += 1
        if e in ANSI_SIMPLE:
            out.append(ANSI_SIMPLE[e])
        elif e in "01234567":
            digits = e
            while k < len(body) and len(digits) < 3 and body[k] in "01234567":
                digits += body[k]
                k += 1
            out.append(chr(int(digits, 8) & 0xff))
        elif e in ("x", "u", "U"):
            limit = {"x": 2, "u": 4, "U": 8}[e]
            digits = ""
            while k < len(body) and len(digits) < limit and body[k] in "0123456789abcdefABCDEF":
                digits += body[k]
                k += 1
            try:
                out.append(chr(int(digits, 16)) if digits else e)
            except ValueError:
                out.append(e)
        elif e == "c" and k < len(body):
            out.append(chr(ord(body[k].upper()) & 0x1f))
            k += 1
        else:
            out.append("\\" + e)
    return "".join(out)


SHELLS = {"bash", "sh", "zsh", "dash", "ksh", "mksh", "fish", "ash"}
WRAPPERS = {"{", "}", "then", "do", "else", "elif", "if", "while", "until", "!", "time", "command", "env"}
UNSUPPORTED_PUSH_OPTIONS = {"--all", "--mirror", "--tags", "--follow-tags"}


def is_env_assignment(word):
    if "=" not in word or word.startswith("-"):
        return False
    name = word.split("=", 1)[0]
    return bool(name) and not name[0].isdigit() and all(c.isalnum() or c == "_" for c in name)


def safe_arg(value):
    return all(ord(c) >= 32 and c != "\x7f" for c in value)


def is_oid(value):
    return len(value) in (40, 64) and all(c in "0123456789abcdef" for c in value)


def looks_like_git_push(words):
    has_git = any(os.path.basename(w) in ("git", "git.exe") for w in words)
    return has_git and "push" in words


def repo_root(prefix):
    res = git(prefix, "rev-parse", "--show-toplevel")
    if res is None or res.returncode != 0:
        return None
    path = res.stdout.rstrip("\n")
    if not path or not os.path.isdir(path) or "\t" in path or "\n" in path or "\r" in path:
        return None
    return path


def resolve_commit(prefix, ref):
    res = git(prefix, "rev-parse", "--verify", "--quiet", "--end-of-options", ref + "^{commit}")
    oid = res.stdout.strip() if res is not None and res.returncode == 0 else ""
    return oid if is_oid(oid) else None


def ref_targets(prefix, patterns):
    if not patterns:
        return []
    res = git(prefix, "for-each-ref", "--sort=-creatordate",
              "--format=%(objecttype) %(refname) %(objectname) %(*objecttype) %(*objectname)", *patterns)
    if res is None or res.returncode != 0:
        return []
    targets = []
    for line in res.stdout.splitlines():
        parts = line.split(" ", 4)
        if len(parts) != 5:
            continue
        objtype, ref, objname, peeled_type, peeled_oid = parts
        ref = ref.strip()
        if not ref or not safe_arg(ref):
            continue
        if objtype == "commit" and is_oid(objname):
            oid = objname
        elif objtype == "tag" and peeled_type == "commit" and is_oid(peeled_oid):
            oid = peeled_oid
        elif objtype == "tag":
            oid = resolve_commit(prefix, ref)
        else:
            oid = None
        if oid:
            targets.append((ref, oid, objtype))
    return targets


def tags_not_on_remote(prefix, remote, oids):
    if not oids:
        return set()
    res = git_input(prefix, ["rev-list", "--stdin", "--not", "--remotes=%s" % remote],
                    "\n".join(oids) + "\n")
    if res is None or res.returncode != 0:
        return set(oids)
    return {line.strip() for line in res.stdout.splitlines() if is_oid(line.strip())}


def merged_tags(prefix, tips):
    names = set()
    for tip in tips:
        res = git(prefix, "for-each-ref", "--merged=" + tip, "--format=%(refname)", "refs/tags")
        if res is None or res.returncode != 0:
            continue
        for line in res.stdout.splitlines():
            line = line.strip()
            if line:
                names.add(line)
    return names


def effective_remote(prefix, current):
    keys = []
    if current:
        keys.append("branch.%s.pushRemote" % current)
    keys.append("remote.pushDefault")
    if current:
        keys.append("branch.%s.remote" % current)
    for key in keys:
        res = git(prefix, "config", "--get", key)
        value = res.stdout.strip() if res is not None and res.returncode == 0 else ""
        if value and value != "." and safe_arg(value) and not value.startswith("-"):
            return value
    return "origin"


def line_has_shell(cmd):
    try:
        words = shlex.split(cmd, posix=True)
    except ValueError:
        return True
    for w in words:
        if "=" in w and not w.startswith("-"):
            if all(c.isalnum() or c == "_" for c in w.split("=", 1)[0]) and not w[0].isdigit():
                continue
        if os.path.basename(w) in SHELLS:
            return True
    return False


def split_commands(text):
    parts, cur, quote, esc = [], [], None, False
    heredocs = []
    bad = False
    line_parts_start = 0
    i, n = 0, len(text)
    while i < n:
        ch = text[i]
        if esc:
            cur.append(ch)
            esc = False
            i += 1
        elif ch == "\\" and quote != "'":
            cur.append(ch)
            esc = True
            i += 1
        elif quote:
            cur.append(ch)
            if ch == quote:
                quote = None
            i += 1
        elif ch == "$" and i + 1 < n and text[i + 1] == "$":
            cur.append("$$")
            i += 2
        elif ch == "$" and i + 1 < n and text[i + 1] == "'":
            j = i + 2
            while j < n:
                if text[j] == "\\":
                    j += 2
                    continue
                if text[j] == "'":
                    break
                j += 1
            if j >= n:
                bad = True
                i = n
                continue
            cur.append(shlex.quote(decode_ansi(text[i + 2:j])))
            i = j + 1
        elif ch == "$" and i + 1 < n and text[i + 1] == '"':
            i += 1
        elif ch in ("'", '"'):
            quote = ch
            cur.append(ch)
            i += 1
        elif ch in "<>" or (ch == "&" and i + 1 < n and text[i + 1] == ">"):
            j = len(cur)
            while j > 0 and cur[j - 1].isdigit():
                j -= 1
            if j < len(cur) and (j == 0 or cur[j - 1].isspace()):
                del cur[j:]
            if ch == "&":
                op = "&>"
                i += 2
            else:
                start = i
                i += 1
                while i < n and text[i] in "<>&|":
                    i += 1
                op = text[start:i]
                if op == "<<" and i < n and text[i] == "-":
                    op = "<<-"
                    i += 1
            while i < n and text[i] in " \t\r":
                i += 1
            tstart = i
            if i < n and text[i] not in "\n;|&()<>":
                tq, te = None, False
                while i < n:
                    c = text[i]
                    if te:
                        te = False
                    elif c == "\\" and tq != "'":
                        te = True
                    elif tq:
                        if c == tq:
                            tq = None
                    elif c in ("'", '"'):
                        tq = c
                    elif c in " \t\r\n;|&()<>":
                        break
                    i += 1
                if tq or te:
                    bad = True
                if op in ("<<", "<<-"):
                    raw = text[tstart:i]
                    delim = raw.replace("\\", "").replace("'", "").replace('"', "")
                    heredocs.append((delim, op == "<<-"))
            elif op in ("<<", "<<-"):
                bad = True
        elif ch in "\n;|&()":
            parts.append("".join(cur))
            cur = []
            if ch == "\n" and heredocs:
                line_shell = line_has_shell(" ".join(parts[line_parts_start:]))
                body_start = i + 1
                i = body_start
                failed = False
                while heredocs:
                    delim, strip_tabs = heredocs.pop(0)
                    lines = []
                    found = False
                    while i < n:
                        end = text.find("\n", i)
                        if end == -1:
                            end = n
                        raw = text[i:end].rstrip("\r")
                        check = raw.lstrip("\t") if strip_tabs else raw
                        i = end + 1 if end < n else n
                        if check == delim:
                            found = True
                            break
                        if line_shell:
                            lines.append(raw)
                    if not found:
                        bad = True
                        failed = True
                        break
                    if line_shell and lines:
                        subparts, subbad = split_commands("\n".join(lines) + "\n")
                        parts.extend(subparts)
                        if subbad:
                            bad = True
                if failed:
                    i = body_start
                line_parts_start = len(parts)
                continue
            consumed_nl = ch == "\n"
            while i + 1 < n and text[i + 1] in "\n;|&()" and not (heredocs and text[i + 1] == "\n"):
                i += 1
                if text[i] == "\n":
                    consumed_nl = True
            i += 1
            if consumed_nl:
                line_parts_start = len(parts)
        elif ch == "#" and (not cur or cur[-1].isspace()):
            while i + 1 < n and text[i + 1] != "\n":
                i += 1
            i += 1
        else:
            cur.append(ch)
            i += 1
    parts.append("".join(cur))
    return parts, bad


cmd = os.environ.get("SIG_CMD", "")
parts, split_bad = split_commands(cmd)
pushes = []
parse_failed = split_bad
for seg in parts:
    try:
        words = shlex.split(seg, posix=True)
    except ValueError:
        parse_failed = True
        continue
    k = 0
    while k < len(words):
        w = words[k]
        if w in WRAPPERS or is_env_assignment(w):
            k += 1
            continue
        break
    if k >= len(words) or os.path.basename(words[k]) not in ("git", "git.exe"):
        if looks_like_git_push(words):
            parse_failed = True
        continue
    git_words = words[k + 1:]
    g = 0
    git_prefix = []
    while g < len(git_words) and git_words[g].startswith("-"):
        opt = git_words[g]
        if opt in ("-C", "-c", "--git-dir", "--work-tree", "--namespace", "--config-env"):
            if g + 1 < len(git_words):
                git_prefix.extend([opt, git_words[g + 1]])
            g += 2
        else:
            g += 1
    if g >= len(git_words) or git_words[g] != "push":
        if looks_like_git_push(words):
            parse_failed = True
        continue
    args = git_words[g + 1:]
    pos = []
    delete_flag = False
    unsupported = set()
    repo_opt = None
    take_value = {"-o", "--push-option", "--receive-pack", "--exec", "--upload-pack"}
    j = 0
    while j < len(args):
        a = args[j]
        if a == "--":
            pos.extend(args[j + 1:])
            break
        if a in ("--delete", "-d"):
            delete_flag = True
            j += 1
            continue
        if a in UNSUPPORTED_PUSH_OPTIONS:
            unsupported.add(a)
            j += 1
            continue
        if a == "--repo":
            if j + 1 < len(args):
                repo_opt = args[j + 1]
                j += 2
            else:
                j += 1
            continue
        if a.startswith("--repo="):
            repo_opt = a.split("=", 1)[1]
            j += 1
            continue
        if a.startswith("-"):
            j += 2 if a in take_value else 1
            continue
        pos.append(a)
        j += 1
    pushes.append((git_prefix, pos, delete_flag, unsupported, repo_opt))


def dest_name(dst, current):
    if dst in ("HEAD", "@"):
        return current
    if dst.startswith("refs/heads/"):
        return dst[len("refs/heads/"):]
    if dst.startswith("refs/"):
        return None
    if dst.startswith("heads/"):
        return dst[len("heads/"):]
    return dst or None


def outgoing_base(prefix, tip_ref, updated_refs, remote):
    # Start before the pushed commits: the oldest outgoing commit's parent using
    # the remote refs not updated by this command plus updated refs' old values.
    prefix_ref = "refs/remotes/%s/" % remote
    baselines = []
    listing = git(prefix, "for-each-ref", "--format=%(refname)", prefix_ref)
    if listing is not None and listing.returncode == 0:
        for name in listing.stdout.splitlines():
            name = name.strip()
            if not name or name.endswith("/HEAD") or name in updated_refs:
                continue
            baselines.append(name)
    for ref in sorted(updated_refs):
        if not ref.startswith(prefix_ref) or ref.endswith("/HEAD"):
            continue
        prev = git(prefix, "rev-parse", "--verify", "--quiet", "--end-of-options", ref + "@{1}")
        prev_oid = prev.stdout.strip() if prev is not None and prev.returncode == 0 else ""
        if is_oid(prev_oid):
            baselines.append(prev_oid)
    argv = ["rev-list", "--first-parent", tip_ref]
    if baselines:
        argv += ["--not"] + baselines
    rl = git(prefix, *argv)
    if rl is None or rl.returncode != 0:
        return "%s..%s" % (EMPTY_TREE, tip_ref) if is_oid(tip_ref) else None
    commits = [line.strip() for line in rl.stdout.splitlines() if is_oid(line.strip())]
    if not commits:
        return None
    par = git(prefix, "rev-parse", "--verify", "--quiet", "--end-of-options", commits[-1] + "^")
    par_oid = par.stdout.strip() if par is not None and par.returncode == 0 else ""
    base = par_oid if is_oid(par_oid) else EMPTY_TREE
    return "%s..%s" % (base, tip_ref) if is_oid(tip_ref) else None


work = []
updated_refs = set()
any_delete = False
fallback = parse_failed
fallback_repos = []


def mark_fallback(repo=None):
    global fallback
    if repo and safe_arg(repo) and os.path.isdir(repo):
        if repo not in fallback_repos:
            fallback_repos.append(repo)
    else:
        fallback = True


MAX_ENUMERATED = 50
MIN_ENUMERATED = 10
try:
    ENUM_TIME_BUDGET = max(0.0, float(os.environ.get("SIG_ENUM_TIME_BUDGET", "5")))
except ValueError:
    ENUM_TIME_BUDGET = 5.0
enum_deadline = None
enum_incomplete_reason = None


def set_enum_incomplete(reason):
    global enum_incomplete_reason
    if enum_incomplete_reason is None:
        enum_incomplete_reason = reason

for prefix, pos, delete_flag, unsupported, repo_opt in pushes:
    repo = repo_root(prefix)
    if unsupported:
        mark_fallback(repo)
    if delete_flag:
        any_delete = True
        continue
    if repo is None:
        fallback = True
        continue
    current_res = git(prefix, "symbolic-ref", "--quiet", "--short", "HEAD")
    current = current_res.stdout.strip() if current_res is not None and current_res.returncode == 0 else None
    if pos:
        remote = pos[0]
        specs = pos[1:]
    else:
        remote = repo_opt
        specs = []
    if remote is not None and (not remote or remote.startswith("-") or not safe_arg(remote)):
        mark_fallback(repo)
        remote = None
        specs = []
    if remote is None and unsupported:
        remote = effective_remote(prefix, current)
    if not specs and not unsupported:
        mark_fallback(repo)
        continue
    remote_ok = False
    if remote is not None:
        geturl = git(prefix, "remote", "get-url", remote)
        remote_ok = geturl is not None and geturl.returncode == 0
    pushed_tips = []
    for spec in specs:
        if not safe_arg(spec):
            mark_fallback(repo)
            continue
        s = spec[1:] if spec.startswith("+") else spec
        src, dst = s.split(":", 1) if ":" in s else (s, s)
        if not safe_arg(src) or not safe_arg(dst):
            mark_fallback(repo)
            continue
        dest = dest_name(dst, current)
        if dest and dest.startswith("-"):
            dest = None
        ref = "refs/remotes/%s/%s" % (remote, dest) if dest and remote_ok else None
        if ref:
            updated_refs.add(ref)
        if not src:
            any_delete = True
            continue
        work.append((prefix, repo, remote, remote_ok, src, ref, False))
        tip = resolve_commit(prefix, src)
        if tip and tip not in pushed_tips:
            pushed_tips.append(tip)
    if unsupported:
        if enum_deadline is None:
            enum_deadline = time.monotonic() + ENUM_TIME_BUDGET
        branches = []
        if "--all" in unsupported or "--mirror" in unsupported:
            branches = ref_targets(prefix, ["refs/heads"])
        tags = []
        if "--tags" in unsupported or "--mirror" in unsupported:
            tags = ref_targets(prefix, ["refs/tags"])
        elif "--follow-tags" in unsupported:
            tips = list(pushed_tips)
            if not specs:
                head = resolve_commit(prefix, "HEAD")
                if head and head not in tips:
                    tips.append(head)
            merged = merged_tags(prefix, tips)
            for ref, oid, objtype in ref_targets(prefix, ["refs/tags"]):
                if objtype == "tag" and ref in merged:
                    tags.append((ref, oid, objtype))
        kept_branches = []
        for ref, oid, _ in branches:
            if len(kept_branches) >= MIN_ENUMERATED and time.monotonic() > enum_deadline:
                set_enum_incomplete("time")
                break
            name = ref[len("refs/heads/"):] if ref.startswith("refs/heads/") else ref
            if remote_ok:
                tracking = "refs/remotes/%s/%s" % (remote, name)
                prev = git(prefix, "rev-parse", "--verify", "--quiet", "--end-of-options", tracking + "@{1}")
                prev_oid = prev.stdout.strip() if prev is not None and prev.returncode == 0 else ""
                if is_oid(prev_oid) and prev_oid == oid:
                    continue
            kept_branches.append((name, oid))
        tag_oids = [oid for _, oid, _ in tags]
        new_tag_oids = tags_not_on_remote(prefix, remote, tag_oids) if remote_ok else set(tag_oids)
        kept_tags = [(ref, oid) for ref, oid, _ in tags if oid in new_tag_oids]
        branch_count = 0
        for name, oid in kept_branches:
            if branch_count >= MAX_ENUMERATED:
                set_enum_incomplete("cap")
                break
            if branch_count >= MIN_ENUMERATED and time.monotonic() > enum_deadline:
                set_enum_incomplete("time")
                break
            if remote_ok:
                tracking = "refs/remotes/%s/%s" % (remote, name)
                updated_refs.add(tracking)
                work.append((prefix, repo, remote, remote_ok, oid, tracking, True))
            else:
                work.append((prefix, repo, remote, remote_ok, oid, None, True))
            branch_count += 1
        tag_count = 0
        for ref, oid in kept_tags:
            if tag_count >= MAX_ENUMERATED:
                set_enum_incomplete("cap")
                break
            if tag_count >= MIN_ENUMERATED and time.monotonic() > enum_deadline:
                set_enum_incomplete("time")
                break
            work.append((prefix, repo, remote, remote_ok, oid, None, True))
            tag_count += 1

ranges, enum_ranges, tips = [], [], []


def add_range(enum_flag, repo, rng):
    if enum_flag:
        enum_ranges.append((repo, rng))
    else:
        ranges.append((repo, rng))


enum_processed = 0
for prefix, repo, remote, remote_ok, src, ref, enum_flag in work:
    if enum_flag:
        if enum_processed >= MIN_ENUMERATED and enum_deadline is not None and time.monotonic() > enum_deadline:
            set_enum_incomplete("time")
            continue
        enum_processed += 1
    tip_oid = None
    if ref:
        tip_res = git(prefix, "rev-parse", "--verify", "--quiet", "--end-of-options", ref)
        cand = tip_res.stdout.strip() if tip_res is not None and tip_res.returncode == 0 else ""
        if is_oid(cand):
            tip_oid = cand
            prev = git(prefix, "rev-parse", "--verify", "--quiet", "--end-of-options", ref + "@{1}")
            prev_oid = prev.stdout.strip() if prev is not None and prev.returncode == 0 else ""
            if is_oid(prev_oid):
                add_range(enum_flag, repo, "%s..%s" % (prev_oid, tip_oid))
            else:
                rng = outgoing_base(prefix, tip_oid, updated_refs, remote)
                if rng is None:
                    mark_fallback(repo)
                else:
                    add_range(enum_flag, repo, rng)
    if tip_oid is None:
        src_res = git(prefix, "rev-parse", "--verify", "--quiet", "--end-of-options", src + "^{commit}")
        src_oid = src_res.stdout.strip() if src_res is not None and src_res.returncode == 0 else ""
        if is_oid(src_oid):
            if remote_ok:
                rng = outgoing_base(prefix, src_oid, updated_refs, remote)
                if rng is None:
                    mark_fallback(repo)
                else:
                    add_range(enum_flag, repo, rng)
                    tip_oid = src_oid
            else:
                add_range(enum_flag, repo, "%s..%s" % (EMPTY_TREE, src_oid))
                tip_oid = src_oid
        else:
            mark_fallback(repo)
            continue
    if tip_oid is None:
        mark_fallback(repo)
        continue
    short_res = git(prefix, "rev-parse", "--short", "--end-of-options", tip_oid)
    short = short_res.stdout.strip() if short_res is not None and short_res.returncode == 0 else ""
    if short and 4 <= len(short) <= 64 and all(c in "0123456789abcdef" for c in short):
        tips.append(short)

if fallback:
    print("fallback\t")
for repo in fallback_repos:
    print("fallback\t%s" % repo)
if enum_incomplete_reason:
    print("incomplete\t%s" % enum_incomplete_reason)
if not fallback and not fallback_repos and not ranges and not enum_ranges and any_delete:
    print("skip\t")
for repo, rng in ranges:
    print("range\t%s\t%s" % (repo, rng))
for repo, rng in enum_ranges:
    print("enum\t%s\t%s" % (repo, rng))
if tips:
    print("tip\t" + " ".join(tips))
