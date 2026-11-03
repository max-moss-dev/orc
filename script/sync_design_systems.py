#!/usr/bin/env python3
"""Regenerates Sources/Orc/Services/DesignSystemCatalog.swift from VoltAgent/awesome-design-md (MIT).

Each upstream DESIGN.md is 20-40 KB, far too big for a chat prompt, so this keeps the parts an agent needs to
reproduce a look: the one-paragraph description, colour tokens, type scale, radius and spacing scales, and the
first Do / Don't rules. Run `python3 script/sync_design_systems.py` to refresh; edit SYSTEMS to add or drop one.
"""
import re
import sys
import urllib.request
from pathlib import Path

RAW = "https://raw.githubusercontent.com/VoltAgent/awesome-design-md/main/design-md/{}/DESIGN.md"
# (id in the repo, display name, one-line mood shown in settings)
SYSTEMS = [
    ("linear.app", "Linear", "Near-black, precise, one lavender accent"),
    ("stripe", "Stripe", "Deep navy, electric indigo, soft gradients"),
    ("vercel", "Vercel", "Black and white, sharp, monochrome"),
    ("notion", "Notion", "Warm paper neutrals, quiet and editorial"),
    ("apple", "Apple", "Airy, large type, product-first"),
    ("raycast", "Raycast", "Dark glass, crisp keyboard-tool feel"),
    ("supabase", "Supabase", "Dark developer tool with a green accent"),
    ("claude", "Claude", "Warm cream, serif headlines, terracotta accent"),
    ("cursor", "Cursor", "Calm editor-like neutrals"),
    ("resend", "Resend", "Black canvas, mono details, minimal"),
    ("posthog", "PostHog", "Playful analytics, bold colour"),
    ("framer", "Framer", "Black, bold, motion-forward"),
    ("mintlify", "Mintlify", "Clean docs look, soft green accent"),
    ("airbnb", "Airbnb", "Friendly, photo-led, coral accent"),
    ("figma", "Figma", "Bright multicolour on clean white"),
]
OUT = Path(__file__).resolve().parent.parent / "Sources/Orc/Services/DesignSystemCatalog.swift"


def section(text, header):
    m = re.search(r"^%s\s*$(.*?)(?=^\w+:|\Z)" % re.escape(header), text, re.S | re.M)
    return m.group(1) if m else ""


def frontmatter(text):
    m = re.match(r"---\n(.*?)\n---", text, re.S)
    return m.group(1) if m else ""


def flat_block(fm, name):
    """Top-level `name:` block of simple `key: value` lines."""
    m = re.search(r"^%s:\n((?:[ ]{2}\S.*\n?)+)" % name, fm, re.M)
    out = []
    for line in (m.group(1).splitlines() if m else []):
        k = re.match(r"^  ([\w-]+):\s*\"?([^\"]+?)\"?\s*$", line)
        if k:
            out.append((k.group(1), k.group(2)))
    return out


def typography(fm):
    m = re.search(r"^typography:\n((?:[ ]{2}.*\n?)+)", fm, re.M)
    if not m:
        return []
    entries, cur = [], None
    for line in m.group(1).splitlines():
        h = re.match(r"^  ([\w-]+):\s*$", line)
        if h:
            cur = {"name": h.group(1)}
            entries.append(cur)
            continue
        p = re.match(r"^    (\w+):\s*\"?([^\"]+?)\"?\s*$", line)
        if p and cur is not None:
            cur[p.group(1)] = p.group(2)
    return entries


def rules(text, header, limit):
    m = re.search(r"^### %s\s*$(.*?)(?=^#{2,3} |\Z)" % header, text, re.S | re.M)
    items = re.findall(r"^- (.+)$", m.group(1), re.M) if m else []
    clean = [re.sub(r"\{(?:colors|rounded|typography|spacing)\.([\w-]+)\}", r"\1", re.sub(r"`", "", i)) for i in items]
    return [c[:170] for c in clean[:limit]]


def condense(repo_id, name, mood):
    text = urllib.request.urlopen(RAW.format(repo_id)).read().decode("utf-8")
    fm = frontmatter(text)
    desc = re.search(r"^description:\s*\"?(.+?)\"?\s*$", fm, re.M)
    desc = re.sub(r"\s+", " ", desc.group(1)).strip() if desc else mood
    if len(desc) > 420:
        desc = desc[:420].rsplit(" ", 1)[0] + "…"
    colors = " ".join("%s %s" % kv for kv in flat_block(fm, "colors")[:18])
    rounded = " ".join("%s %s" % kv for kv in flat_block(fm, "rounded")[:8])
    spacing = " ".join("%s %s" % kv for kv in flat_block(fm, "spacing")[:9])
    type_lines = []
    for t in typography(fm):
        if re.search(r"display|headline|title|body|caption|button|mono", t["name"]) and "fontSize" in t:
            bit = "%s %s/%s" % (t["name"], t.get("fontSize", ""), t.get("fontWeight", ""))
            if t.get("letterSpacing") and t["letterSpacing"] not in ("0", "0px", "normal"):
                bit += "/%s" % t["letterSpacing"]
            type_lines.append(bit)
    fonts = sorted({t.get("fontFamily", "").split(",")[0] for t in typography(fm) if t.get("fontFamily")})
    parts = ["%s: %s" % (name, desc)]
    if colors:
        parts.append("Colours: " + colors)
    if type_lines:
        parts.append("Type (brand fonts %s are not installed: use the system stack and keep the scale, weights and tracking): %s" % (", ".join(fonts[:3]), "; ".join(type_lines[:9])))
    if rounded:
        parts.append("Radius: " + rounded)
    if spacing:
        parts.append("Spacing: " + spacing)
    do, dont = rules(text, "Do", 5), rules(text, "Don't", 5)
    if do:
        parts.append("Do: " + " | ".join(do))
    if dont:
        parts.append("Don't: " + " | ".join(dont))
    return "\n".join(parts)


def main():
    blocks = []
    for repo_id, name, mood in SYSTEMS:
        try:
            body = condense(repo_id, name, mood)
        except Exception as error:  # keep going: one broken upstream file must not drop the catalog
            print("skip %s: %s" % (repo_id, error), file=sys.stderr)
            continue
        slug = re.sub(r"[^a-z0-9]+", "-", name.lower()).strip("-")
        blocks.append('        DesignSystem(id: "%s", name: "%s", mood: "%s", body: #"""\n%s\n"""#)' % (slug, name, mood, body))
    OUT.write_text(
        "// Generated by script/sync_design_systems.py from VoltAgent/awesome-design-md (MIT). Do not edit by hand.\n"
        "// These are style references: reproduce the look in original work, never a brand's logo or copy.\n\n"
        "extension DesignSystem {\n    static let catalog: [DesignSystem] = [\n%s\n    ]\n}\n" % ",\n".join(blocks)
    )
    print("wrote %d systems to %s" % (len(blocks), OUT))


if __name__ == "__main__":
    main()
