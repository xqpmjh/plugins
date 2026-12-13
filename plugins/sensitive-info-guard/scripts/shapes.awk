# Personal-data shapes in added lines; prints "<basename><TAB><label>" once per file
# and label, never a value. Run: awk -v off=... -v ignore=<file> -f shapes.awk FILE...

function hit(label,    k, n, p) {
  if (index(" " off " ", " " label " ") > 0) return
  k = FILENAME SUBSEP label
  if (k in seen) return
  seen[k] = 1
  n = split(FILENAME, p, "/")
  print p[n] "\t" label
}

# 11 digits with an assigned mobile prefix.
function is_mobile(t) {
  return length(t) == 11 && t ~ /^[0-9]+$/ &&
    substr(t, 1, 3) ~ /^(13[0-9]|14[5-9]|15[0-35-9]|16[2567]|17[0-8]|18[0-9]|19[0-35-9])$/
}

# 18 characters: valid birth date and the ISO 7064 mod 11-2 check character.
function is_idcard(t,    i, s, mo, dy, y, mday, w, c) {
  if (length(t) != 18 || t !~ /^[1-9][0-9]+[0-9Xx]$/ || substr(t, 1, 17) !~ /^[0-9]+$/) return 0
  if (substr(t, 7, 2) !~ /^(18|19|20)$/) return 0
  mo = substr(t, 11, 2) + 0
  dy = substr(t, 13, 2) + 0
  if (mo < 1 || mo > 12 || dy < 1) return 0
  split("31 28 31 30 31 30 31 31 30 31 30 31", mday, " ")
  y = substr(t, 7, 4) + 0
  if (y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)) mday[2] = 29
  if (dy > mday[mo]) return 0
  split("7 9 10 5 8 4 2 1 6 3 7 9 10 5 8 4 2", w, " ")
  s = 0
  for (i = 1; i <= 17; i++) s += substr(t, i, 1) * w[i]
  c = substr("10X98765432", (s % 11) + 1, 1)
  return toupper(substr(t, 18, 1)) == c
}

# 16 or 19 digits starting 3-6, passing Luhn, not one repeated digit. The leading-digit
# limit keeps 19-digit snowflake ids (they start with 1) out.
function is_bankcard(t,    i, n, d, s, alt, rest) {
  n = length(t)
  if ((n != 16 && n != 19) || t !~ /^[3-6][0-9]+$/) return 0
  rest = t
  gsub(substr(t, 1, 1), "", rest)
  if (rest == "") return 0
  s = 0
  alt = 0
  for (i = n; i >= 1; i--) {
    d = substr(t, i, 1) + 0
    if (alt) { d *= 2; if (d > 9) d -= 9 }
    s += d
    alt = !alt
  }
  return s % 10 == 0
}

function benign_email(m,    l, at, user, dom) {
  l = tolower(m)
  at = index(l, "@")
  user = substr(l, 1, at - 1)
  dom = substr(l, at + 1)
  if (user == "git" || user ~ /^(no-?reply|donotreply|do-not-reply)$/) return 1
  if (dom ~ /(^|\.)example\.(com|org|net)$/ || dom ~ /\.(test|invalid|localhost|example)$/) return 1
  if (dom ~ /(^|\.)noreply\./ || dom == "localhost") return 1
  if (dom ~ /\.(tld|local|lan|localdomain)$/) return 1
  if (dom ~ /(^|\.)(domain|your-domain|yourdomain)\./) return 1
  return 0
}

function scan_email(s,    rest, m) {
  rest = s
  while (match(rest, /[A-Za-z0-9._%+-]+@[A-Za-z][A-Za-z0-9-]*(\.[A-Za-z0-9-]+)*\.[A-Za-z][A-Za-z]+/)) {
    m = substr(rest, RSTART, RLENGTH)
    rest = substr(rest, RSTART + RLENGTH)
    if (!benign_email(m)) return 1
  }
  return 0
}

