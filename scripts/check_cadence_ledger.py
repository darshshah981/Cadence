#!/usr/bin/env python3
"""Reconcile the numbered Cadence ledger with the checklist and its evidence.

The checklist owns state. Edit the finding and next action in the ledger,
then run this script with --refresh to update both ledger views. The
default check is read-only. --json emits the reconciled rows for a workbook.
"""
import argparse
from collections import Counter
import json
from pathlib import Path
import re

DOCS = Path(__file__).resolve().parents[1] / "docs"
CHECKLIST = "research/wispr-flow/CADENCE_COMPLETION_CHECKLIST.md"
LEDGER = DOCS / "cadence-169-ledger.md"
VERIFICATION_REPORT = DOCS / "cadence-62-verification.md"
AUDIT = "cadence-source-audit.md"
PROOF = "cadence-verification.md"
STATES = ["Verified", "Implemented but unverified", "Partially implemented", "Not started"]
AREAS = [
    (33, "Follow-up review"), (43, "Integration"), (62, "Two-document workflow"),
    (76, "Editor delivery"), (88, "Capture and offline use"), (100, "Writing intelligence"),
    (111, "Personalization"), (119, "Meetings and Calendar"), (127, "Interface and accessibility"),
    (137, "Privacy and recovery"), (149, "Performance and quality"), (164, "Release gates"),
    (169, "Final decisions"),
]
ROW = re.compile(
    r'^- \[([ x])\] <a name="task-(\d{3})"></a>\*\*\[(\d{3}) · ([a-zA-Z ]+)\]'
    r'\(\.\./\.\./([a-z-]+\.md)#item-(\d{3})\)\*\* · (product|evidence) — (.+)$'
)


def require(ok, message):
    if not ok:
        raise ValueError(message)


def original_rows():
    checklist = (DOCS / CHECKLIST).read_text()
    audit = (DOCS / AUDIT).read_text()
    proof = (DOCS / PROOF).read_text()
    ids = {f"{number:03d}" for number in range(1, 170)}
    audited = re.findall(r'<a name="item-(\d{3})"></a>', audit)
    require(set(audited) == ids and len(audited) == len(ids), "Source audit has missing or duplicate IDs")
    entries = {}
    for line in checklist.splitlines():
        if '<a name="task-' not in line:
            continue
        match = ROW.fullmatch(line)
        require(match is not None, f"Malformed checklist row: {line[:70]}")
        mark, number, label, state, source, target, kind, requirement = match.groups()
        require(number == label == target and number not in entries, f"Conflicting ID {number}")
        require(state in STATES and (state == "Verified") == (mark == "x"), f"Status mismatch for {number}")
        require(source == (PROOF if mark == "x" else AUDIT), f"Evidence link mismatch for {number}")
        if mark == "x":
            require(proof.count(f'<a name="item-{number}"></a>') == 1, f"Missing or duplicate proof for {number}")
        entries[number] = dict(
            id=number, kind=kind.title(), status=state, source=source, requirement=requirement,
            area=next(name for last, name in AREAS if int(number) <= last),
        )
    require(set(entries) == ids, "Checklist must contain 001 through 169 exactly once")
    require(Counter(e["kind"] for e in entries.values()) == {"Product": 115, "Evidence": 54},
            "Unexpected product or evidence count")
    counts = Counter(e["status"] for e in entries.values())
    opened = len(ids) - counts["Verified"]
    require(checklist.count("- [x] ") == 85 + counts["Verified"] and checklist.count("- [ ] ") == opened,
            "Full checklist does not reconcile with the numbered cohort")
    require(f"**{254-opened} of 254 checked. {opened} remain open.**" in checklist, "Stale headline")
    for kind, label in [("Product", "Product behavior"), ("Evidence", "Evidence, review and release"),
                        (None, "**Total**")]:
        c = Counter(r["status"] for r in entries.values() if not kind or kind == r["kind"])
        values = [c[k] for k in STATES[1:]]
        wanted = "| " + label + " | " + " | ".join(map(str, values)) + f" | **{sum(values)}** |"
        require(wanted in checklist, f"Stale totals for {label}")
    return [entries[number] for number in sorted(entries)]


def read_notes(text):
    notes = {}
    for line in text.splitlines():
        if not re.match(r"^\| \[\d{3}\]", line):
            continue
        cells = [c.strip() for c in line.strip("|").split("|")]
        require(len(cells) == 6, f"Expected six ledger columns in {line[:55]}")
        number = cells[0][1:4]
        require(number not in notes, f"Duplicate ledger ID {number}")
        name = re.fullmatch(r"\[([^]]+)\]\(cadence-source-audit\.md#item-(\d{3})\)", cells[1])
        if name:
            require(name[2] == number, f"Wrong source reference for {number}")
        notes[number] = dict(title=name[1] if name else cells[1], observation=cells[4],
                             next="" if cells[5] == "—" else cells[5])
    return notes


def combine(rows, notes):
    require(set(notes) == {r["id"] for r in rows}, "Ledger IDs differ from the checklist")
    for row in rows:
        row.update(notes[row["id"]])
        require(row["title"] and row["observation"], f"Missing finding for {row['id']}")
        require(bool(row["next"]) == (row["status"] != "Verified"),
                f"Review the result and remaining action for {row['id']}")
    return rows