# Dotted quad, octets 0-255, no leading zeros, not inside a longer dotted/alnum token;
# skips loopback, unspecified, multicast/reserved and documentation ranges.
function scan_ipv4(s,    pos, abs, len, m, o, i, pre, post, post2, ok) {
  pos = 1
  while (match(substr(s, pos), /[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+/)) {
    abs = pos + RSTART - 1
    len = RLENGTH
    m = substr(s, abs, len)
    pos = abs + len
    pre = abs > 1 ? substr(s, abs - 1, 1) : ""
    post = substr(s, abs + len, 1)
    post2 = substr(s, abs + len + 1, 1)
    if (pre ~ /[0-9A-Za-z.]/) continue
    if (post ~ /[A-Za-z0-9]/ || (post == "." && post2 ~ /[0-9]/)) continue
    split(m, o, ".")
    ok = 1
    for (i = 1; i <= 4; i++) {
      if (length(o[i]) > 3 || (length(o[i]) > 1 && substr(o[i], 1, 1) == "0") || o[i] + 0 > 255) ok = 0
    }
    if (!ok) continue
    if (o[1] + 0 == 0 || o[1] + 0 == 127 || o[1] + 0 >= 224) continue
    if (o[1] == 192 && o[2] == 0 && o[3] == 2) continue
    if (o[1] == 198 && o[2] == 51 && o[3] == 100) continue
    if (o[1] == 203 && o[2] == 0 && o[3] == 113) continue
    return 1
  }
  return 0
}

# Six colon-separated hex pairs, not part of a longer hex/colon run; all-00 and all-ff skipped.
function scan_mac(s,    pos, abs, m, pre, post, l, q1, q0) {
  pos = 1
  while (match(substr(s, pos), /[0-9A-Fa-f][0-9A-Fa-f](:[0-9A-Fa-f][0-9A-Fa-f])+/)) {
    abs = pos + RSTART - 1
    m = substr(s, abs, RLENGTH)
    pos = abs + RLENGTH
    # A 7-pair run glued to a word ("mac:3c:...") hides a MAC after its first pair.
    if (length(m) == 20) {
      pre = abs > 1 ? substr(s, abs - 1, 1) : ""
      if (pre ~ /[0-9A-Za-z]/ && pre !~ /[0-9A-Fa-f]/) {
        abs = abs + 3
        m = substr(s, abs, 17)
      }
    }
    if (length(m) != 17) continue
    pre = abs > 1 ? substr(s, abs - 1, 1) : ""
    post = substr(s, abs + 17, 1)
    if (pre ~ /[0-9A-Fa-f]/ || post ~ /[0-9A-Fa-f:]/) continue
    if (pre == ":") {
      q1 = abs > 3 ? substr(s, abs - 3, 2) : ""
      q0 = abs > 4 ? substr(s, abs - 4, 1) : ""
      if (q1 ~ /^[0-9A-Fa-f][0-9A-Fa-f]$/ && (q0 == "" || q0 ~ /[0-9A-Fa-f:]/)) continue
    }
    l = tolower(m)
    if (l == "00:00:00:00:00:00" || l == "ff:ff:ff:ff:ff:ff") continue
    return 1
  }
  return 0
}

BEGIN {
  if (ignore != "") {
    while ((getline line < ignore) > 0) {
      sub(/#.*/, "", line)
      k = split(line, parts, /[ \t\r]+/)
      for (i = 1; i <= k; i++) if (parts[i] != "") off = off " " parts[i]
    }
    close(ignore)
  }
}

{
  n = split($0, tok, /[^0-9A-Za-z]+/)
  for (i = 1; i <= n; i++) {
    t = tok[i]
    l = length(t)
    if (l == 11 && is_mobile(t)) hit("cn-mobile")
    else if (l == 18 && is_idcard(t)) hit("cn-id-card")
    else if ((l == 16 || l == 19) && is_bankcard(t)) hit("bank-card")
  }
  if (index($0, "@") > 0 && scan_email($0)) hit("email")
  if (index($0, ".") > 0 && scan_ipv4($0)) hit("ipv4")
  if (index($0, ":") > 0 && scan_mac($0)) hit("mac-address")
}