def render(rows):
    result = [
        "# Cadence work ledger",
        "",
        f"This ledger tracks the 169 numbered items in the [completion checklist]({CHECKLIST}). "
        "The 85 items checked before that review are outside this set. Each ID opens the full requirement and each item title opens the source mapping. "
        "A verified status links to the recorded result. Other statuses link to the original source audit, "
        "which describes the earlier implementation and can predate the finding here.",
        "",
        "Product rows describe behavior. Evidence rows include review, measurement and release work. "
        "An implemented item stays open until its complete requirement has supporting evidence. "
        "A dash in the last column means the stated check was satisfied within the scope of its evidence.",
        "",
        "| Scope | Verified | Implemented but unverified | Partially implemented | Not started | Open | Total |",
        "| --- | ---: | ---: | ---: | ---: | ---: | ---: |",
    ]
    for kind, label in [("Product", "Product"), ("Evidence", "Evidence and release"), (None, "**All items**")]:
        counts = Counter(r["status"] for r in rows if not kind or r["kind"] == kind)
        total = sum(counts.values())
        values = [counts[k] for k in STATES] + [total - counts["Verified"], total]
        result.append("| " + label + " | " + " | ".join(map(str, values)) + " |")
    result += ["", "## Sections", ""]
    for _, area in AREAS:
        items = [r for r in rows if r["area"] == area]
        first, last = items[0]["id"], items[-1]["id"]
        verified = sum(r["status"] == "Verified" for r in items)
        result.append(f"- [{first}–{last}  {area}](#section-{first}) ({verified} of {len(items)} verified)")
    for _, area in AREAS:
        items = [r for r in rows if r["area"] == area]
        result += ["", f'<a name="section-{items[0]["id"]}"></a>', f"## {area}", "",
                   "| ID | Item | Scope | Status | Latest finding | Remaining action |",
                   "| --- | --- | --- | --- | --- | --- |"]
        for r in items:
            n = r["id"]
            link = f'[{n}]({CHECKLIST}#task-{n})'
            state = f'[{r["status"]}]({r["source"]}#item-{n})'
            title = f'[{r["title"]}]({AUDIT}#item-{n})'
            values = [link, title, r["kind"], state, r["observation"], r["next"] or "—"]
            result.append("| " + " | ".join(values) + " |")
    return "\n".join(result) + "\n"


# The request concerns a fixed population. A newly opened item must never
# silently enter this comparison or displace one of the original 62.
VERIFICATION_SET = """\
001 002 003 005 006 007 008 009 011 012 013 014 015 016 018 019
021 022 023 024 025 026 029 030 031 032 033 059 069 074 078 079
080 081 084 087 094 097 102 103 105 106 107 109 111 112 113 116
118 119 120 126 128 129 130 131 132 135 136 159 160 163
""".split()


def render_verification_set(rows):
    selected = [r for r in rows if r["id"] in VERIFICATION_SET]
    require(len(selected) == 62 and [r["id"] for r in selected] == VERIFICATION_SET,
            "Expected the 62 unique numbered items from the 50b2726f checklist")
    remaining = [r for r in selected if r["status"] != "Verified"]
    passed = [r for r in selected if r["status"] == "Verified"]
    result = [
        "# Cadence verification of the original 62 items", "",
        f"**{len(passed)} verified · {len(remaining)} open**", "",
        "These are exactly the items marked implemented but unverified at `50b2726f`. "
        "The [169-item ledger](cadence-169-ledger.md) includes every other status. "
        "Open an ID for the full requirement or a verified result for its evidence. "
        "A signed Debug check covers the stated scenario on the verification build. "
        "It does not certify an installed app or a release.", "",
        "The [verification record](cadence-verification.md) describes the build, test inputs, "
        "failures and reruns. The [product ledger](cadence-product-ledger.md) records the fixes. "
        "A passing component check can narrow an open item without satisfying its full requirement.",
    ]
    for heading, group in [("Remaining checks", remaining), ("Verified requirements", passed)]:
        result.extend(["", f"## {heading}", ""])
        if not group:
            result.append("None.")
            continue
        result.extend(["| ID | Item | Result | Evidence or latest observation | Remaining work |",
                       "| --- | --- | --- | --- | --- |"])
        for row in group:
            number = row["id"]
            link = f"[{number}]({CHECKLIST}#task-{number})"
            status = row["status"]
            if status == "Verified":
                status = f"[Verified]({PROOF}#item-{number})"
            result.append("| " + " | ".join([link, row["title"], status, row["observation"], row["next"] or "—"]) + " |")
    return "\n".join(result) + "\n"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    group = parser.add_mutually_exclusive_group()
    group.add_argument("--json", action="store_true", help="Print validated rows and full requirements")
    group.add_argument("--refresh", action="store_true", help="Rebuild ledger statuses, links and counts")
    args = parser.parse_args()
    text = LEDGER.read_text()
    rows = combine(original_rows(), read_notes(text))
    wanted = render(rows)
    verification = render_verification_set(rows)
    if args.refresh:
        LEDGER.write_text(wanted)
        VERIFICATION_REPORT.write_text(verification)
    else:
        require(wanted == text, "Ledger links, order or totals differ. Review changes before --refresh.")
        require(VERIFICATION_REPORT.is_file() and VERIFICATION_REPORT.read_text() == verification,
                "The fixed 62-item report is out of date. Review changes before --refresh.")
    if args.json:
        print(json.dumps(rows, ensure_ascii=False))
    else:
        print(len(rows), "distinct items.", dict(Counter(r["status"] for r in rows)))


if __name__ == "__main__":
    main()
